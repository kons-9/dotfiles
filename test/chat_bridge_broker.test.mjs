import assert from 'node:assert/strict';
import { execFile, spawn } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { once } from 'node:events';
import { chmod, mkdir, mkdtemp, readFile, readdir, realpath, rm, stat, writeFile } from 'node:fs/promises';
import { createServer as createHttpServer } from 'node:http';
import { createConnection } from 'node:net';
import { homedir, tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as delay } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';
import { promisify } from 'node:util';
import { test } from 'node:test';
import { agentChatPaths } from './agent_chat_test.mjs';

const { config, runtime } = agentChatPaths();
const broker = join(runtime, 'broker', 'server.mjs');
const nvimImportTest = fileURLToPath(new URL('./fixtures/agent_chat_import_driver.lua', import.meta.url));
const fake = fileURLToPath(new URL('./chat_bridge_fake_acp.mjs', import.meta.url));
const burstAcp = fileURLToPath(new URL('./chat_bridge_burst_acp.mjs', import.meta.url));
const testEnv = {
  CHAT_BRIDGE_PI_ARGV: JSON.stringify([process.execPath, fake, 'pi']),
  CHAT_BRIDGE_OPENCODE_ARGV: JSON.stringify([process.execPath, fake, 'opencode']),
};

async function waitFor(check, label) {
  const deadline = Date.now() + 10_000;
  while (Date.now() < deadline) {
    const value = await check();
    if (value) return value;
    await delay(15);
  }
  assert.fail(`Timed out waiting for ${label}`);
}

async function workspace() {
  return realpath(await mkdtemp(join(tmpdir(), 'chat bridge test-')));
}

function spawnBroker(descriptor, env) {
  const child = spawn(process.execPath, [broker, descriptor], {
    env: { ...process.env, ...env }, windowsHide: true, stdio: ['ignore', 'ignore', 'pipe'],
  });
  const closed = once(child, 'close');
  let stderr = '';
  child.stderr.setEncoding('utf8').on('data', (chunk) => { stderr += chunk; });
  return { child, closed, stderr: () => stderr };
}

async function start(t, cwd, env = testEnv, descriptor = join(cwd, 'broker.json')) {
  await mkdir(dirname(descriptor), { recursive: true });
  const runner = spawnBroker(descriptor, env);
  let endpoint;
  t.after(async () => {
    if (runner.child.exitCode === null && runner.child.signalCode === null) {
      try {
        assert(endpoint);
        const client = await connect(endpoint);
        try { await client.request('shutdown'); } finally { client.close(); }
      } catch {
        runner.child.kill();
      }
    }
    await runner.closed;
    await rm(cwd, { recursive: true, force: true, maxRetries: 5, retryDelay: 120 });
  });
  endpoint = await waitFor(async () => {
    assert.equal(runner.child.exitCode, null, runner.stderr());
    try { return JSON.parse(await readFile(descriptor, 'utf8')); }
    catch (error) { if (error.code !== 'ENOENT') throw error; }
  }, 'descriptor');
  return { ...runner, endpoint, descriptor };
}

async function connect({ port, token }, t) {
  const socket = createConnection(port, '127.0.0.1');
  const lines = createInterface({ input: socket });
  const replies = new Map();
  const snapshots = [];
  let id = 0;
  lines.on('line', (line) => {
    const packet = JSON.parse(line);
    if (packet.event === 'snapshot') snapshots.push(packet.session);
    else replies.set(packet.id, packet);
  });
  const close = () => socket.destroy();
  lines.on('error', close);
  if (t) t.after(close);
  await once(socket, 'connect');
  socket.on('error', () => close());
  async function request(method, params = {}, suppliedToken = token) {
    const requestId = ++id;
    socket.write(JSON.stringify({ id: requestId, token: suppliedToken, method, params }) + '\n');
    const response = await waitFor(() => {
      const reply = replies.get(requestId);
      if (!reply) assert(!socket.destroyed, `Broker disconnected before replying to ${method}`);
      return reply;
    }, method);
    replies.delete(requestId);
    if (response.error !== undefined) throw new Error(response.error);
    return response.result;
  }
  const snapshot = (session, predicate, after = 0) => waitFor(() => snapshots.slice(after)
    .find((update) => update.id === session && predicate(update)), 'snapshot');
  return { request, snapshot, snapshots, close, socket };
}

test('broker descriptor is private, exclusive and authenticated', { timeout: 30_000 }, async (t) => {
  const cwd = await workspace();
  const { endpoint, descriptor, closed } = await start(t, cwd);
  assert.deepEqual(Object.keys(endpoint).sort(), ['port', 'token']);
  assert(endpoint.port > 0 && endpoint.port <= 65535);
  assert.match(endpoint.token, /^[a-f0-9]{64}$/);
  if (process.platform === 'win32') {
    const script = `
$acl = Get-Acl -LiteralPath $env:CHAT_BRIDGE_TEST_FILE
$rules = $acl.GetAccessRules($true, $true, [System.Security.Principal.SecurityIdentifier])
$sid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
if (!$acl.AreAccessRulesProtected -or $rules.Count -ne 1 -or $rules[0].IdentityReference -ne $sid) { exit 1 }
`;
    await promisify(execFile)('powershell.exe', ['-NoProfile', '-NonInteractive', '-EncodedCommand',
      Buffer.from(script, 'utf16le').toString('base64')], { env: { ...process.env, CHAT_BRIDGE_TEST_FILE: descriptor } });
  } else {
    assert.equal((await stat(descriptor)).mode & 0o777, 0o600);
    assert.equal((await stat(`${descriptor}.lock`)).mode & 0o777, 0o600);
  }
  const duplicate = spawnBroker(descriptor, testEnv);
  assert.deepEqual(await duplicate.closed, [1, null]);
  assert.match(duplicate.stderr(), /EEXIST/);
  assert.deepEqual(JSON.parse(await readFile(descriptor, 'utf8')), endpoint);
  const client = await connect(endpoint, t);
  await assert.rejects(client.request('open', { backend: 'pi', cwd }, 'not-the-token'), /Unauthorized/);
  await assert.rejects(client.request('list', {}, '0'.repeat(64)), /Unauthorized/);
  assert.deepEqual(await client.request('list'), []);
  await assert.rejects(client.request('open', { backend: 'bad', cwd }), /Unknown backend/);
  await assert.rejects(client.request('open', { backend: 'pi', cwd: '.' }), /Absolute cwd/);
  await assert.rejects(client.request('open', { backend: 'pi', cwd: descriptor }), /must be a directory/);
  assert.equal(await client.request('shutdown'), null);
  assert.deepEqual(await closed, [0, null]);
  await assert.rejects(stat(descriptor), { code: 'ENOENT' });
  await assert.rejects(stat(`${descriptor}.lock`), { code: 'ENOENT' });
  await writeFile(descriptor, 'existing descriptor');
  const occupied = spawnBroker(descriptor, testEnv);
  assert.deepEqual(await occupied.closed, [1, null]);
  assert.match(occupied.stderr(), /EEXIST/);
  assert.equal(await readFile(descriptor, 'utf8'), 'existing descriptor');
  await assert.rejects(stat(`${descriptor}.lock`), { code: 'ENOENT' });
});

test('broker publishes its descriptor under a deep Windows state directory', {
  skip: process.platform !== 'win32', timeout: 30_000,
}, async (t) => {
  const cwd = await workspace();
  const descriptor = join(cwd, ...['state', 'agent-chat', 'broker'].map((part) => part.padEnd(95, '-')), 'broker.json');
  assert(descriptor.length > 260);
  const { endpoint, closed } = await start(t, cwd, testEnv, descriptor);
  assert.deepEqual(await readdir(dirname(descriptor)), ['broker.json', 'broker.json.lock']);
  const client = await connect(endpoint, t);
  assert.deepEqual(await client.request('list'), []);
  assert.equal(await client.request('shutdown'), null);
  assert.deepEqual(await closed, [0, null]);
  assert.deepEqual(await readdir(dirname(descriptor)), []);
});

