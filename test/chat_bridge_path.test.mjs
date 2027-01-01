import assert from 'node:assert/strict';
import { execFile, execFileSync } from 'node:child_process';
import { mkdtemp, readFile, realpath, rm } from 'node:fs/promises';
import { connect } from 'node:net';
import { homedir, tmpdir } from 'node:os';
import { delimiter, dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { promisify } from 'node:util';
import { test } from 'node:test';
import { agentChatPaths } from './agent_chat_test.mjs';

const windows = process.platform === 'win32';
const script = fileURLToPath(new URL('./fixtures/agent_chat_path_driver.lua', import.meta.url));

const skip = !windows || process.env.CHAT_BRIDGE_PATH_SMOKE !== '1';
const sys = process.env.SystemRoot || 'C:\\Windows';
const systemPath = [join(sys, 'System32'), sys];

function fromCurrentPath(command) {
  return execFileSync(join(sys, 'System32', 'where.exe'), [command], { encoding: 'utf8' }).trim().split(/\r?\n/)[0];
}

function miseFile(mise, tool) {
  return execFileSync(mise, ['which', tool], { cwd: homedir(), encoding: 'utf8', timeout: 7_000 }).trim();
}

async function stopBroker(descriptor) {
  let endpoint;
  try { endpoint = JSON.parse(await readFile(descriptor, 'utf8')); }
  catch (error) { if (error.code !== 'ENOENT') throw error; return; }
  await new Promise((done) => {
    const socket = connect(endpoint.port, '127.0.0.1', () => {
      socket.write(JSON.stringify({ id: 1, token: endpoint.token, method: 'shutdown', params: {} }) + '\n');
    });
    socket.setTimeout(1500, () => socket.destroy());
    socket.on('error', () => socket.destroy());
    socket.on('data', () => socket.end());
    socket.once('close', done);
  });
}

async function profileTest(profile) {
  const nvim = fromCurrentPath('nvim.exe');
  const { config: agentChatConfig } = agentChatPaths();
  const mise = fromCurrentPath('mise.exe');
  const shims = process.env.MISE_SHIMS_DIR || join(process.env.MISE_DATA_DIR || join(process.env.LOCALAPPDATA, 'mise'), 'shims');
  let dirs;
  if (profile === 'ordinary npm .cmd paths') {
    dirs = ['node', 'pi-acp', 'pi'].map((tool) => `"${dirname(miseFile(mise, tool))}"`);
  } else if (profile === 'mise shims with mise on PATH') {
    dirs = [shims, dirname(mise)];
  } else if (profile === 'mise shims without mise on PATH') {
    dirs = [shims];
  } else {
    dirs = [];
  }

  const root = await realpath(await mkdtemp(join(tmpdir(), 'agent chat path smoke-')));
  const config = join(root, 'config');
  const state = join(root, 'state');
  const descriptor = join(state, 'nvim-data', 'chat_bridge', 'endpoint.json');
  try {
    // On Windows `Path` and `PATH` are equivalent; remove all original spellings.
    const env = Object.fromEntries(Object.entries(process.env).filter(([key]) => key.toLowerCase() !== 'path'));
    const { stdout, stderr } = await promisify(execFile)(nvim, ['--headless', '-u', 'NONE', '-i', 'NONE', '-l', script], {
      cwd: root, windowsHide: true, timeout: 45_000, env: { ...env,
        PATH: [...dirs, ...systemPath].join(delimiter), XDG_CONFIG_HOME: config, XDG_STATE_HOME: state,
        NVIM_APPNAME: 'nvim', CHAT_BRIDGE_TEST_CONFIG: agentChatConfig, CHAT_BRIDGE_PATH_PROFILE: profile,
        CHAT_BRIDGE_MISE_PATH: undefined, CHAT_BRIDGE_NODE_PATH: undefined,
        CHAT_BRIDGE_PI_ARGV: undefined, PI_ACP_PI_COMMAND: undefined,
        PI_CODING_AGENT_DIR: join(root, 'pi-agent'), PI_OFFLINE: '1', PI_SKIP_VERSION_CHECK: '1',
        PI_PROVIDER: undefined, PI_MODEL: undefined, PI_SESSION_ID: undefined, PI_SESSION_FILE: undefined,
        ANTHROPIC_API_KEY: 'path-smoke-no-prompt',
      },
    });
    assert((stdout + stderr).includes(`${profile} passed (no prompt)`));
  } finally {
    await stopBroker(descriptor);
    await rm(root, { recursive: true, force: true, maxRetries: 5, retryDelay: 120 });
  }
}

for (const name of ['ordinary npm .cmd paths', 'mise shims with mise on PATH', 'mise shims without mise on PATH', 'system-only PATH (WinGet fallback)']) {
  test(`real AgentChat startup: ${name}`, { skip, timeout: 60_000 }, () => profileTest(name));
}

