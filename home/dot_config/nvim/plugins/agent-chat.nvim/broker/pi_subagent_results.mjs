import { constants } from 'node:fs';
import { lstat, open, realpath } from 'node:fs/promises';
import { homedir, tmpdir, userInfo } from 'node:os';
import { basename, isAbsolute, join, relative, resolve, sep } from 'node:path';

const windows = process.platform === 'win32';
const maxReplayBytes = 1024 * 1024;
const readFlags = constants.O_RDONLY | (constants.O_NOFOLLOW ?? 0) | (constants.O_NONBLOCK ?? 0);
const statOptions = { bigint: true };
const utf8 = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true });
const modes = new Set(['single', 'parallel', 'chain', 'workflow']);
const terminalStates = new Set(['complete', 'failed', 'partial', 'paused', 'stopped', 'rejected']);
const thinkingLevels = new Set(['off', 'minimal', 'low', 'medium', 'high', 'xhigh', 'max']);
const sessionBasename = new RegExp(String.raw`^\d{4}-\d{2}-\d{2}T\d{2}-\d{2}-\d{2}-\d{3}Z_([A-Za-z0-9._-]+)\.jsonl$`, windows ? 'i' : '');
const pathKey = (path) => windows ? path.toLowerCase() : path;
const object = (value) => value !== null && typeof value === 'object' && !Array.isArray(value);
const uuid = (value) => typeof value === 'string' && value.length === 36
  && /^[a-f0-9]{8}-[a-f0-9]{4}-[1-8][a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$/i.test(value);

function tempScopeId() {
  // Match pi-subagents 0.91.0 src/shared/types.js (resolveTempScopeId).
  const scope = (prefix, value) => `${prefix}-${value.trim().replace(/[^A-Za-z0-9._-]+/g, '-')
    .replace(/^-+|-+$/g, '') || 'unknown'}`;
  if (typeof process.getuid === 'function') return `uid-${process.getuid()}`;
  for (const key of ['USERNAME', 'USER', 'LOGNAME']) {
    if (process.env[key]) return scope('user', process.env[key]);
  }
  try {
    const { username } = userInfo();
    if (username) return scope('user', username);
  } catch { /* fall back to home-directory scoping */ }
  const home = process.env.USERPROFILE ?? process.env.HOME;
  if (home) return scope('home', home);
  try {
    const fallback = homedir();
    if (fallback) return scope('home', fallback);
  } catch { /* last-resort shared scope */ }
  return 'shared';
}

function tempRoot() {
  const configured = process.env.PI_SUBAGENTS_TEMP_ROOT?.trim();
  return configured ? resolve(configured) : resolve(tmpdir(), `pi-subagents-${tempScopeId()}`);
}

function normalizedAbsolutePath(value) {
  if (typeof value !== 'string' || /\p{Cc}/u.test(value) || !isAbsolute(value)) return undefined;
  if (windows) {
    // Reject drive-relative, device namespace, stream and Win32 trailing-dot/space aliases.
    if (!/^(?:[a-z]:[/\\]|[/\\]{2}[^/\\?.][^/\\]*[/\\][^/\\]+)/i.test(value)
      || /[:<>"|?*]/.test(value.replace(/^[a-z]:/i, ''))
      || value.split(/[/\\]/).some((part) => part !== '.' && part !== '..' && /[ .]$/.test(part))) return undefined;
  }
  return pathKey(resolve(value));
}

function ownsReplay(owner, { sessionIds, sessionFiles, sessionsRoot }) {
  if (uuid(owner)) return sessionIds.includes(owner);
  // The replay's sessionId may be a path. Compare strings only, including for the basename fallback.
  const path = normalizedAbsolutePath(owner);
  if (!path) return false;
  if (sessionFiles.some((file) => normalizedAbsolutePath(file) === path)) return true;
  const root = normalizedAbsolutePath(sessionsRoot);
  if (!root) return false;
  const nested = relative(root, path);
  if (!nested || isAbsolute(nested) || nested === '..' || nested.startsWith(`..${sep}`)) return false;
  // Pi uses its ISO timestamp with colons and the decimal point replaced by hyphens.
  const match = sessionBasename.exec(basename(nested));
  return match !== null && sessionIds.some((id) => typeof id === 'string' && pathKey(id) === match[1]);
}

const sameEntry = (a, b) => a.dev === b.dev && a.ino === b.ino && a.birthtimeNs === b.birthtimeNs;
const regularReplay = (entry) => entry.isFile() && entry.nlink === 1n
  && entry.size > 0n && entry.size <= BigInt(maxReplayBytes);
const sameReplay = (actual, expected) => regularReplay(actual) && sameEntry(actual, expected)
  && actual.size === expected.size && actual.mtimeNs === expected.mtimeNs && actual.ctimeNs === expected.ctimeNs;

async function replayDirectories(paths, expected) {
  const entries = [];
  for (const [index, path] of paths.entries()) {
    const entry = await lstat(path, statOptions);
    if (!entry.isDirectory() || (expected && !sameEntry(entry, expected[index]))
      || pathKey(await realpath(path)) !== pathKey(path)) return undefined;
    entries.push(entry);
  }
  return entries;
}

async function readReplay(runId) {
  const root = tempRoot();
  const results = join(root, 'async-subagent-results');
  const replay = join(results, 'completion-replay');
  const file = join(replay, `${runId}.json`);
  const directories = [root, results, replay];
  const parents = await replayDirectories(directories);
  if (!parents) return undefined;
  const expected = await lstat(file, statOptions);
  if (!regularReplay(expected) || pathKey(await realpath(file)) !== pathKey(file)) return undefined;
  const handle = await open(file, readFlags);
  try {
    const unchanged = async () => sameReplay(await handle.stat(statOptions), expected)
      && await replayDirectories(directories, parents)
      && sameReplay(await lstat(file, statOptions), expected)
      && pathKey(await realpath(file)) === pathKey(file);
    if (!await unchanged()) return undefined;
    // Allow one extra byte to detect growth, without an unbounded whole-file read.
    const bytes = Buffer.allocUnsafe(Number(expected.size) + 1);
    let offset = 0;
    while (offset < bytes.length) {
      const { bytesRead } = await handle.read(bytes, offset, bytes.length - offset, offset);
      if (!bytesRead) break;
      offset += bytesRead;
    }
    if (offset !== Number(expected.size) || !await unchanged()) return undefined;
    return JSON.parse(utf8.decode(bytes.subarray(0, offset)));
  } finally {
    await handle.close();
  }
}

function label(value) {
  return typeof value === 'string' && value.length <= 256 && value.trim()
    && !/[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]/u.test(value) ? value : undefined;
}

function projectUsage(value) {
  if (!object(value)) return undefined;
  const usage = {};
  for (const key of ['input', 'output', 'cacheRead', 'cacheWrite', 'turns']) {
    if (Number.isSafeInteger(value[key]) && value[key] >= 0) usage[key] = value[key];
  }
  if (Number.isFinite(value.cost) && value.cost >= 0) usage.cost = value.cost;
  return Object.keys(usage).length ? usage : undefined;
}

function projectChild(child) {
  const agent = label(child.agent);
  let model = label(child.model);
  let thinking = thinkingLevels.has(child.thinking) ? child.thinking : undefined;
  const colon = model?.lastIndexOf(':') ?? -1;
  if (colon > 0 && thinkingLevels.has(model.slice(colon + 1))) {
    thinking ??= model.slice(colon + 1);
    model = label(model.slice(0, colon));
  }
  const usage = projectUsage(child.usage);
  return {
    ...(uuid(child.runId) ? { runId: child.runId } : {}),
    ...(agent ? { agent } : {}),
    ...(model ? { model } : {}),
    ...(thinking ? { thinking } : {}),
    ...(typeof child.success === 'boolean' ? { success: child.success } : {}),
    ...(usage ? { usage } : {}),
  };
}

/** Read only owned v1 async replay telemetry; never follow replay or child pointers. */
export async function readSubagentCompletion(runId, ownership) {
  if (!uuid(runId) || !Array.isArray(ownership?.sessionIds) || !Array.isArray(ownership?.sessionFiles)) return undefined;
  let record;
  try { record = await readReplay(runId); }
  catch { return undefined; } // Replay telemetry is best-effort, including concurrent retention cleanup.
  const completion = record?.completion;
  if (!object(record) || record.version !== 1 || record.runId !== runId || !ownsReplay(record.sessionId, ownership)
    || !object(completion) || completion.runId !== runId || !modes.has(completion.mode)
    || !terminalStates.has(completion.state)) return undefined;
  return {
    runId,
    mode: completion.mode,
    state: completion.state,
    results: Array.isArray(completion.results) ? completion.results.filter(object).map(projectChild) : [],
  };
}