test('broker streams both ACP backends and reattaches to pending manual permissions', { timeout: 30_000 }, async (t) => {
  const cwd = await workspace();
  const { endpoint, closed } = await start(t, cwd);
  const first = await connect(endpoint, t);
  const pi = await first.request('open', { backend: 'pi', cwd });
  const opencode = await first.request('open', { backend: 'opencode', cwd });
  assert.deepEqual(pi, { id: pi.id, backend: 'pi', cwd, piSessionId: 'fake-pi', messages: [], busy: false,
    commands: [{ name: 'inspect', description: 'Inspect pi' }], permissions: [],
    usage: { used: 0, size: 128_000, model: 'provider/main' },
    configOptions: [{ type: 'select', id: 'model', category: 'model', name: 'Model', currentValue: 'provider/main',
      options: [{ value: 'provider/main', name: 'Main' }, { value: 'provider/next', name: 'Next' }] }],
  });
  assert.deepEqual(opencode.commands, [{ name: 'inspect', description: 'Inspect opencode' }]);
  assert.equal(opencode.usage, undefined);
  assert.equal(opencode.configOptions, undefined);
  assert.notEqual(pi.id, opencode.id);

  const observer = await connect(endpoint, t);
  await observer.request('open', { backend: 'opencode', cwd, session: opencode.id });
  assert.equal(await first.request('send', { session: pi.id, text: 'check docs' }), null);
  const waiting = await first.snapshot(pi.id, (s) => s.busy && s.permissions.length === 1);
  assert.equal(waiting.messages[1].text, 'pi: ');
  assert.equal(waiting.messages[1].streaming, true);
  assert.deepEqual(waiting.messages[1].tools, [{ id: 'tool-1', title: 'SubAgent: inspect docs', kind: 'other',
    status: 'in_progress', details: ['README.md'] }]);
  first.close();
  assert.deepEqual(await observer.request('list'), [
    { id: pi.id, backend: 'pi', cwd, busy: true, piSessionId: 'fake-pi', firstPrompt: 'check docs', latestPrompt: 'check docs', lastPromptAt: waiting.lastPromptAt },
    { id: opencode.id, backend: 'opencode', cwd, busy: false },
  ]);
  assert.deepEqual(observer.snapshots, []);
  const reattached = await connect(endpoint, t);
  await assert.rejects(reattached.request('open', { backend: 'opencode', cwd, session: pi.id }), /does not match/);
  const other = join(cwd, 'other');
  await mkdir(other);
  await assert.rejects(reattached.request('open', { backend: 'pi', cwd: other, session: pi.id }), /does not match/);
  const resumed = await reattached.request('open', { backend: 'pi', cwd, session: pi.id });
  assert.deepEqual(resumed, waiting);
  const [{ id, title, options, diffs }] = resumed.permissions;
  assert.equal(title, 'SubAgent: inspect docs');
  assert.deepEqual(diffs, [{ path: 'README.md', oldText: 'old\n', newText: 'new\n' }]);
  assert.deepEqual(options.map((option) => option.kind), ['allow_once', 'reject_once']);
  await assert.rejects(reattached.request('send', { session: pi.id, text: 'another' }), /Session is busy/);
  await assert.rejects(reattached.request('permission', { session: pi.id, id, optionId: 'bad' }), /Unknown permission option/);
  await assert.rejects(reattached.request('permission', { session: pi.id, id, optionId: 'yes' }, 'wrong-token'), /Unauthorized/);
  assert.deepEqual((await reattached.request('open', { backend: 'pi', cwd, session: pi.id })).permissions, resumed.permissions);
  await reattached.request('permission', { session: pi.id, id, optionId: 'yes' });
  const completed = await reattached.snapshot(pi.id, (s) => !s.busy);
  assert.deepEqual(completed.messages.map(({ role, text }) => [role, text]), [['user', 'check docs'], ['assistant', 'pi: selected yes']]);
  assert(!Object.hasOwn(completed.messages[0], 'attachmentLabels'));
  assert.deepEqual(completed.permissions, []);
  assert.equal(completed.messages[1].streaming, undefined);
  assert.match(completed.messages[0].time, /^\d\d:\d\d$/);
  assert.deepEqual(completed.messages[1].tools, [{ id: 'tool-1', title: 'SubAgent: inspect docs', kind: 'other',
    status: 'completed', details: ['Docs inspected'] }]);
  assert.deepEqual(observer.snapshots, []);

  await observer.request('send', { session: opencode.id, text: 'plain prompt' });
  const plain = await observer.snapshot(opencode.id, (s) => !s.busy);
  assert.equal(plain.messages[1].text, 'opencode: こんにちは');
  assert.equal(plain.messages[1].tools, undefined);

  const after = reattached.snapshots.length;
  await reattached.request('send', { session: pi.id, text: 'ask again' });
  const second = await reattached.snapshot(pi.id, (s) => s.permissions.length === 1, after);
  await reattached.request('permission', { session: pi.id, id: second.permissions[0].id });
  const denied = await reattached.snapshot(pi.id, (s) => !s.busy, after);
  assert.equal(denied.messages[3].text, 'pi: cancelled');
  assert.deepEqual(denied.permissions, []);
  const latest = (await observer.request('list')).find(({ id }) => id === pi.id);
  assert.equal(latest.firstPrompt, 'check docs');
  assert.equal(latest.latestPrompt, 'ask again');
  assert.equal(latest.lastTurn.index, 4);
  assert.equal(latest.lastTurn.outcome, 'done');
  assert(Number.isSafeInteger(latest.lastTurn.finishedAt));

  await reattached.request('shutdown');
  assert.deepEqual(await closed, [0, null]);
});

test('broker closes only the selected session and notifies its attached clients', { timeout: 30_000 }, async (t) => {
  const cwd = await workspace();
  const { endpoint } = await start(t, cwd);
  const client = await connect(endpoint, t);
  const observer = await connect(endpoint, t);
  const { id } = await client.request('open', { backend: 'pi', cwd });
  const other = await observer.request('open', { backend: 'opencode', cwd });
  await observer.request('open', { backend: 'pi', cwd, session: id });
  await client.request('send', { session: id, text: 'check docs' });
  await client.snapshot(id, (s) => s.busy && s.permissions.length === 1);
  await client.request('enqueue', { session: id, text: 'discard my queued request' });
  await client.snapshot(id, (s) => s.queue?.length === 1);
  assert.equal(await client.request('close', { session: id }), null);
  for (const peer of [client, observer]) {
    const terminal = await peer.snapshot(id, (s) => s.closed);
    assert.equal(terminal.busy, false);
    assert.equal(terminal.queue, undefined);
    assert.deepEqual(terminal.permissions, []);
    assert.equal(terminal.messages.length, 2);
  }
  assert.deepEqual((await observer.request('list')).map((item) => item.id), [other.id]);
  await assert.rejects(observer.request('open', { backend: 'pi', cwd, session: id }), /Unknown session/);
  await observer.request('send', { session: other.id, text: 'plain prompt' });
  assert.equal((await observer.snapshot(other.id, (s) => !s.busy)).messages[1].text, 'opencode: こんにちは');
});

