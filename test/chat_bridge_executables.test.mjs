import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { mkdir, mkdtemp, readdir, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { delimiter, dirname, join } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { promisify } from 'node:util';
import { createExecutableResolver } from '../home/dot_config/nvim/plugins/agent-chat.nvim/broker/backend_commands.mjs';

const windows = process.platform === 'win32';
const exec = promisify(execFile);
const broker = fileURLToPath(new URL('../home/dot_config/nvim/plugins/agent-chat.nvim/broker/server.mjs', import.meta.url));
const exe = (name) => name + (windows ? '.exe' : '');

async function fixture(t) {
  const home = await mkdtemp(join(tmpdir(), 'chat executable test-'));
  t.after(() => rm(home, { recursive: true, force: true, maxRetries: 5, retryDelay: 120 }));
  const env = { PATH: '', HOME: home, MISE_DATA_DIR: join(home, 'mise'),
    ...(windows && { SystemRoot: process.env.SystemRoot, LOCALAPPDATA: join(home, 'AppData', 'Local') }) };
  async function file(...parts) {
    const path = join(home, ...parts);
    await mkdir(dirname(path), { recursive: true });
    await writeFile(path, '', { mode: 0o700 });
    return path;
  }
  return { home, env, file };
}

test('PATH prefers an actual executable over mise shims and keeps direct argv', async (t) => {
  const { env, file } = await fixture(t);
  const shim = await file('mise', 'shims', exe('pi-acp'));
  const piAcp = await file('tools with spaces', exe('pi-acp'));
  const pi = await file('tools with spaces', exe('pi'));
  const opencode = await file('tools with spaces', exe('opencode'));
  const mise = await file('tools with spaces', exe('mise'));
  const bin = dirname(piAcp);
  const path = [dirname(shim), windows ? `"${bin}"` : bin].join(delimiter);
  // Windows GUI environments can expose `Path` rather than `PATH`.
  if (windows) { delete env.PATH; env.Path = path; } else env.PATH = path;
  let calls = 0;
  const resolver = createExecutableResolver({ env, run: async () => { calls++; } });
  const launch = await resolver.launch('pi');
  assert.equal(launch.command, piAcp);
  assert.deepEqual(launch.args, []);
  assert.equal(launch.options.env.PI_ACP_PI_COMMAND, pi);
  assert.equal(launch.options.env.PATH, [dirname(process.execPath), dirname(shim), bin].join(delimiter));
  assert.equal(Object.hasOwn(launch.options.env, 'Path'), false);
  assert.deepEqual((await resolver.launch('opencode')).args, ['acp']);
  assert.deepEqual(await resolver.check(), { node: process.execPath, mise, piAcp, pi, opencode });
  assert.equal(calls, 0);
});

test('WinGet mise resolves .exe shims to existing npm launchers from HOME', { skip: !windows }, async (t) => {
  const { home, env, file } = await fixture(t);
  const shim = await file('mise', 'shims', 'pi-acp.exe');
  await file('mise', 'shims', 'pi.exe');
  const mise = await file('AppData', 'Local', 'Microsoft', 'WinGet', 'Packages',
    'jdx.mise_Microsoft.Winget.Source_fixture', 'mise', 'bin', 'mise.exe');
  const piAcp = await file('installed', 'Pi ACP', 'pi-acp.cmd');
  const pi = await file('installed', 'Pi', 'pi.exe');
  env.PATH = dirname(shim);
  const calls = [];
  const resolver = createExecutableResolver({ env, run: async (command, args, options) => {
    assert.equal(command, mise);
    assert.equal(options.cwd, home);
    assert.equal(options.env.MISE_AUTO_INSTALL, 'false');
    assert.equal(options.env.MISE_EXEC_AUTO_INSTALL, 'false');
    assert.equal(options.env.MISE_NOT_FOUND_AUTO_INSTALL, 'false');
    assert.equal(options.env.MISE_NO_HOOKS, 'true');
    calls.push(args);
    return args[1] === 'pi' ? `"${pi}"\r\n` : `${piAcp.slice(0, -4)}\r\n`;
  } });
  const launch = await resolver.launch('pi');
  assert.deepEqual(calls, [['which', 'pi-acp'], ['which', 'pi']]);
  assert.match(launch.command, /[\\/]System32[\\/]cmd\.exe$/i);
  assert.equal(launch.options.env.CHAT_BRIDGE_EXECUTABLE, piAcp);
  assert.equal(launch.options.env.PI_ACP_PI_COMMAND, pi);
});

test('Windows batch launch uses broker Node and only fixed arguments', { skip: !windows }, async (t) => {
  const { home, env, file } = await fixture(t);
  const opencode = await file('tools & 100% with spaces!', 'opencode.bat');
  const fakeNode = await file('node.cmd');
  await writeFile(fakeNode, '@echo wrong node\r\n');
  const nodeCode = 'process.stdout.write(JSON.stringify([process.execPath,process.argv.slice(1)]))';
  await writeFile(opencode, `@node -e "${nodeCode}" %*\r\n`);
  env.PATH = `"${dirname(opencode)}"`;
  env.PATHEXT = '.EXE;.CMD;.BAT';
  const { command, args, options } = await createExecutableResolver({ env }).launch('opencode');
  assert.equal(options.env.NoDefaultCurrentDirectoryInExePath, '1');
  const { stdout } = await exec(command, args, { ...options, cwd: home, timeout: 5000, windowsHide: true });
  assert.deepEqual(JSON.parse(stdout), [process.execPath, ['acp']]);
});

test('an absolute mise override is preferred but cannot return shims or missing paths', async (t) => {
  const { env, file } = await fixture(t);
  const pathMise = await file('path', exe('mise'));
  const mise = await file('custom mise', exe('mise'));
  const piShim = await file('custom shims', exe('pi'));
  env.PATH = dirname(pathMise);
  env.CHAT_BRIDGE_MISE_PATH = mise;
  env.MISE_SHIMS_DIR = dirname(piShim);
  const queries = [];
  const resolver = createExecutableResolver({ env, run: async (command, [subcommand, tool]) => {
    assert.equal(command, mise);
    assert.equal(subcommand, 'which');
    queries.push(tool);
    if (tool === 'pi') return piShim;
    if (tool === 'pi-acp') return join(dirname(mise), exe('nonexistent'));
    throw new Error('private mise output');
  } });
  const diagnostics = await resolver.check();
  assert.deepEqual(queries.sort(), ['opencode', 'pi', 'pi-acp']);
  assert.equal(diagnostics.mise, mise);
  assert.deepEqual(Object.keys(diagnostics).sort(), ['errors', 'mise', 'node']);
  assert.match(diagnostics.errors.piAcp, /^pi-acp was not found/);
  assert.match(diagnostics.errors.pi, /^Pi \(required by pi-acp\) was not found/);
  assert.match(diagnostics.errors.opencode, /^opencode was not found/);
  await assert.rejects(resolver.launch('pi'), /^Error: pi-acp was not found/);
});

test('missing nested Pi is distinct and respecting explicit Pi and test argv does not require it', async (t) => {
  const { env, file } = await fixture(t);
  const piAcp = await file('tools', exe('pi-acp'));
  env.PATH = dirname(piAcp);
  await assert.rejects(createExecutableResolver({ env }).launch('pi'), /Pi \(required by pi-acp\) was not found/);

  const wrapper = await file('wrapper with spaces', windows ? 'test-pi.cmd' : 'test-pi');
  env.PI_ACP_PI_COMMAND = wrapper;
  const resolver = createExecutableResolver({ env });
  assert.equal((await resolver.launch('pi')).options.env.PI_ACP_PI_COMMAND, wrapper);
  assert.equal((await resolver.check()).pi, wrapper);

  delete env.PI_ACP_PI_COMMAND;
  env.PATH = '';
  env.CHAT_BRIDGE_PI_ARGV = JSON.stringify([process.execPath, 'literal "& %arguments%"']);
  const withOverride = createExecutableResolver({ env });
  const launch = await withOverride.launch('pi');
  assert.equal(launch.command, process.execPath);
  assert.deepEqual(launch.args, ['literal "& %arguments%"']);
  assert.equal(launch.options.env.PI_ACP_PI_COMMAND, undefined);
  assert.equal((await withOverride.check()).piAcp, process.execPath);
  assert.equal((await withOverride.check()).errors.pi, undefined);

  env.CHAT_BRIDGE_PI_ARGV = 'not JSON';
  assert.match((await createExecutableResolver({ env }).check()).errors.piAcp, /^CHAT_BRIDGE_PI_ARGV must be a JSON argv array$/);
});

test('broker --check does not start a broker or look up executables via the CWD', async (t) => {
  const { home, env, file } = await fixture(t);
  await file(exe('pi-acp'));
  await file(exe('mise'));
  await file('relative', exe('pi'));
  const entries = ['', '.', 'relative'];
  if (windows && /^[a-z]:/i.test(home)) entries.push(home.slice(2));
  env.PATH = entries.join(delimiter);
  const before = await readdir(home);
  const { stdout, stderr } = await exec(process.execPath, [broker, '--check'], {
    cwd: home, env, timeout: 5000, windowsHide: true,
  });
  assert.equal(stderr, '');
  assert.deepEqual(await readdir(home), before);
  assert.deepEqual(JSON.parse(stdout), { node: process.execPath, errors: {
    piAcp: 'pi-acp was not found on PATH (mise not found)',
    pi: 'Pi (required by pi-acp) was not found on PATH (mise not found)',
    opencode: 'opencode was not found on PATH (mise not found)',
  } });
});
