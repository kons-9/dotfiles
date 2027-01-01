import { execFile } from 'node:child_process';
import { accessSync, constants, readdirSync, realpathSync, statSync } from 'node:fs';
import { homedir } from 'node:os';
import { delimiter, dirname, extname, isAbsolute, join, normalize } from 'node:path';
import { promisify } from 'node:util';

const windows = process.platform === 'win32';
const windowsExtensions = ['.exe', '.cmd', '.bat'];
const exec = promisify(execFile);
const backends = {
  pi: { tool: 'pi-acp', args: [], override: 'CHAT_BRIDGE_PI_ARGV', key: 'piAcp' },
  opencode: { tool: 'opencode', args: ['acp'], override: 'CHAT_BRIDGE_OPENCODE_ARGV', key: 'opencode' },
};

export const isBackend = (backend) => Object.hasOwn(backends, backend);

function absolute(value) {
  if (!value || /[\0\r\n]/.test(value)) return undefined;
  const path = windows ? value.replace(/^"(.*)"$/, '$1') : value;
  // A Windows path rooted on an unspecified drive still depends on the CWD.
  if (isAbsolute(path) && (!windows || /^(?:[a-z]:[/\\]|[/\\]{2}[^/\\])/i.test(path))) return normalize(path);
}

function executable(path) {
  if (!path || (windows && !windowsExtensions.includes(extname(path).toLowerCase()))) return undefined;
  try {
    if (!statSync(path).isFile()) return undefined;
    if (!windows) accessSync(path, constants.X_OK);
    return path;
  } catch {
    return undefined;
  }
}

function candidates(path) {
  // `mise which` may print npm's extensionless POSIX launcher even on Windows.
  return windows && !extname(path) ? windowsExtensions.map((extension) => path + extension) : [path];
}

const envKey = (name) => windows ? name.toUpperCase() : name;

function withEnv(env, additions) {
  const keys = new Set(Object.keys(additions).map(envKey));
  return { ...Object.fromEntries(Object.entries(env).filter(([key]) => !keys.has(envKey(key)))), ...additions };
}

const pathKey = (path) => (windows ? path.toLowerCase() : path).replace(/[\\/]$/, '');

function canonical(path) {
  try { return realpathSync.native(path); } catch { return path; }
}

function argvOverride(name, value) {
  if (value === undefined) return undefined;
  let argv;
  try { argv = JSON.parse(value); } catch { /* report the same error as for an invalid array */ }
  if (!Array.isArray(argv) || !argv[0] || !argv.every((arg) => typeof arg === 'string' && !arg.includes('\0'))) {
    throw new Error(`${name} must be a JSON argv array`);
  }
  return argv;
}

async function runFile(command, args, options) {
  const running = exec(command, args, options);
  running.child.stdin?.end();
  return (await running).stdout;
}