test('broker snapshots Pi ACP usage, model and per-child telemetry across partial updates and turns', { timeout: 30_000 }, async (t) => {
  const cwd = await workspace();
  const { endpoint } = await start(t, cwd);
  const client = await connect(endpoint, t);
  const { id } = await client.request('open', { backend: 'pi', cwd });
  await assert.rejects(client.request('set_config', { session: id, configId: 'model', value: 'provider/unknown' }), /Unknown configuration/);
  await client.request('set_config', { session: id, configId: 'model', value: 'provider/next' });
  assert.equal((await client.request('open', { backend: 'pi', cwd, session: id })).usage.model, 'provider/next');
  await client.request('send', { session: id, text: 'subagent parallel' });
  const progress = await client.snapshot(id, (s) => s.messages.at(-1)?.tools?.[0]?.subagents?.[1]?.progress === 'Reading test files');
  const activityStatus = (text) => ({ kind: 'status', text });
  const first = { id: '0', agent: 'scout', task: 'Inspect docs', model: 'provider/child', status: 'completed',
    activity: [activityStatus('completed')] };
  const second = { id: '1', agent: 'scout', task: 'Inspect tests', model: 'provider/other-child' };
  const firstWithProgress = { ...first, progress: 'Read README' };
  assert.deepEqual(progress.messages[1].tools[0].subagents, [firstWithProgress,
    { ...second, status: 'running', progress: 'Reading test files', activity: [activityStatus('running')] }]);
  const finishedSecond = { ...second, status: 'completed', output: 'Tests inspected', cost: { amount: 0.003, currency: 'USD' },
    activity: [activityStatus('running'), activityStatus('completed')] };
  const completedTool = { id: 'subagent-call', title: 'subagent', kind: 'other', status: 'completed',
    details: ['README.md:2', 'Docs and tests inspected'], cost: { amount: 0.1, currency: 'USD' } };
  const completed = await client.snapshot(id, (s) => !s.busy && s.usage?.used === 50);
  assert.deepEqual(completed.usage, { used: 50, size: 64_000, cost: { amount: 0.01, currency: 'USD' }, model: 'provider/next' });
  assert.deepEqual(completed.messages[1].turnCost, { amount: 0.01, currency: 'USD' });
  assert.deepEqual((await client.request('list', { includeUsage: true }))[0].usage, {
    used: 50, size: 64_000, model: 'provider/next',
  });
  assert.equal((await client.request('list'))[0].usage, undefined);
  assert.equal(completed.configOptions[0].currentValue, 'provider/next');
  assert.deepEqual(completed.messages[1].tools, [{ ...completedTool,
    subagents: [firstWithProgress, { ...finishedSecond, progress: 'Reading test files' }] }]);
  assert(!client.snapshots.some((s) => s.usage?.used < 0 || s.usage?.size === 0 || s.usage?.model === 'provider/wrong'));

  const after = client.snapshots.length;
  await client.request('send', { session: id, text: 'subagent workflow' });
  const workflow = await client.snapshot(id, (s) => !s.busy && s.usage?.used === 50, after);
  assert.deepEqual(workflow.usage, { ...completed.usage, cost: { amount: 0.03, currency: 'USD' } });
  assert.equal(workflow.messages[3].turnCost?.currency, 'USD');
  assert(Math.abs(workflow.messages[3].turnCost.amount - 0.02) < 1e-12);
  assert.deepEqual(workflow.messages[1], completed.messages[1]);
  assert.deepEqual(workflow.messages[3].tools, [{ ...completedTool, subagents: [first, finishedSecond] }]);
  const singleAfter = client.snapshots.length;
  await client.request('send', { session: id, text: 'subagent single' });
  const singleProgress = await client.snapshot(id, (s) => s.messages.at(-1)?.tools?.[0]?.subagents?.[0]?.progress === 'Read setup', singleAfter);
  const singleChild = { id: '0', agent: 'scout', task: 'Inspect setup', model: 'provider/child',
    requestedModel: 'requested/default', cost: { amount: 0, currency: 'USD' }, progress: 'Read setup',
    usage: { input: 1662, output: 35, cacheRead: 0, cacheWrite: 0, turns: 2 }, lastTool: 'read', lastPath: 'README.md' };
  const liveActivity = [activityStatus('running'), { kind: 'activeTool', text: 'read · README.md' }];
  assert.deepEqual(singleProgress.messages[5].tools[0].subagents, [{ ...singleChild, status: 'running', activity: liveActivity }]);
  await client.snapshot(id, (s) => !s.busy && s.messages[5].tools[0].status === 'in_progress', singleAfter);
  const single = await client.snapshot(id, (s) => !s.busy && s.messages[5].tools[0].status === 'completed', singleAfter);
  assert.deepEqual(single.messages[5].tools[0].subagents, [{ ...singleChild, status: 'completed', output: 'Setup inspected',
    activity: [...liveActivity, activityStatus('completed')] }]);
  assert.deepEqual(single.usage, workflow.usage);
  const reattached = await connect(endpoint, t);
  assert.deepEqual(await reattached.request('open', { backend: 'pi', cwd, session: id }), single);
});

test('broker refreshes the matching Pi cost ledger after completed turns', { timeout: 30_000 }, async (t) => {
  const cwd = await workspace();
  const agent = join(cwd, 'pi-agent');
  const sessions = join(agent, 'sessions');
  await mkdir(sessions, { recursive: true });
  const { endpoint } = await start(t, cwd, { ...testEnv, PI_CODING_AGENT_DIR: agent });
  const client = await connect(endpoint, t);
  const { id, piSessionId } = await client.request('open', { backend: 'pi', cwd });
  const ledger = join(sessions, 'current.jsonl');
  const writeLedger = (main, sub) => writeFile(ledger, [
    { type: 'session', id: piSessionId, version: 3, cwd },
    { type: 'message', message: { role: 'assistant', usage: { cost: { total: main } } } },
    { type: 'usage', kind: 'subagent', usage: { cost: { total: sub } } },
  ].map((row) => JSON.stringify(row) + '\n').join(''));
  await writeLedger(0.007, 0.003);
  await client.request('send', { session: id, text: 'subagent parallel' });
  const first = await client.snapshot(id, (s) => !s.busy && s.costBreakdown?.main === 0.007);
  assert.deepEqual(first.costBreakdown, { main: 0.007, sub: 0.003, currency: 'USD' });
  assert.equal(first.usage.cost.amount, 0.01);
  await writeLedger(0.02, 0.01);
  await client.request('send', { session: id, text: 'subagent workflow' });
  const second = await client.snapshot(id, (s) => !s.busy && s.costBreakdown?.main === 0.02);
  assert.deepEqual(second.costBreakdown, { main: 0.02, sub: 0.01, currency: 'USD' });
});

test('broker coalesces large snapshots without disconnecting a paused peer or losing replies', { timeout: 30_000 }, async (t) => {
  const cwd = await workspace();
  const { endpoint } = await start(t, cwd, {
    ...testEnv, CHAT_BRIDGE_PI_ARGV: JSON.stringify([process.execPath, burstAcp]),
  });
  const fast = await connect(endpoint, t);
  const { id } = await fast.request('open', { backend: 'pi', cwd });
  await fast.request('send', { session: id, text: 'seed history' });
  const seeded = await fast.snapshot(id, (s) => !s.busy);
  const historyLength = seeded.messages[1].text.length;
  assert(historyLength > 1_300_000);

  const slow = await connect(endpoint, t);
  assert.equal((await slow.request('open', { backend: 'pi', cwd, session: id })).messages[1].text.length, historyLength);
  const control = await connect(endpoint, t);
  slow.socket.pause();
  const after = fast.snapshots.length;
  await control.request('send', { session: id, text: 'burst' });
  await waitFor(async () => (await control.request('list'))[0]?.busy === false, 'ACP burst completion');

  // Queue a reply before resuming reads; it must not be discarded with stale snapshots.
  const [listing] = await Promise.all([slow.request('list'), delay(50).then(() => slow.socket.resume())]);
  const latest = await slow.snapshot(id, (s) => !s.busy && s.messages.length === 4);
  assert.deepEqual(listing, [{ id, backend: 'pi', cwd, busy: false, piSessionId: latest.piSessionId,
    firstPrompt: 'seed history', latestPrompt: 'burst', lastPromptAt: latest.lastPromptAt, lastTurn: latest.lastTurn }]);
  assert.equal(latest.messages[3].text, `${'x'.repeat(512)}done`);
  const completed = await fast.snapshot(id, (s) => !s.busy && s.messages.length === 4, after);
  assert.deepEqual(latest, completed);
  assert(fast.snapshots.length - after < 64, 'streaming chunks should be coalesced even on the fast peer');
  assert(slow.snapshots.length < 64, 'the paused peer should not receive a backlog of stale snapshots');
});

test('broker records tool positions in UTF-8 bytes and keeps the first event order', { timeout: 30_000 }, async (t) => {
  const cwd = await workspace();
  const { endpoint } = await start(t, cwd);
  const client = await connect(endpoint, t);
  const { id } = await client.request('open', { backend: 'pi', cwd });
  await client.request('send', { session: id, text: 'read timeline' });
  const settled = await client.snapshot(id, (s) => !s.busy && s.messages.length === 2);
  const assistant = settled.messages[1];
  assert.equal(assistant.text, 'pi: 出力\n\nhogehogehoge\n\n**完了**');
  assert.deepEqual(assistant.tools.map((tool) => [tool.id, tool.target, tool.status]), [
    ['read-1', 'hoge.lua', 'completed'], ['read-2', 'second.lua', 'completed'], ['read-3', 'src/last.lua', 'completed'],
  ]);
  const first = Buffer.byteLength('pi: 出力\n');
  assert.deepEqual(assistant.toolOffsets, [first, first, Buffer.byteLength('pi: 出力\n\nhogehogehoge\n')]);
  assert.deepEqual(assistant.tools[0].details.at(-1), 'first read output');
  const newcomer = await connect(endpoint, t);
  assert.deepEqual(await newcomer.request('open', { backend: 'pi', cwd, session: id }), settled);
});

