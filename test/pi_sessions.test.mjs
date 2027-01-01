import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { link, mkdir, mkdtemp, readFile, readdir, realpath, rename, rm, stat, symlink, truncate, utimes, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { basename, dirname, join, sep } from 'node:path';
import { test } from 'node:test';
import { promisify } from 'node:util';
import { forkPiSession, listPiSessions, piSessionCostReader } from '../home/dot_config/nvim/plugins/agent-chat.nvim/broker/pi_history.mjs';

const windows = process.platform === 'win32';
const timestamp = '2025-01-02T03:04:05.678Z';
const header = (cwd, id, extra = {}) => ({ type: 'session', version: 3, id, timestamp, cwd, ...extra });
const jsonl = (...entries) => entries.map((entry) => JSON.stringify(entry) + '\n').join('');
const user = (content, extra = {}) => ({ type: 'message', message: { role: 'user', content }, ...extra });

async function fixture(t) {
  const tmp = await realpath(await mkdtemp(join(tmpdir(), 'pi sessions test-')));
  const prior = process.env.PI_CODING_AGENT_DIR;
  const agent = join(tmp, 'agent');
  const sessions = join(agent, 'sessions');
  const cwd = join(tmp, 'Work Space');
  const other = join(tmp, 'Work Space-extra');
  const collision = join(sessions, `--${cwd.replace(/^[/\\]/, '').replace(/[/\\:]/g, '-')}--`);
  await Promise.all([mkdir(cwd), mkdir(other), mkdir(collision, { recursive: true })]);
  process.env.PI_CODING_AGENT_DIR = agent;
  t.after(async () => {
    if (prior === undefined) delete process.env.PI_CODING_AGENT_DIR;
    else process.env.PI_CODING_AGENT_DIR = prior;
    await rm(tmp, { recursive: true, force: true });
  });
  return { tmp, cwd, other, sessions, folder: collision };
}

test('Pi cost ledger splits recorded charges without adding child receipts or guessing unknown costs', async (t) => {
  const { cwd, other, folder } = await fixture(t);
  const path = join(folder, 'costs.jsonl');
  const usage = (total) => ({ cost: { total } });
  const records = [header(cwd, 'costs'),
    { type: 'message', message: { role: 'assistant', usage: usage(1) } },
    { type: 'usage', kind: 'cache_warm', usage: usage(0.25) },
    { type: 'compaction', usage: usage(0.125) },
    { type: 'branch_summary', usage: usage(0.125) },
    { type: 'usage', kind: 'subagent', usage: usage(0.5) },
    { type: 'message', message: { role: 'toolResult', toolName: 'subagent_wait', usage: usage(0.25),
      details: { totalCost: { costUsd: 13 } } } },
    { type: 'custom_message', customType: 'subagent-notify', details: { cost: 7 } },
  ];
  const read = piSessionCostReader(cwd, 'costs');
  assert.equal(await read(), undefined);
  await writeFile(path, jsonl(...records));
  assert.deepEqual(await read(), { main: 1.5, sub: 0.75, currency: 'USD' });
  assert.equal(await piSessionCostReader(other, 'costs')(), undefined);
  await writeFile(path, jsonl(...records, { type: 'usage', kind: 'unknown', usage: usage(3) }));
  assert.equal(await read(), undefined);
  await writeFile(path, jsonl(...records) + '{"type":');
  assert.equal(await read(), undefined);
  await writeFile(path, jsonl(records[0], records[1]));
  assert.deepEqual(await read(), { main: 1, sub: 0, currency: 'USD' });
});

test('listPiSessions matches the canonical header cwd, sorts activity, and finds names or first user text', async (t) => {
  const { cwd, other, folder, sessions } = await fixture(t);
  const nativeCwd = windows ? cwd.toUpperCase().replaceAll('\\', '/') : cwd;
  const later = '2025-02-03T04:05:06.789Z';
  await writeFile(join(folder, 'not-the-id.jsonl'), jsonl(header(nativeCwd, 'custom.id_2', { extra: 'x'.repeat(3000) }), user('ignored'),
    { type: 'session_info', name: '  Workspace  plan ', timestamp: later }));
  await writeFile(join(sessions, 'unencoded.jsonl'), jsonl(header(cwd, 'unnamed'),
    user([{ type: 'image' }, { type: 'text', text: 'first\nmessage' }]), user('second'),
    { type: 'session_info', name: 'Cleared' }, { type: 'session_info', name: ' ' }));
  await writeFile(join(folder, 'different-cwd.jsonl'), jsonl(header(other, 'outside')));
  await writeFile(join(folder, 'relative-cwd.jsonl'), jsonl(header('.', 'relative')));
  await writeFile(join(folder, 'malformed.jsonl'), 'not JSON\n');
  assert.deepEqual(await listPiSessions(`${cwd}${sep}.${sep}`), [
    { sessionId: 'custom.id_2', title: 'Workspace plan', updatedAt: later },
    { sessionId: 'unnamed', title: 'first message', updatedAt: timestamp },
  ]);
  await assert.rejects(forkPiSession(cwd, 'outside'), /different workspace/);
  await assert.rejects(listPiSessions('.'), /absolute workspace/);
});

test('forkPiSession preserves native lineage and all branches, including a complete record without LF', async (t) => {
  const { cwd, folder } = await fixture(t);
  const source = join(folder, `${timestamp.replace(/[:.]/g, '-')}_source.id.jsonl`);
  const first = user('Question', { id: 'first', parentId: null });
  const left = { type: 'label', id: 'left', parentId: 'first', targetId: 'first', label: 'branch 😀' };
  const right = { type: 'session_info', id: 'right', parentId: 'first', name: 'Named fork' };
  const body = `${jsonl(first, left).replaceAll('\n', '\r\n')}  ${JSON.stringify(right)} `;
  const original = jsonl(header(cwd, 'source.id', { version: 2, parentSession: 'older.jsonl', custom: 'field' })) + body;
  await writeFile(source, original, { mode: 0o644 });
  const fork = await forkPiSession(cwd, 'source.id');
  assert.equal(fork.sourceId, 'source.id');
  assert.equal(fork.title, 'Named fork');
  assert.equal(dirname(fork.path), folder);
  assert.match(fork.sessionId, /^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$/);
  const output = await readFile(fork.path, 'utf8');
  const endOfHeader = output.indexOf('\n');
  const newHeader = JSON.parse(output.slice(0, endOfHeader));
  assert.equal(basename(fork.path), `${newHeader.timestamp.replace(/[:.]/g, '-')}_${fork.sessionId}.jsonl`);
  assert(newHeader.timestamp > timestamp);
  assert.deepEqual(newHeader, header(cwd, fork.sessionId, {
    version: 2, timestamp: newHeader.timestamp, parentSession: source, custom: 'field',
  }));
  assert.equal(output.slice(endOfHeader + 1), body + '\n');
  assert.equal(await readFile(source, 'utf8'), original);
  if (windows) {
    const script = `
$ErrorActionPreference = 'Stop'
$acl = Get-Acl -LiteralPath $env:PI_TEST_FILE
$sid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
if (!$acl.AreAccessRulesProtected -or $acl.Access.Count -ne 1 -or
    $acl.Access[0].IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]) -ne $sid) { exit 1 }
`;
    await promisify(execFile)(join(process.env.SystemRoot, 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe'),
      ['-NoProfile', '-NonInteractive', '-EncodedCommand', Buffer.from(script, 'utf16le').toString('base64')], {
        windowsHide: true, env: { ...process.env, PI_TEST_FILE: fork.path },
      });
  } else assert.equal((await stat(fork.path)).mode & 0o777, 0o600);
  assert.equal((await listPiSessions(cwd))[0].sessionId, fork.sessionId);
  await fork.discard();
  await fork.discard();
  assert.deepEqual(await readdir(folder), [basename(source)]);
});

test('forkPiSession opens deep Windows histories without a legacy MAX_PATH limit', { skip: !windows }, async (t) => {
  const { cwd, folder } = await fixture(t);
  const deep = join(folder, 'workspace'.padEnd(95, '-'), 'subagent-run'.padEnd(90, '-'), 'run-0');
  await mkdir(deep, { recursive: true });
  const source = join(deep, 'history.jsonl');
  const original = jsonl(header(cwd, 'deep-history'), user('Keep the original'));
  assert(source.length > 260);
  await writeFile(source, original);
  const fork = await forkPiSession(cwd, 'deep-history');
  assert.equal(dirname(fork.path), deep);
  assert.equal((await readFile(fork.path, 'utf8')).split('\n')[1], JSON.stringify(user('Keep the original')));
  await fork.discard();
  assert.deepEqual(await readdir(deep), ['history.jsonl']);
  assert.equal(await readFile(source, 'utf8'), original);
});

test('workspace picker hides Pi subagent runs without removing them from explicit import', async (t) => {
  const { cwd, folder } = await fixture(t);
  const name = (id, value) => writeFile(join(folder, `${id}.jsonl`), jsonl(header(cwd, id),
    { type: 'session_info', name: value }));
  await name('worker-run', 'subagent-worker-9d3691f4-b2a6-4712-8307-bb18133313fe');
  await name('review-run', 'subagent-review-docs-8b181222-e638-4ac6-9b5e-a5246f8047cd');
  await name('suffixed-run', 'subagent-worker-660bc9a8-e3bd-4d37-86cc-d95d9d008ae3 (run-0)');
  await name('manual-chat', 'subagent-worker notes');
  assert.deepEqual((await listPiSessions(cwd, new Set())).map(({ sessionId }) => sessionId), ['manual-chat']);
  assert.equal((await listPiSessions(cwd)).length, 4);
});

test('workspace picker groups unchanged copies without hiding distinct chats or continuations', async (t) => {
  const { cwd, folder } = await fixture(t);
  const body = jsonl(user('Same title'));
  const source = join(folder, 'source.jsonl');
  await writeFile(source, jsonl(header(cwd, 'source')) + body.trimEnd());
  await writeFile(join(folder, 'independent.jsonl'), jsonl(header(cwd, 'independent')) + body);
  const copy = await forkPiSession(cwd, 'source');
  const nested = await forkPiSession(cwd, copy.sessionId);
  const continued = await forkPiSession(cwd, 'source');
  await writeFile(continued.path, jsonl(header(cwd, continued.sessionId, { parentSession: source }))
    + body + jsonl(user('A different follow-up')));
  const alternate = await forkPiSession(cwd, nested.sessionId);
  await writeFile(alternate.path, jsonl(header(cwd, alternate.sessionId, { parentSession: nested.path }))
    + body + jsonl(user('An alternate follow-up')));
  const picker = async (...open) => (await listPiSessions(cwd, new Set(open))).map((item) => item.sessionId).sort();
  const separate = [continued.sessionId, alternate.sessionId, 'independent'].sort();
  assert.deepEqual(await picker(), separate);
  assert.deepEqual(await picker(nested.sessionId), separate);
  assert.deepEqual(await picker(continued.sessionId), [alternate.sessionId, 'independent'].sort());
  assert.equal((await listPiSessions(cwd)).length, 6);
});

test('workspace picker hides a short copy when its parent continues but keeps divergent and independent chats', async (t) => {
  const { cwd, folder } = await fixture(t);
  const source = join(folder, 'source.jsonl');
  const shared = jsonl(user('Same title'));
  await writeFile(source, jsonl(header(cwd, 'source')) + shared);
  const short = await forkPiSession(cwd, 'source');
  const branch = await forkPiSession(cwd, 'source');
  const extended = shared + jsonl(user('Parent follow-up'));
  await writeFile(source, jsonl(header(cwd, 'source')) + extended);
  await writeFile(branch.path, jsonl(header(cwd, branch.sessionId, { parentSession: source }))
    + shared + jsonl(user('Branch follow-up')));
  await writeFile(join(folder, 'independent.jsonl'), jsonl(header(cwd, 'independent')) + extended);

  const ids = async (openIds) => (await listPiSessions(cwd, openIds)).map(({ sessionId }) => sessionId).sort();
  assert.deepEqual(await ids(new Set()), [branch.sessionId, 'independent', 'source'].sort());
  assert.deepEqual(await ids(), [branch.sessionId, short.sessionId, 'independent', 'source'].sort());
});

test('forkPiSession drops only an invalid unterminated tail and rejects complete corrupt records', async (t) => {
  const { cwd, folder } = await fixture(t);
  const path = join(folder, 'active.jsonl');
  const body = jsonl(user('Hello'));
  const start = jsonl(header(cwd, 'active'));
  const torn = Buffer.concat([Buffer.from(`${start}${body}{"type":"message","text":"`), Buffer.from([0xf0, 0x9f])]);
  await writeFile(path, torn);
  const fork = await forkPiSession(cwd, 'active');
  const output = await readFile(fork.path, 'utf8');
  assert.equal(output.slice(output.indexOf('\n') + 1), body);
  assert.deepEqual(await readFile(path), torn);
  await fork.discard();
  for (const tail of ['{broken}\n', `broken\n${body}`, 'null', '{"type":"session"}']) {
    await writeFile(path, start + body + tail);
    await assert.rejects(forkPiSession(cwd, 'active'), /Invalid Pi session record at line 3/);
    assert.deepEqual(await listPiSessions(cwd), []);
    assert.deepEqual(await readdir(folder), ['active.jsonl']);
  }
});

test('forkPiSession takes an exact safe ID, rejects duplicates and does not discard a replacement', async (t) => {
  const { cwd, folder } = await fixture(t);
  const source = join(folder, 'source.jsonl');
  const original = jsonl(header(cwd, 'source'), user('prompt'));
  await writeFile(source, original);
  for (const value of [source, '../source', '..\\source', 'C:stream', '', null]) {
    await assert.rejects(forkPiSession(cwd, value), /Invalid Pi source session ID/);
  }
  await assert.rejects(forkPiSession(cwd, 'Source'), /not found/);
  const dup = join(folder, 'duplicate.jsonl');
  await writeFile(dup, original);
  await assert.rejects(forkPiSession(cwd, 'source'), /Ambiguous/);
  assert.deepEqual(await listPiSessions(cwd), []);
  await rm(dup);
  const fork = await forkPiSession(cwd, 'source');
  await rename(fork.path, `${fork.path}.old`);
  await writeFile(fork.path, 'replacement');
  await assert.rejects(fork.discard(), /replaced Pi fork/);
  assert.equal(await readFile(fork.path, 'utf8'), 'replacement');
  assert.equal(await readFile(source, 'utf8'), original);
});

test('Pi sessions never follow directory links or use linked transcripts', async (t) => {
  const { tmp, cwd, folder, sessions } = await fixture(t);
  const outside = join(tmp, 'outside');
  await mkdir(outside);
  const source = join(outside, 'outside.jsonl');
  await writeFile(source, jsonl(header(cwd, 'outside'), user('private')));
  await symlink(outside, join(sessions, 'redirect'), windows ? 'junction' : 'dir');
  try { await symlink(source, join(folder, 'link.jsonl'), 'file'); }
  catch (error) { if (!windows || error.code !== 'EPERM') throw error; }
  await link(source, join(folder, 'hardlink.jsonl'));
  assert.deepEqual(await listPiSessions(cwd), []);
  await assert.rejects(forkPiSession(cwd, 'outside'), /not found/);
  await rm(sessions, { recursive: true });
  await symlink(outside, sessions, windows ? 'junction' : 'dir');
  await assert.rejects(listPiSessions(cwd), /Unsafe.*directory/);
  await assert.rejects(forkPiSession(cwd, 'outside'), /Unsafe.*directory/);
});

test('Pi sessions use the default home store when PI_CODING_AGENT_DIR is absent', async (t) => {
  const { tmp, cwd } = await fixture(t);
  const homeEnv = windows ? 'USERPROFILE' : 'HOME';
  const priorHome = process.env[homeEnv];
  t.after(() => {
    if (priorHome === undefined) delete process.env[homeEnv];
    else process.env[homeEnv] = priorHome;
  });
  delete process.env.PI_CODING_AGENT_DIR;
  process.env[homeEnv] = tmp;
  assert.deepEqual(await listPiSessions(cwd), []);
  const sessions = join(tmp, '.pi', 'agent', 'sessions');
  await mkdir(sessions, { recursive: true });
  await writeFile(join(sessions, 'saved.jsonl'), jsonl(header(cwd, 'saved')));
  assert.deepEqual(await listPiSessions(cwd), [{ sessionId: 'saved', title: 'Untitled Pi session', updatedAt: timestamp }]);
});

test('Pi history lists recent sessions even when the workspace exceeds the scan budget', async (t) => {
  const { cwd, folder } = await fixture(t);
  const saved = (id, extra = '') => writeFile(join(folder, `${id}.jsonl`), jsonl(header(cwd, id), user(id)) + extra);
  const setActivity = (id, seconds) => utimes(join(folder, `${id}.jsonl`), seconds, seconds);
  await saved('oldest');
  await setActivity('oldest', 1);
  for (let i = 0; i < 4; i++) {
    const id = `large-${i}`;
    // An unfinished append is ignored, but its bytes still count toward the scan budget.
    await saved(id, '{');
    await truncate(join(folder, `${id}.jsonl`), 32 * 1024 * 1024);
    await setActivity(id, 2 + i);
  }
  await saved('newest');
  await setActivity('newest', 6);

  for (const openIds of [undefined, new Set(['large-3'])]) {
    assert.deepEqual((await listPiSessions(cwd, openIds)).map(({ sessionId }) => sessionId),
      openIds ? ['large-1', 'large-2', 'newest'] : ['large-1', 'large-2', 'large-3', 'newest']);
  }
  const fork = await forkPiSession(cwd, 'oldest');
  assert.equal(fork.title, 'oldest');
  await fork.discard();
});

test('Pi sessions bound individual reads and the directory walk', async (t) => {
  const { cwd, folder } = await fixture(t);
  const path = join(folder, 'big.jsonl');
  await writeFile(path, jsonl(header(cwd, 'big')));
  await truncate(path, 33 * 1024 * 1024);
  assert.deepEqual(await listPiSessions(cwd), []);
  await assert.rejects(forkPiSession(cwd, 'big'), /byte limit/);
  await mkdir(join(folder, ...Array(9).fill('nested')), { recursive: true });
  await assert.rejects(listPiSessions(cwd), /directory depth limit/);
});
