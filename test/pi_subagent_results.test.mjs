import assert from 'node:assert/strict';
import { link, mkdir, mkdtemp, realpath, rename, rm, symlink, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { dirname, join, relative, sep } from 'node:path';
import { test } from 'node:test';
import { readSubagentCompletion } from '../home/dot_config/nvim/plugins/agent-chat.nvim/broker/pi_subagent_results.mjs';

const runId = '95fa81ac-2a5a-45b0-8d70-9a7f12f44f23';
const childRunId = '7c3fd70a-a66c-4f1b-a7c6-69435ec285a2';
const sessionId = 'a4d64125-ce38-40c3-9718-a2dae10275fa';
const foreignId = '9442d35d-5b2a-412d-8fe8-97eb825ddaf6';
const windows = process.platform === 'win32';
const stamp = '2025-01-02T03-04-05-678Z';
const generated = (id) => `${stamp}_${id}.jsonl`;

function setEnv(t, env) {
  const previous = Object.entries(env).map(([key, value]) => {
    const old = process.env[key];
    if (value === undefined) delete process.env[key];
    else process.env[key] = value;
    return [key, old];
  });
  t.after(() => {
    for (const [key, old] of previous) {
      if (old === undefined) delete process.env[key];
      else process.env[key] = old;
    }
  });
}

async function fixture(t, defaultRoot = false) {
  const tmp = await realpath(await mkdtemp(join(tmpdir(), 'subagent replay test-')));
  t.after(() => rm(tmp, { recursive: true, force: true }));
  const root = join(tmp, defaultRoot
    ? (windows ? 'pi-subagents-user-Replay-User' : `pi-subagents-uid-${process.getuid()}`)
    : 'override');
  setEnv(t, defaultRoot
    ? { PI_SUBAGENTS_TEMP_ROOT: ' ', TEMP: tmp, TMP: tmp, TMPDIR: tmp, USERNAME: ' Replay User! ' }
    : { PI_SUBAGENTS_TEMP_ROOT: `  ${relative(process.cwd(), root)}  ` });
  const replay = join(root, 'async-subagent-results', 'completion-replay');
  const file = join(replay, `${runId}.json`);
  await mkdir(replay, { recursive: true });
  const sessionsRoot = join(tmp, 'Pi Sessions');
  const knownFile = join(tmp, 'Custom Session.jsonl');
  const ownership = { sessionsRoot, sessionIds: [sessionId], sessionFiles: [knownFile] };
  const read = (id = runId) => readSubagentCompletion(id, ownership);
  const write = (value) => writeFile(file, JSON.stringify(value));
  return { tmp, root, replay, file, sessionsRoot, knownFile, read, write };
}

function record(owner = sessionId, completion = {}, outer = {}) {
  return {
    version: 1, runId, sessionId: owner, completedAt: 123, expiresAt: 456,
    completion: { runId, mode: 'parallel', state: 'complete', ...completion },
    ...outer,
  };
}

const emptyCompletion = { runId, mode: 'parallel', state: 'complete', results: [] };

test('readSubagentCompletion mirrors the pi-subagents platform temp scope', async (t) => {
  const { write, read } = await fixture(t, true);
  await write(record());
  assert.deepEqual(await read(), emptyCompletion);
});

test('readSubagentCompletion accepts exact IDs, normalized known paths and Pi-generated owned basenames without inspecting session files', async (t) => {
  const { sessionsRoot, knownFile, write, read } = await fixture(t);
  await write(record());
  assert.deepEqual(await read(), emptyCompletion);
  const alternate = `${dirname(knownFile)}${sep}.${sep}Custom Session.jsonl`;
  await write(record(windows ? alternate.toUpperCase().replaceAll('\\', '/') : alternate));
  assert.deepEqual(await read(), emptyCompletion);
  await write(record(join(sessionsRoot, '--encoded-workspace--', generated(sessionId))));
  assert.deepEqual(await read(), emptyCompletion);
  await write(record(join(sessionsRoot, '--encoded-workspace--', generated(sessionId)).toUpperCase()));
  assert.deepEqual(await read(), windows ? emptyCompletion : undefined);
});

test('readSubagentCompletion ignores missing/misplaced, oversized, malformed and misidentified replays', async (t) => {
  const { file, replay, read, write } = await fixture(t);
  const name = `${runId}.json`;
  await writeFile(join(dirname(replay), name), JSON.stringify(record()));
  assert.equal(await read(), undefined); // Not the replay directory.
  for (const id of [`../${runId}`, `${runId}\n`, 'not-a-uuid', `${runId}.json`]) {
    assert.equal(await read(id), undefined, id);
  }
  for (const invalid of [record(sessionId, {}, { version: 2 }), record(sessionId, {}, { runId: childRunId }),
    record(sessionId, { runId: childRunId }), record(sessionId, { mode: 'not-a-mode' }), record(sessionId, { state: 'running' })]) {
    await write(invalid);
    assert.equal(await read(), undefined);
  }
  await writeFile(file, Buffer.from([0xff, 0x7b, 0x7d]));
  assert.equal(await read(), undefined);
  await writeFile(file, '{');
  assert.equal(await read(), undefined);
  await write(record(sessionId, {}, { ignored: 'x'.repeat(1024 * 1024) }));
  assert.equal(await read(), undefined);
  await rm(file);
  await mkdir(file);
  assert.equal(await read(), undefined);
});

test('readSubagentCompletion refuses foreign or spoofed ownership', async (t) => {
  const { sessionsRoot, knownFile, tmp, write, read } = await fixture(t);
  const name = generated(sessionId);
  const badOwners = [null, { sessionId }, foreignId, sessionId.toUpperCase(), `prefix_${sessionId}`,
    name, `${knownFile}.extra`, join(sessionsRoot + '-extra', name),
    join(sessionsRoot, generated(foreignId)), join(sessionsRoot, `custom_${sessionId}.jsonl`),
    join(sessionsRoot, `${stamp}_prefix_${sessionId}.jsonl`), join(sessionsRoot, name + '.bak'),
    `${sessionsRoot}${sep}..${sep}${name}`, join(tmp, 'elsewhere', name), join(sessionsRoot, '\0', name)];
  if (windows) badOwners.push(`\\\\?\\${knownFile}`, `${knownFile}:stream`, join(sessionsRoot, '.. ', name));
  for (const owner of badOwners) {
    await write(record(owner, { sessionId, sessionFile: knownFile }, { sessionFile: knownFile }));
    assert.equal(await read(), undefined, JSON.stringify(owner));
  }
});

test('readSubagentCompletion rejects a hardlinked replay', async (t) => {
  const { tmp, file, write, read } = await fixture(t);
  await write(record());
  await link(file, join(tmp, 'second-name.json'));
  assert.equal(await read(), undefined);
});

test('readSubagentCompletion rejects redirected replay directories and files', async (t) => {
  const { tmp, root, replay, file, write, read } = await fixture(t);
  await write(record());
  const outside = join(tmp, 'relocated');
  await rename(root, outside);
  await symlink(outside, root, windows ? 'junction' : 'dir');
  assert.equal(await read(), undefined, 'redirected temp root');
  await rm(root);
  await rename(outside, root);
  await rename(replay, outside);
  await symlink(outside, replay, windows ? 'junction' : 'dir');
  assert.equal(await read(), undefined, 'redirected replay directory');
  await rm(replay);
  await mkdir(replay);
  try { await symlink(join(outside, `${runId}.json`), file, 'file'); }
  catch (error) {
    if (windows && error.code === 'EPERM') {
      t.diagnostic('File symlinks require Windows Developer Mode or elevated privilege; both junction checks passed');
      return;
    }
    throw error;
  }
  assert.equal(await read(), undefined, 'symlinked replay file');
});

test('readSubagentCompletion projects only sanitized child telemetry and preserves model suffix semantics', async (t) => {
  const { tmp, write, read } = await fixture(t);
  const pointer = join(tmp, 'untrusted pointer'); // Does not exist and must not be required.
  const usage = { input: 5, output: 9, cacheRead: 0, cacheWrite: 3, cost: 0.125, turns: 2 };
  const value = record(sessionId, {
    sessionFile: pointer, archivePath: pointer, workflowReceiptPath: pointer, success: true,
    results: [{ runId: childRunId, agent: 'reviewer', model: 'provider/model:2025:xhigh', success: false,
      usage: { ...usage, extra: 'private' }, sessionFile: pointer, transcriptPath: pointer,
      artifactPaths: { outputPath: pointer }, structuredOutputPath: pointer, structuredOutput: { private: true },
      output: 'private', error: 'private' },
    { agent: 'bad\u001b[0m', model: 'provider/model:custom', thinking: 'low', success: 'true', runId: pointer,
      usage: { input: 3.5, output: '9', cacheRead: -1, cacheWrite: Number.MAX_SAFE_INTEGER + 1, cost: -5, turns: 1 } },
    { agent: 'x'.repeat(257), model: 'provider/model:MAX', thinking: 'unknown', usage: { cost: '0.5' } },
    { model: { id: 'hidden' }, usage: [{ input: 10 }] }, null, 'private', []],
  }, { archivePath: pointer });
  await write(value);
  assert.deepEqual(await read(), { ...emptyCompletion, results: [
    { runId: childRunId, agent: 'reviewer', model: 'provider/model:2025', thinking: 'xhigh', success: false, usage },
    { model: 'provider/model:custom', thinking: 'low', usage: { turns: 1 } },
    { model: 'provider/model:MAX' }, {},
  ] });
});