test('broker captures edit paths from ACP locations, input and diffs', { timeout: 30_000 }, async (t) => {
  const cwd = await workspace();
  const { endpoint } = await start(t, cwd);
  const client = await connect(endpoint, t);
  const { id } = await client.request('open', { backend: 'pi', cwd });
  await client.request('send', { session: id, text: 'edit timeline' });
  const settled = await client.snapshot(id, (s) => !s.busy && s.messages.length === 2);
  assert.deepEqual(settled.messages[1].tools.map(({ target }) => target), ['hoge.lua', 'src/new.lua', 'src/patched.lua']);
});

test('broker retains reported shell commands across sparse updates', { timeout: 30_000 }, async (t) => {
  const cwd = await workspace();
  const { endpoint } = await start(t, cwd);
  const client = await connect(endpoint, t);
  const { id } = await client.request('open', { backend: 'pi', cwd });
  await client.request('send', { session: id, text: 'shell timeline' });
  const settled = await client.snapshot(id, (s) => !s.busy && s.messages.length === 2);
  assert.deepEqual(settled.messages[1].tools.map(({ command }) => command), ['Get-Location\r\nGet-Date', 'pwd']);
});

test('async SubAgent wait updates its launch card, not the later wait card', { timeout: 30_000 }, async (t) => {
  const cwd = await workspace();
  const { endpoint } = await start(t, cwd, { ...testEnv, PI_SUBAGENTS_TEMP_ROOT: join(cwd, 'isolated results') });
  const client = await connect(endpoint, t);
  const { id } = await client.request('open', { backend: 'pi', cwd });
  await client.request('send', { session: id, text: 'subagent background' });
  const before = await client.snapshot(id, (s) => !s.busy && s.messages.length === 2);
  const launch = before.messages[1].tools[0].subagents[0];
  assert.equal(launch.status, 'running');
  assert.equal(launch.cost, undefined);
  await client.request('send', { session: id, text: 'background wait' });
  const after = await client.snapshot(id, (s) => !s.busy && s.messages.length === 4);
  const child = after.messages[1].tools[0].subagents[0];
  assert.equal(child.task, 'Check the fixtures');
  assert.equal(child.model, 'provider/child');
  assert.equal(child.status, 'completed');
  assert.deepEqual(child.cost, { amount: 0.12, currency: 'USD' });
  assert.deepEqual(child.usage, { input: 20, output: 5, cacheRead: 12, cacheWrite: 3, turns: 2 });
  assert.deepEqual(after.messages[1].toolOffsets, before.messages[1].toolOffsets);
  assert.equal(after.messages[3].tools[0].subagents, undefined);
});

test('broker uses ACP cancel and surfaces prompt and process failures', { timeout: 30_000 }, async (t) => {
  const cwd = await workspace();
  const { endpoint } = await start(t, cwd);
  const client = await connect(endpoint, t);
  const { id } = await client.request('open', { backend: 'pi', cwd });
  await client.request('send', { session: id, text: 'wait for cancel' });
  await client.snapshot(id, (s) => s.messages.at(-1)?.text === 'pi: ');
  await client.request('cancel', { session: id });
  const cancelled = await client.snapshot(id, (s) => !s.busy);
  assert.equal(cancelled.messages[1].text, 'pi: cancelled');
  assert.equal(cancelled.error, undefined);
  assert.equal(cancelled.lastTurn.outcome, 'cancelled');
  await client.request('send', { session: id, text: 'backend error' });
  const failed = await client.snapshot(id, (s) => !s.busy && s.error === 'fake prompt failed');
  assert.equal(failed.messages.at(-1).streaming, undefined);
  await client.request('send', { session: id, text: 'backend exit' });
  const exited = await client.snapshot(id, (s) => !s.busy && s.error?.includes('exited (17)'));
  assert.equal(exited.messages.at(-1).streaming, undefined);
  await assert.rejects(client.request('send', { session: id, text: 'never sent' }), /backend exited/);
  assert.equal(exited.lastTurn.outcome, 'error');
  assert.deepEqual(await client.request('list'), [{ id, backend: 'pi', cwd, busy: false, piSessionId: 'fake-pi',
    firstPrompt: 'wait for cancel', latestPrompt: 'backend exit', lastPromptAt: exited.lastPromptAt, lastTurn: exited.lastTurn }]);
});

test('broker keeps Pi context notifications separate from prompts, replies and replay', { timeout: 30_000 }, async (t) => {
  const cwd = await workspace();
  const { endpoint } = await start(t, cwd);
  const client = await connect(endpoint, t);
  const { id, piContextPaths } = await client.request('open', { backend: 'pi', cwd });
  assert.equal(piContextPaths, undefined);
  const turns = [
    ['report Pi context', [join(cwd, 'AGENTS.md')], 'pi: response'],
    ['report empty Pi context', [], 'pi: response'],
    ['plain prompt', undefined, 'pi: こんにちは'],
  ];
  for (const [index, [text, expected, answer]] of turns.entries()) {
    await client.request('send', { session: id, text });
    const done = await client.snapshot(id, (view) => !view.busy && view.lastTurn?.index === (index + 1) * 2);
    assert.deepEqual(done.piContextPaths, expected);
    assert.deepEqual(done.messages.slice(-2).map((row) => row.text), [text, answer]);
  }
});

test('broker send keeps bounded attachmentLabels on the user message without changing the ACP prompt', { timeout: 30_000 }, async (t) => {
  const cwd = await workspace();
  const { endpoint } = await start(t, cwd);
  const client = await connect(endpoint, t);
  const { id: session } = await client.request('open', { backend: 'pi', cwd });
  const prompt = 'queue echo direct\r\nThe full prompt is unchanged.';
  const fullLengthLabel = `${'あ'.repeat(255)}📎`;
  const remainingLabels = Array.from({ length: 59 }, (_, i) => `label ${i}`);
  const labels = ['notes/\r\nread\u0000me\u0085\u202e.md', null, { path: 'not a label' }, '\x1b\u2028\u2029\ud800',
    `${fullLengthLabel}outside label limit`, ...remainingLabels, 'outside array limit'];
  assert.equal(await client.request('send', { session, text: prompt, attachmentLabels: labels }), null);
  const delivered = await client.snapshot(session, (s) => !s.busy && s.lastTurn?.index === 2);
  assert.equal(delivered.messages[0].text, prompt);
  assert.deepEqual(delivered.messages[0].attachmentLabels, ['notes/readme.md', fullLengthLabel, ...remainingLabels]);
  assert.equal(delivered.messages[1].text, `pi: ${prompt}`);
  assert(!Object.hasOwn(delivered.messages[1], 'attachmentLabels'));

  const unusableLabels = [[], 'not an array', [17, '   ', '\n'.repeat(256) + 'outside inspected prefix']];
  for (const [i, attachmentLabels] of unusableLabels.entries()) {
    await client.request('send', { session, text: prompt, attachmentLabels, attachmentOffsets: [0] });
    const turn = await client.snapshot(session, (s) => !s.busy && s.lastTurn?.index === 4 + 2 * i);
    assert(!Object.hasOwn(turn.messages.at(-2), 'attachmentLabels'));
    assert(!Object.hasOwn(turn.messages.at(-2), 'attachmentOffsets'));
    assert.equal(turn.messages.at(-1).text, `pi: ${prompt}`);
  }
});