export function createExecutableResolver({ env = process.env, node = process.execPath, run = runFile } = {}) {
  const value = (name) => env[name] ?? (windows ? env[Object.keys(env).find((key) => envKey(key) === envKey(name))] : undefined);
  const home = absolute(value('HOME')) ?? absolute(value('USERPROFILE')) ?? homedir();
  const appData = windows ? absolute(value('LOCALAPPDATA')) ?? join(home, 'AppData', 'Local') : undefined;
  const data = absolute(value('MISE_DATA_DIR')) ?? (windows ? join(appData, 'mise')
    : join(absolute(value('XDG_DATA_HOME')) ?? join(home, '.local', 'share'), 'mise'));
  const shims = [absolute(value('MISE_SHIMS_DIR')) ?? join(data, 'shims'),
    absolute(value('MISE_SYSTEM_SHIMS_DIR')) ?? (!windows ? '/usr/local/share/mise/shims' : undefined)]
    .filter(Boolean).flatMap((dir) => [pathKey(dir), pathKey(canonical(dir))]);
  const shim = (path) => shims.includes(pathKey(dirname(path))) || shims.includes(pathKey(dirname(canonical(path))));
  const dirs = (value('PATH') ?? '').split(delimiter).map(absolute).filter(Boolean);
  const nodeDir = dirname(node);
  const childDirs = [nodeDir, ...dirs.filter((dir) => pathKey(dir) !== pathKey(nodeDir))];
  const childEnv = withEnv(env, {
    PATH: childDirs.join(delimiter), ...(windows && { NoDefaultCurrentDirectoryInExePath: '1' }),
  });

  function lookup(tool, search = dirs, skipShims = true) {
    for (const dir of search) {
      for (const path of candidates(join(dir, tool))) {
        if (executable(path) && (!skipShims || !shim(path))) return path;
      }
    }
  }

  function findMise() {
    const path = executable(absolute(value('CHAT_BRIDGE_MISE_PATH'))) ?? lookup('mise');
    if (path || !windows) return path;
    const packages = join(appData, 'Microsoft', 'WinGet', 'Packages');
    let entries;
    try { entries = readdirSync(packages).sort(); } catch { return undefined; }
    for (const entry of entries) {
      if (!/^jdx\.mise_Microsoft\.Winget\.Source_/i.test(entry)) continue;
      const path = executable(join(packages, entry, 'mise', 'bin', 'mise.exe'));
      if (path) return path;
    }
  }

  const toolCache = new Map();
  let mise;
  const misePath = () => (mise ??= findMise() ?? null);

  function invocation(command, args, env = childEnv) {
    if (!windows || !/\.(?:cmd|bat)$/i.test(command)) return { command, args, options: { env } };
    // cmd parses only fixed arguments; the quoted executable is expanded once, with delayed expansion off.
    return {
      command: join(absolute(value('SystemRoot')) ?? 'C:\\Windows', 'System32', 'cmd.exe'),
      args: ['/d', '/s', '/v:off', '/c', `""%CHAT_BRIDGE_EXECUTABLE%"${args.length ? ' ' + args.join(' ') : ''}"`],
      options: { windowsVerbatimArguments: true, env: withEnv(env, { CHAT_BRIDGE_EXECUTABLE: command }) },
    };
  }

  async function resolveToolPath(tool, label = tool) {
    const direct = lookup(tool);
    if (direct) return direct;
    const mise = misePath();
    if (mise) {
      try {
        const { command, args, options } = invocation(mise, ['which', tool], withEnv(childEnv, {
          MISE_AUTO_INSTALL: 'false', MISE_EXEC_AUTO_INSTALL: 'false', MISE_NOT_FOUND_AUTO_INSTALL: 'false',
          MISE_NO_HOOKS: 'true',
        }));
        const result = absolute((await run(command, args, {
          ...options, cwd: home, timeout: 5000, maxBuffer: 64 * 1024, windowsHide: true,
        })).trim());
        const resolved = result && candidates(result).find((path) => executable(path) && !shim(path));
        if (resolved) return resolved;
      } catch { /* use the tool-specific error, not potentially sensitive mise output */ }
    }
    throw new Error(`${label} was not found on PATH${mise ? ' or among installed mise tools' : ' (mise not found)'}`);
  }

  function toolPath(tool, label = tool) {
    const cached = toolCache.get(tool);
    if (cached) return cached;
    const pending = resolveToolPath(tool, label).catch((error) => {
      if (toolCache.get(tool) === pending) toolCache.delete(tool);
      throw error;
    });
    toolCache.set(tool, pending);
    return pending;
  }

  function clearCache() {
    toolCache.clear();
    mise = undefined;
  }

  const piCommand = value('PI_ACP_PI_COMMAND');
  const overrideFor = ({ override }) => argvOverride(override, value(override));
  const piPath = () => toolPath('pi', 'Pi (required by pi-acp)');

  async function launch(backend) {
    const config = backends[backend];
    const override = overrideFor(config);
    // Overrides are trusted process configuration and retain their direct argv launch.
    if (override) return { command: override[0], args: override.slice(1), options: { env: childEnv } };
    if (backend === 'pi' && piCommand === undefined) {
      const [command, pi] = await Promise.all([toolPath(config.tool), piPath()]);
      return invocation(command, config.args, withEnv(childEnv, { PI_ACP_PI_COMMAND: pi }));
    }
    return invocation(await toolPath(config.tool), config.args, childEnv);
  }

  function configuredPath(command, label) {
    const path = absolute(command);
    const found = path ? candidates(path).find(executable)
      : (/^[^/\\:]+$/.test(command) ? lookup(command, childDirs, false) : undefined);
    if (found) return found;
    throw new Error(`${label} does not resolve to an executable`);
  }

  async function check() {
    const diagnostics = { node, ...(misePath() && { mise: misePath() }) };
    const errors = {};
    async function record(key, resolvePath) {
      try { diagnostics[key] = await resolvePath(); } catch (error) { errors[key] = error.message; }
    }
    let piOverride;
    await Promise.all(Object.values(backends).map((config) => record(config.key, () => {
      const override = overrideFor(config);
      if (config.key === 'piAcp') piOverride = override;
      return override ? configuredPath(override[0], config.override) : toolPath(config.tool);
    })));
    if (piCommand !== undefined) await record('pi', () => configuredPath(piCommand, 'PI_ACP_PI_COMMAND (Pi required by pi-acp)'));
    else if (!piOverride) await record('pi', piPath);
    if (Object.keys(errors).length) diagnostics.errors = errors;
    return diagnostics;
  }

  return { launch, check, clearCache };
}