test('broker enqueue is FIFO, isolated by session, and keeps lastTurn when the next prompt starts', { timeout: 30_000 }, async (t) => {
  const cwd = await workspace();
  const { endpoint } = await start(t, cwd);
  const client = await connect(endpoint, t);
  const observer = await connect(endpoint, t);
  const { id: session } = await client.request('open', { backend: 'pi', cwd });
  const { id: other } = await observer.request('open', { backend: 'opencode', cwd });
  await client.request('send', { session, text: 'queue gate' });
  const gate = await client.snapshot(session, (s) => s.permissions.length === 1);
  const firstBody = '  queued first  \r\n日本語';
  const firstText = `${firstBody}\n\nnotes/first.md\nprivate first body`;
  const lastText = `queue echo ${'a'.repeat(300)}\nprivate last body`;
  const firstOffsets = [Buffer.byteLength(firstBody)];
  const first = await client.request('enqueue', {
    session, text: firstText, attachmentLabels: ['notes/\nfirst.md'], attachmentOffsets: firstOffsets,
  });
  const removed = await client.request('enqueue', { session, text: '\nprivate removed body', attachmentLabels: [] });
  const last = await client.request('enqueue', { session, text: lastText, attachmentLabels: ['notes/last.md', false] });
  assert.deepEqual([first, removed, last], [first.id, removed.id, last.id]
    .map((id, i) => ({ id, revision: i + 1 })));
  assert.equal(new Set([first.id, removed.id, last.id]).size, 3);
  assert([first.id, removed.id, last.id].every((id) => typeof id === 'string' && id.length > 0));
  const waiting = [
    { id: first.id, heading: 'queued first', attachmentLabels: ['notes/first.md'] }, { id: removed.id, heading: '' },
    { id: last.id, heading: lastText.slice(0, 256), attachmentLabels: ['notes/last.md'] },
  ];
  // Waiting snapshots are published before the ACK when there is no backpressure.
  const queued = client.snapshots.find((s) => s.queue?.length === 3);
  assert.equal(queued?.queueRevision, last.revision);
  assert.deepEqual(queued.queue, waiting);
  assert.deepEqual(queued.messages, gate.messages);
  assert(!JSON.stringify(queued).includes('private'));
  assert(!queued.queuePaused);
  await assert.rejects(client.request('send', { session, text: 'do not jump the queue' }), /Session is busy/);
  await assert.rejects(client.request('queue_resume', { session }), /Session is busy/);
  await assert.rejects(observer.request('queue_remove', { session: other, id: first.id }), /Unknown queued prompt/);
  assert.deepEqual(observer.snapshots, []);

  const otherText = 'queue echo independent';
  const otherAck = await observer.request('enqueue', { session: other, text: otherText });
  assert.deepEqual(otherAck, { id: otherAck.id, revision: 1 });
  assert.equal(typeof otherAck.id, 'string');
  const immediate = observer.snapshots.find((s) => s.busy && s.messages[0]?.text === otherText);
  assert.equal(immediate?.queueRevision, otherAck.revision);
  assert.equal(immediate.queue, undefined);
  const independent = await observer.snapshot(other, (s) => !s.busy && s.lastTurn?.index === 2);
  assert.deepEqual(independent.messages.map(({ text }) => text), [otherText, `opencode: ${otherText}`]);
  assert.equal(independent.queue, undefined);
  assert.equal(independent.queueRevision, otherAck.revision);
  assert.equal(client.snapshots.at(-1).busy, true);

  assert.equal(await client.request('queue_remove', { session, id: removed.id }), null);
  await assert.rejects(client.request('queue_remove', { session, id: removed.id }), /Unknown queued prompt/);
  await client.request('permission', { session, id: gate.permissions[0].id, optionId: 'yes' });
  const started = await client.snapshot(session, (s) => s.busy && s.messages.length === 4 && s.permissions.length === 1);
  assert.deepEqual(started.queue, [waiting[2]]);
  assert.equal(started.messages[2].text, firstText);
  assert.deepEqual(started.messages[2].attachmentLabels, waiting[0].attachmentLabels);
  assert.deepEqual(started.messages[2].attachmentOffsets, firstOffsets);
  const firstFinish = client.snapshots.find((s) => !s.busy && s.lastTurn?.index === 2);
  assert(firstFinish);
  assert.deepEqual(started.lastTurn, firstFinish.lastTurn);
  assert.equal(started.lastTurn.outcome, 'done');
  await assert.rejects(client.request('queue_remove', { session, id: first.id }), /Unknown queued prompt/);
  await client.request('permission', { session, id: started.permissions[0].id, optionId: 'yes' });
  const lastStarted = await client.snapshot(session, (s) => s.busy && s.messages.length === 6);
  assert.equal(lastStarted.lastTurn.index, 4);
  assert.equal(lastStarted.queue, undefined);
  const finished = await client.snapshot(session, (s) => !s.busy && s.lastTurn?.index === 6);
  const userMessages = finished.messages.filter(({ role }) => role === 'user');
  assert.deepEqual(userMessages.map(({ text }) => text), ['queue gate', firstText, lastText]);
  assert.deepEqual(userMessages.map(({ attachmentLabels }) => attachmentLabels),
    [undefined, waiting[0].attachmentLabels, waiting[2].attachmentLabels]);
  assert.equal(finished.messages.at(-1).text, `pi: ${lastText}`);
  assert.equal(finished.queue, undefined);
  assert.equal(finished.queueRevision, last.revision);
  assert(observer.snapshots.every((s) => s.id === other));

  const lateText = 'queue echo after completion';
  const lateAck = await client.request('enqueue', { session, text: lateText });
  assert.deepEqual(lateAck, { id: lateAck.id, revision: last.revision + 1 });
  assert.equal(typeof lateAck.id, 'string');
  const late = await client.snapshot(session, (s) => !s.busy && s.lastTurn?.index === 8);
  assert.equal(late.messages.at(-1).text, `pi: ${lateText}`);
  assert.equal(late.queueRevision, lateAck.revision);
});

test('broker cancel pauses queued prompts even when ACP reports end_turn', { timeout: 30_000 }, async (t) => {
  const cwd = await workspace();
  const { endpoint } = await start(t, cwd);
  const client = await connect(endpoint, t);
  const { id: session } = await client.request('open', { backend: 'pi', cwd });
  await client.request('send', { session, text: 'wait for cancel racing end_turn' });
  const { id } = await client.request('enqueue', { session, text: 'plain prompt' });
  assert.equal(await client.request('cancel', { session }), null);
  const stopped = await client.snapshot(session, (s) => !s.busy && s.queuePaused);
  assert.equal(stopped.lastTurn.outcome, 'done'); // Preserve the reported turn outcome independently of queue safety.
  assert.deepEqual(stopped.queue, [{ id, heading: 'plain prompt' }]);
  await assert.rejects(client.request('send', { session, text: 'do not jump the queue' }), /queued prompts/);
  const lateText = 'queue echo enqueued while paused';
  const late = await client.request('enqueue', { session, text: lateText });
  assert.deepEqual((await client.request('open', { backend: 'pi', cwd, session })).queue,
    [{ id, heading: 'plain prompt' }, { id: late.id, heading: lateText }]);
  assert.equal(await client.request('queue_remove', { session, id }), null);
  assert.equal(await client.request('queue_resume', { session }), null);
  const resumed = await client.snapshot(session, (s) => !s.busy && s.lastTurn?.index === 4);
  assert.deepEqual(resumed.messages.filter(({ role }) => role === 'user').map(({ text }) => text),
    ['wait for cancel racing end_turn', lateText]);
  assert.equal(resumed.queue, undefined);
  assert(!resumed.queuePaused);
});

test('broker queue pauses after ACP errors, non-success stops and late enqueue after cancellation', { timeout: 30_000 }, async (t) => {
  const cwd = await workspace();
  const { endpoint } = await start(t, cwd);
  const client = await connect(endpoint, t);
  for (const [stop, error, outcome] of [
    ['backend error', /fake prompt failed/, 'error'], ['queue stop refusal', null, 'done'],
    ['queue stop max_tokens', null, 'done'], ['queue stop missing', null, 'done'],
    ['backend exit', /backend exited/, 'error'],
  ]) {
    const { id: session } = await client.request('open', { backend: 'pi', cwd });
    await client.request('send', { session, text: 'queue gate' });
    const gate = await client.snapshot(session, (s) => s.permissions.length === 1);
    const active = await client.request('enqueue', { session, text: stop });
    const waiting = await client.request('enqueue', { session, text: 'plain prompt' });
    await client.request('permission', { session, id: gate.permissions[0].id, optionId: 'yes' });
    const paused = await client.snapshot(session, (s) => !s.busy && s.queuePaused);
    assert.equal(paused.lastTurn.outcome, outcome, stop);
    if (error) assert.match(paused.error, error);
    else assert.equal(paused.error, undefined);
    assert.deepEqual(paused.queue, [{ id: waiting.id, heading: 'plain prompt' }], stop);
    assert.deepEqual(paused.messages.filter(({ role }) => role === 'user').map(({ text }) => text), ['queue gate', stop]);
    await assert.rejects(client.request('queue_remove', { session, id: active.id }), /Unknown queued prompt/);
    if (stop === 'backend exit') {
      await assert.rejects(client.request('queue_resume', { session }), error);
      assert.deepEqual(await client.request('open', { backend: 'pi', cwd, session }), paused);
      assert.equal(await client.request('queue_remove', { session, id: waiting.id }), null);
    } else {
      assert.equal(await client.request('queue_resume', { session }), null);
      const resumed = await client.snapshot(session, (s) => !s.busy && s.lastTurn?.index === 6);
      assert.equal(resumed.messages.at(-1).text, 'pi: こんにちは');
      assert.equal(resumed.queue, undefined);
      assert(!resumed.queuePaused);
    }
  }

  const { id: session } = await client.request('open', { backend: 'pi', cwd });
  await client.request('send', { session, text: 'wait for cancel' });
  await client.request('cancel', { session });
  await client.snapshot(session, (s) => !s.busy && s.lastTurn?.outcome === 'cancelled');
  const { id } = await client.request('enqueue', { session, text: 'plain prompt' });
  const late = await client.snapshot(session, (s) => !s.busy && s.queuePaused);
  assert.deepEqual(late.queue, [{ id, heading: 'plain prompt' }]);
  assert.equal(late.messages.length, 2);
  assert.equal(await client.request('queue_resume', { session }), null);
  await client.snapshot(session, (s) => !s.busy && s.lastTurn?.index === 4);

  await client.request('send', { session, text: 'wait for cancel' });
  const discarded = await client.request('enqueue', { session, text: 'plain prompt' });
  await client.request('cancel', { session });
  await client.snapshot(session, (s) => !s.busy && s.lastTurn?.index === 6 && s.queuePaused);
  await client.request('queue_remove', { session, id: discarded.id });
  await client.request('send', { session, text: 'queue gate' });
  const next = await client.snapshot(session, (s) => s.messages.length === 8 && s.permissions.length === 1);
  await client.request('enqueue', { session, text: 'plain prompt' });
  await client.request('permission', { session, id: next.permissions[0].id, optionId: 'yes' });
  const finished = await client.snapshot(session, (s) => !s.busy && s.lastTurn?.index === 10);
  assert.equal(finished.messages.at(-1).text, 'pi: こんにちは');
  assert.equal(finished.queue, undefined);
});

test('broker limits waiting prompts and rejects queue operations that would race configuration', { timeout: 30_000 }, async (t) => {
  const cwd = await workspace();
  const { endpoint } = await start(t, cwd);
  const client = await connect(endpoint, t);
  const { id: session } = await client.request('open', { backend: 'pi', cwd });
  client.socket.cork();
  const config = client.request('set_config', { session, configId: 'model', value: 'provider/next' });
  const enqueue = assert.rejects(client.request('enqueue', { session, text: 'plain prompt' }), /Session is busy/);
  const resume = assert.rejects(client.request('queue_resume', { session }), /Session is busy/);
  client.socket.uncork();
  await Promise.all([config, enqueue, resume]);
  await client.request('send', { session, text: 'wait for cancel' });
  await assert.rejects(client.request('enqueue', { session, text: '  \n' }), /Non-empty text/);
  await assert.rejects(client.request('enqueue', { session, text: 'あ'.repeat(90_000) }), /size limit/);
  const accepted = await Promise.all(Array.from({ length: 16 }, (_, i) =>
    client.request('enqueue', { session, text: `waiting ${i}` })));
  await assert.rejects(client.request('enqueue', { session, text: 'overflow' }), /queue is full/);
  assert.deepEqual(accepted.map(({ revision }) => revision), Array.from({ length: 16 }, (_, i) => i + 1));
  const full = await client.snapshot(session, (s) => s.queue?.length === 16);
  assert.deepEqual(full.queue, accepted.map(({ id }, i) => ({ id, heading: `waiting ${i}` })));
  assert.equal(full.queueRevision, accepted.at(-1).revision);
  assert.equal(await client.request('queue_remove', { session, id: accepted[0].id }), null);
  const replacement = await client.request('enqueue', { session, text: 'replacement' });
  assert.equal(replacement.revision, full.queueRevision + 1);
  const reopened = await client.request('open', { backend: 'pi', cwd, session });
  assert.equal(reopened.queue.at(-1).id, replacement.id);
  assert.equal(reopened.queueRevision, replacement.revision);
});

test('broker restores the saved anchor path when ACP replays a Read without a path', { timeout: 30_000 }, async (t) => {
  const cwd = await workspace();
  const agent = join(cwd, 'isolated-agent');
  const folder = join(agent, 'sessions', 'fixtures');
  await mkdir(folder, { recursive: true });
  const id = randomUUID();
  const timestamp = new Date().toISOString();
  const original = join(folder, 'read-replay.jsonl');
  const saved = [
    { type: 'session', version: 3, id, cwd, timestamp },
    { type: 'message', message: { role: 'user', content: 'Read the fixture' } },
    { type: 'message', message: { role: 'assistant', content: [
      { type: 'text', text: 'Saved read summary' },
      { type: 'toolCall', id: 'saved-read', name: 'read', arguments: { path: join(cwd, 'notes', 'fixture.lua') } },
    ] } },
  ].map((entry) => JSON.stringify(entry) + '\n').join('');
  await writeFile(original, saved);
  const { endpoint } = await start(t, cwd, { ...testEnv, PI_CODING_AGENT_DIR: agent,
    CHAT_BRIDGE_PI_ARGV: JSON.stringify([process.execPath, fake, 'pi', 'read-replay']),
  });
  const client = await connect(endpoint, t);
  const imported = await client.request('pi_import', { cwd, source: id });
  assert.equal(imported.importedFrom, id);
  assert.deepEqual(imported.messages[0], { role: 'user', text: 'Read the fixture', time: '履歴' });
  const [tool] = imported.messages.at(-1).tools;
  assert.equal(tool.id, 'saved-read');
  assert.equal(tool.target, 'notes/fixture.lua');
  assert.equal(tool.status, 'completed');
  assert.deepEqual(tool.details, ['Saved read content']);
  assert.equal(await readFile(original, 'utf8'), saved);
});

test('broker leaves the original alone and discards a copy when ACP rejects load', { timeout: 30_000 }, async (t) => {
  const cwd = await workspace();
  const agent = join(cwd, 'isolated-agent');
  const folder = join(agent, 'sessions', 'fixtures');
  await mkdir(folder, { recursive: true });
  const id = randomUUID();
  const timestamp = new Date().toISOString();
  const original = join(folder, `${timestamp.replace(/[:.]/g, '-')}_${id}.jsonl`);
  const bytes = JSON.stringify({ type: 'session', version: 3, id, cwd, timestamp }) + '\n';
  await writeFile(original, bytes);
  const { endpoint } = await start(t, cwd, { ...testEnv, PI_CODING_AGENT_DIR: agent });
  const client = await connect(endpoint, t);
  assert.deepEqual((await client.request('pi_sessions', { cwd })).map((item) => item.sessionId), [id]);
  await assert.rejects(client.request('pi_import', { cwd, source: id }), /fixture refused session\/load/);
  assert.deepEqual(await client.request('list'), []);
  assert.equal(await readFile(original, 'utf8'), bytes);
  assert.deepEqual(await readdir(folder), [original.slice(folder.length + 1)]);
});

test('real Pi ACP starts a session and switches Plan mode without a model call', {
  skip: process.env.CHAT_BRIDGE_REAL_PI_SMOKE !== '1', timeout: 60_000,
}, async (t) => {
  const cwd = await workspace();
  const home = join(cwd, 'home');
  const agent = join(home, 'agent');
  const extensions = join(agent, 'extensions');
  await mkdir(extensions, { recursive: true });
  const planExtension = new URL('../home/dot_pi/agent/extensions/agent-chat-plan.ts', import.meta.url);
  await writeFile(join(extensions, 'agent-chat-plan.ts'), await readFile(planExtension));
  const { endpoint } = await start(t, cwd, {
    CHAT_BRIDGE_PI_ARGV: undefined, HOME: home, USERPROFILE: home, XDG_CONFIG_HOME: home,
    PI_CODING_AGENT_DIR: agent, PI_OFFLINE: '1', PI_SKIP_VERSION_CHECK: '1',
    // The slash commands are handled locally by the extension.
    ANTHROPIC_API_KEY: 'chat-bridge-smoke-no-prompt',
  });
  const client = await connect(endpoint, t);
  const pi = await client.request('open', { backend: 'pi', cwd });
  assert.equal(pi.backend, 'pi');
  assert.equal(pi.cwd, cwd);
  assert.equal(pi.busy, false);
  assert.deepEqual(pi.messages, []);
  assert.deepEqual(pi.permissions, []);
  const hasPlanCommands = (s) => ['planon', 'planoff'].every((name) => s.commands.some((c) => c.name === name));
  const advertised = hasPlanCommands(pi) ? pi : await client.snapshot(pi.id, hasPlanCommands);
  assert(!advertised.commands.some(({ name }) => name === 'plan'));
  const setPlan = async (enabled) => {
    const after = client.snapshots.length;
    await client.request('send', { session: pi.id, text: enabled ? '/planon' : '/planoff' });
    const result = await client.snapshot(pi.id, (s) => !s.busy && s.messages.length > 0, after);
    assert.equal(result.error, undefined);
    assert.equal(result.planMode, enabled);
    assert.match(result.messages.at(-1).text, enabled ? /^Plan mode: ON/ : /^Plan mode: OFF/);
  };
  await setPlan(true);
  const other = await connect(endpoint, t);
  assert.equal((await other.request('open', { backend: 'pi', cwd, session: pi.id })).planMode, true);
  await setPlan(false);
});

const cheapLiveModel = { provider: 'github-copilot', id: 'gpt-5.4-nano', api: 'openai-responses' };
const localFixtureModel = { provider: 'bridge-fixture', id: 'local-test', api: 'openai-completions' };

async function privateProviderCredential(agent, provider) {
  const source = join(process.env.PI_CODING_AGENT_DIR || join(homedir(), '.pi', 'agent'), 'auth.json');
  let credential;
  try {
    credential = JSON.parse((await readFile(source, 'utf8')).replace(/^\uFEFF/, ''))[provider];
  } catch {
    throw new Error('Cannot read the configured Pi credential store for the live test');
  }
  assert(credential, `No stored credential for ${provider}`);
  const dest = join(agent, 'auth.json');
  // Only the chosen provider is copied, into the isolated directory. Never
  // put credentials in command arguments, subprocess environment, or output.
  if (process.platform === 'win32') {
    const script = `
$ErrorActionPreference = 'Stop'
$acl = [System.Security.AccessControl.FileSecurity]::new()
$acl.SetAccessRuleProtection($true, $false)
$sid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
$acl.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new($sid, 'FullControl', 'Allow'))
$file = [System.IO.FileStream]::new($env:CHAT_BRIDGE_TEST_PRIVATE_PATH, 'CreateNew', 'FullControl', 'None', 4096, 'None', $acl)
$file.Dispose()
`;
    await promisify(execFile)('powershell.exe', ['-NoProfile', '-NonInteractive', '-EncodedCommand',
      Buffer.from(script, 'utf16le').toString('base64')], { windowsHide: true,
      env: { ...process.env, CHAT_BRIDGE_TEST_PRIVATE_PATH: dest } });
    await writeFile(dest, JSON.stringify({ [provider]: credential }), { flag: 'r+' });
  } else {
    await writeFile(dest, JSON.stringify({ [provider]: credential }), { flag: 'wx', mode: 0o600 });
  }
}

async function runImportSmoke(t, { liveProvider = false } = {}) {
  const model = liveProvider ? cheapLiveModel : localFixtureModel;
  const root = await workspace();
  const project = join(root, 'isolated project');
  const home = join(root, 'home');
  const agent = join(home, 'agent');
  const state = join(root, 'nvim-state');
  const sessionDir = join(agent, 'sessions', `--${project.replace(/^[/\\]/, '').replace(/[/\\:]/g, '-')}--`);
  let brokerOwnsCleanup = false;
  t.after(() => !brokerOwnsCleanup && rm(root, { recursive: true, force: true, maxRetries: 5, retryDelay: 120 }));
  await mkdir(project, { recursive: true });
  await mkdir(sessionDir, { recursive: true });
  const originalId = randomUUID();
  const marker = `fixture-marker-${randomUUID()}`;
  const followUp = 'What was my archive marker? Reply with the marker only.';
  const timestamp = new Date().toISOString();
  const original = join(sessionDir, `${timestamp.replace(/[:.]/g, '-')}_${originalId}.jsonl`);
  const archivedRunId = randomUUID();
  const subagentRoot = join(root, 'subagent temp');
  const replayDir = join(subagentRoot, 'async-subagent-results', 'completion-replay');
  await mkdir(replayDir, { recursive: true });
  await writeFile(join(replayDir, archivedRunId + '.json'), JSON.stringify({
    version: 1, runId: archivedRunId, sessionId: original, completion: {
      runId: archivedRunId, mode: 'single', state: 'complete', success: true,
      results: [{ agent: 'worker', model: 'fixture/background:high', success: true,
        usage: { input: 9, output: 2, cacheRead: 15, cacheWrite: 1, turns: 2, cost: 0.0026 } }],
    },
  }));
  const assistant = (content, stopReason) => ({ role: 'assistant', content, stopReason, model: model.id,
    provider: model.provider, api: model.api, timestamp: Date.now(),
    usage: { input: 9, output: 4, cacheRead: 0, cacheWrite: 0, totalTokens: 13,
      cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0, total: 0 } },
  });
  const record = (id, parentId, message) => ({ type: 'message', id, parentId, timestamp, message });
  const originalBytes = [
    { type: 'session', version: 3, id: originalId, cwd: project, timestamp },
    { type: 'session_info', id: '00000001', parentId: null, name: 'AgentChat archive fixture', timestamp },
    record('00000002', '00000001', { role: 'user', content: `Archive marker: ${marker}`, timestamp: Date.now() }),
    record('00000003', '00000002', assistant([
      { type: 'text', text: '保存済み\nSaved **assistant** response\n' },
      { type: 'toolCall', id: 'call_saved_first_read', name: 'read', arguments: { path: 'AGENTS.md' } },
      { type: 'toolCall', id: 'call_saved_second_read', name: 'read', arguments: { filePath: 'notes/fixture.lua' } },
      { type: 'text', text: 'Saved text between tools\n' },
      { type: 'toolCall', id: 'call_archived', name: 'subagent', arguments: { agent: 'worker', task: 'Check archived usage', async: true } },
      { type: 'toolCall', id: 'call_fixture', name: 'subagent', arguments: { agent: 'scout', task: 'Inspect the fixture marker' } },
    ], 'toolUse')),
    // Results finish in reverse read order. The cards must follow the saved
    // call positions, not the result ordering used by pi-acp session/load.
    record('00000006', '00000003', { role: 'toolResult', toolCallId: 'call_saved_second_read', toolName: 'read', isError: false,
      content: [{ type: 'text', text: 'Saved second read content' }], timestamp: Date.now() }),
    record('00000007', '00000006', { role: 'toolResult', toolCallId: 'call_saved_first_read', toolName: 'read', isError: false,
      content: [{ type: 'text', text: 'Saved first read content' }], timestamp: Date.now() }),
    record('00000008', '00000007', { role: 'toolResult', toolCallId: 'call_archived', toolName: 'subagent', isError: false,
      content: [{ type: 'text', text: 'Background task started' }], timestamp: Date.now(),
      details: { mode: 'single', runId: archivedRunId, asyncId: archivedRunId, results: [] } }),
    record('00000004', '00000008', { role: 'toolResult', toolCallId: 'call_fixture', toolName: 'subagent', isError: false,
      content: [{ type: 'text', text: 'Fixture inspected' }], timestamp: Date.now(),
      usage: { input: 9, output: 4, cacheRead: 0, cacheWrite: 0, totalTokens: 13,
        cost: { input: 0.0042, output: 0, cacheRead: 0, cacheWrite: 0, total: 0.0042 } },
      details: { results: [
        { index: 0, agent: 'scout', model: 'fixture/scout', exitCode: 0, finalOutput: 'Fixture inspected', usage: { cost: 0.0042 } },
      ] },
    }),
    record('00000005', '00000004', assistant([{ type: 'text', text: 'The fixture is ready.' }], 'stop')),
  ].map((entry) => JSON.stringify(entry)).join('\n') + '\n';
  await writeFile(original, originalBytes);

  let modelRequests = 0;
  let piLauncher = process.env.PI_ACP_PI_COMMAND;
  if (liveProvider) {
    await privateProviderCredential(agent, model.provider);
    // No extensions, user prompts, tool calls, or automatic retries in this run.
    const flags = '--no-tools --no-extensions --no-skills --no-prompt-templates --thinking off';
    if (process.platform === 'win32') {
      piLauncher = join(root, 'fixture-pi.cmd');
      await writeFile(piLauncher, `@echo off\r\ncall pi.cmd ${flags} %*\r\nexit /b %ERRORLEVEL%\r\n`);
    } else {
      piLauncher = join(root, 'fixture-pi');
      await writeFile(piLauncher, `#!/bin/sh\nexec pi ${flags} "$@"\n`);
      await chmod(piLauncher, 0o700);
    }
  } else {
    const extensions = join(agent, 'extensions');
    await mkdir(extensions);
    const extensionSource = new URL('../home/dot_pi/agent/extensions/agent-chat-context.ts', import.meta.url);
    await writeFile(join(extensions, 'agent-chat-context.ts'), await readFile(extensionSource));
    await writeFile(join(project, 'AGENTS.md'), 'Context integration test fixture.\n');
    // Only the model endpoint is simulated. Neovim, broker, pi-acp and Pi are real.
    const provider = createHttpServer(async (req, res) => {
      try {
        assert.equal(req.url, '/v1/chat/completions');
        let body = '';
        for await (const part of req) body += part;
        const payload = JSON.parse(body);
        assert.equal(payload.model, model.id);
        const userMessages = payload.messages.filter((item) => item.role === 'user');
        assert.equal(JSON.stringify(payload.messages).split('Context integration test fixture.').length - 1, 1,
          'Pi should include the rule once without AgentChat attaching a second copy');
        assert(!JSON.stringify(userMessages).includes('Context integration test fixture.'));
        assert(JSON.stringify(userMessages[0].content).includes(marker));
        assert(JSON.stringify(userMessages.at(-1).content).includes(followUp));
        assert(payload.messages.some((item) => item.role === 'tool' && JSON.stringify(item.content).includes('Fixture inspected')));
        modelRequests++;
        res.writeHead(200, { 'Content-Type': 'text/event-stream; charset=utf-8' });
        const base = { id: 'chatcmpl-pi-import', object: 'chat.completion.chunk', created: 1700000000, model: model.id };
        const emit = (choice) => res.write(`data: ${JSON.stringify({ ...base, choices: [{ index: 0, ...choice }] })}\n\n`);
        emit({ delta: { role: 'assistant', content: marker }, finish_reason: null });
        emit({ delta: {}, finish_reason: 'stop' });
        res.end('data: [DONE]\n\n');
      } catch (error) {
        t.diagnostic(error.message);
        res.writeHead(422, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ error: { message: 'Fixture did not receive the expected continuation context' } }));
      }
    });
    await new Promise((done) => provider.listen(0, '127.0.0.1', done));
    t.after(() => new Promise((done) => {
      provider.close(done);
      provider.closeAllConnections();
    }));
    await writeFile(join(agent, 'models.json'), JSON.stringify({ providers: { [model.provider]: {
      baseUrl: `http://127.0.0.1:${provider.address().port}/v1`, api: model.api, apiKey: 'local-fixture',
      models: [{ id: model.id, contextWindow: 64_000, maxTokens: 4096 }],
    } } }));
  }
  await writeFile(join(agent, 'settings.json'), JSON.stringify({ defaultProvider: model.provider, defaultModel: model.id,
    retry: { enabled: false, provider: { maxRetries: 0, timeoutMs: 15_000 } } }));

  brokerOwnsCleanup = true;
  const { endpoint, closed } = await start(t, root, {
    CHAT_BRIDGE_PI_ARGV: undefined, HOME: home, USERPROFILE: home, XDG_CONFIG_HOME: home,
    PI_CODING_AGENT_DIR: agent, PI_ACP_PI_COMMAND: piLauncher, PI_OFFLINE: '1', PI_SKIP_VERSION_CHECK: '1',
    PI_PROVIDER: undefined, PI_MODEL: undefined, PI_SESSION_ID: undefined, PI_SESSION_FILE: undefined,
    PI_SUBAGENTS_TEMP_ROOT: subagentRoot, NO_PROXY: liveProvider ? process.env.NO_PROXY : '127.0.0.1,localhost',
  }, join(state, 'nvim' + (process.platform === 'win32' ? '-data' : ''), 'chat_bridge', 'endpoint.json'));
  const nvim = await promisify(execFile)('nvim', ['--headless', '-u', 'NONE', '-i', 'NONE', '-l', nvimImportTest], {
    cwd: project, windowsHide: true, timeout: 45_000, env: { ...process.env,
      XDG_STATE_HOME: state, XDG_CONFIG_HOME: home, NVIM_APPNAME: 'nvim', PI_CODING_AGENT_DIR: agent,
      CHAT_BRIDGE_TEST_CONFIG: config, CHAT_BRIDGE_IMPORT_SOURCE: originalId,
      CHAT_BRIDGE_IMPORT_MARKER: marker, CHAT_BRIDGE_IMPORT_PROMPT: followUp, CHAT_BRIDGE_IMPORT_REPLY: marker,
      CHAT_BRIDGE_IMPORT_EXPECT_MODEL: `${model.provider}/${model.id}`, CHAT_BRIDGE_IMPORT_LIVE: liveProvider ? '1' : undefined,
    },
  });
  assert.match(nvim.stdout + nvim.stderr, /picker, child history, follow-up, and reconnect passed/);
  if (!liveProvider) assert.equal(modelRequests, 1);
  const client = await connect(endpoint, t);
  const [live] = await client.request('list');
  const imported = await waitFor(async () => {
    const current = await client.request('open', { backend: 'pi', cwd: project, session: live.id });
    return current.costBreakdown && current;
  }, 'imported Pi cost ledger');
  assert.equal(imported.costBreakdown.sub, 0.0042, 'only the charged child, not its receipt or the async notification');
  if (!liveProvider) {
    assert.equal(imported.costBreakdown.main, 0);
    assert.deepEqual(imported.piContextPaths, [join(project, 'AGENTS.md')]);
  }
  if (imported.usage?.cost) {
    assert.equal(imported.usage.cost.currency, 'USD');
    assert(Math.abs(imported.costBreakdown.main + imported.costBreakdown.sub - imported.usage.cost.amount) < 1e-9);
  }
  assert.equal(imported.importedFrom, originalId);
  assert.notEqual(imported.piSessionId, originalId);
  const background = imported.messages.flatMap((message) => message.tools ?? []).find((tool) => tool.runId === archivedRunId);
  assert.equal(background.subagents[0].model, 'fixture/background');
  assert.equal(background.subagents[0].effort, 'high');
  assert.equal(background.subagents[0].status, 'completed');
  assert.deepEqual(background.subagents[0].usage, { input: 9, output: 2, cacheRead: 15, cacheWrite: 1, turns: 2 });
  assert.equal(background.subagents[0].cost.amount, 0.0026);
  assert.equal(imported.messages.at(-1).text.trim().replace(/^`([^`]+)`$/, '$1'), marker);
  await client.request('shutdown');
  assert.deepEqual(await closed, [0, null]);
  assert.equal(await readFile(original, 'utf8'), originalBytes);
  const files = await readdir(sessionDir);
  const copyName = files.find((name) => name.endsWith(`_${imported.piSessionId}.jsonl`));
  assert(copyName, 'the continued session must be persisted under its own Pi ID');
  const [header, ...entries] = (await readFile(join(sessionDir, copyName), 'utf8')).trim().split('\n').map(JSON.parse);
  assert.equal(header.id, imported.piSessionId);
  assert.equal(header.parentSession, original);
  const newUser = entries.filter((item) => item.type === 'message' && item.message.role === 'user' && JSON.stringify(item.message.content).includes(followUp));
  assert.equal(newUser.length, 1);
  const answer = entries.findLast((item) => item.type === 'message' && item.message.role === 'assistant')?.message;
  assert(answer?.content.some((part) => part.type === 'text' && part.text.includes(marker)));
  assert.equal(answer.provider, model.provider);
  assert.equal(answer.model, model.id);
  if (liveProvider) t.diagnostic(JSON.stringify({ model: `${answer.provider}/${answer.model}`, matchedMarker: true,
    inputTokens: answer.usage?.input, outputTokens: answer.usage?.output,
    cacheReadTokens: answer.usage?.cacheRead, reportedCostUsd: answer.usage?.cost?.total }));
}

test('Neovim imports a saved Pi copy and continues it through real Pi ACP', {
  skip: process.env.CHAT_BRIDGE_REAL_PI_SMOKE !== '1', timeout: 60_000,
}, (t) => runImportSmoke(t));

test('AgentChat continuation with one live GPT-5.4 nano prompt', {
  skip: process.env.CHAT_BRIDGE_LIVE_PI_SMOKE !== '1', timeout: 60_000,
}, (t) => runImportSmoke(t, { liveProvider: true }));
