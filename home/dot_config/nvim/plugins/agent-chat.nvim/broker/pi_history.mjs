import { execFile } from 'node:child_process';
import { createHash, randomUUID } from 'node:crypto';
import { constants } from 'node:fs';
import { link, lstat, open, opendir, realpath, stat, unlink } from 'node:fs/promises';
import { homedir } from 'node:os';
import { isAbsolute, join, resolve, toNamespacedPath } from 'node:path';
import { Readable } from 'node:stream';
import { pipeline } from 'node:stream/promises';
import { promisify } from 'node:util';

const windows = process.platform === 'win32';
const maxEntries = 10_000;
const maxDepth = 8;
const maxHeaderBytes = 64 * 1024;
const maxSessionBytes = 32 * 1024 * 1024;
const maxScanBytes = 128 * 1024 * 1024;
const maxResults = 200;
const maxCacheEntries = 2000;
const readFlags = constants.O_RDONLY | (constants.O_NOFOLLOW ?? 0) | (constants.O_NONBLOCK ?? 0);
const utf8 = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true });
const validId = (id) => typeof id === 'string' && id.length <= 255
  && /^[A-Za-z0-9](?:[A-Za-z0-9._-]*[A-Za-z0-9])?$/.test(id);
const pathKey = (path) => windows ? path.toLowerCase() : path;
const readTimestamp = (value) => typeof value === 'string' ? Date.parse(value) : NaN;
const sameFile = (a, b) => a.dev === b.dev && a.ino === b.ino && a.birthtimeNs === b.birthtimeNs;
const regular = (entry) => entry.isFile() && entry.nlink === 1n;
const skippable = (error) => ['ENOENT', 'ENOTDIR', 'EACCES', 'EPERM', 'ELOOP', 'PI_SESSION_FILE'].includes(error.code);
const metadataCache = new Map();

function metadataCacheKey(path, entry) {
  return `${pathKey(path)}\0${entry.mtimeNs}\0${entry.size}`;
}

function getCachedMetadata(path, entry) {
  const key = metadataCacheKey(path, entry);
  const cached = metadataCache.get(key);
  if (!cached || !sameFile(cached, entry)) return undefined;
  metadataCache.delete(key);
  metadataCache.set(key, cached);
  return cached;
}

function setCachedMetadata(path, entry, value) {
  const key = metadataCacheKey(path, entry);
  metadataCache.delete(key);
  metadataCache.set(key, { ...value, dev: entry.dev, ino: entry.ino, birthtimeNs: entry.birthtimeNs,
    size: entry.size, mtimeNs: entry.mtimeNs });
  while (metadataCache.size > maxCacheEntries) {
    metadataCache.delete(metadataCache.keys().next().value);
  }
}

function hashBytes(bytes) {
  return createHash('sha256').update(bytes).digest('hex');
}

function fileError(message) {
  return Object.assign(new Error(message), { code: 'PI_SESSION_FILE' });
}

function absoluteWorkspace(path) {
  if (typeof path !== 'string' || path.includes('\0') || !isAbsolute(path) ||
      (windows && !/^(?:[a-z]:[/\\]|[/\\]{2}[^/\\?.][^/\\]*[/\\][^/\\]+)/i.test(path))) return null;
  return resolve(path);
}

async function workspace(cwd) {
  const requested = absoluteWorkspace(cwd);
  if (!requested) throw new Error('Pi sessions require an absolute workspace cwd');
  const path = await realpath(requested);
  const entry = await stat(path, { bigint: true });
  if (!entry.isDirectory()) throw new Error('Pi session cwd is not a directory');
  return { requested, path, entry };
}

async function matchesWorkspace(cwd, target) {
  const path = absoluteWorkspace(cwd);
  if (!path) return false;
  // Do not resolve arbitrary paths from untrusted headers (e.g. a Windows network share).
  const key = pathKey(path);
  if (key !== pathKey(target.path) && key !== pathKey(target.requested)) return false;
  if (path === target.path && !windows) return true;
  try { return sameFile(await stat(path, { bigint: true }), target.entry); }
  catch (error) { if (skippable(error)) return false; throw error; }
}

export function sessionsRoot() {
  let agent = process.env.PI_CODING_AGENT_DIR || join(homedir(), '.pi', 'agent');
  if (agent === '~' || agent.startsWith('~/') || (windows && agent.startsWith('~\\'))) {
    agent = join(homedir(), agent.slice(2));
  }
  return resolve(agent, 'sessions');
}

async function directory(path, expected) {
  const entry = await lstat(path, { bigint: true });
  if (!entry.isDirectory() || (expected && !sameFile(entry, expected)) ||
      pathKey(await realpath(path)) !== pathKey(path)) {
    throw new Error(`Unsafe or changed Pi sessions directory: ${path}`);
  }
  return entry;
}

async function withSource(candidate, read) {
  const { folder, path } = candidate;
  await directory(folder.path, folder.entry);
  const entry = await lstat(path, { bigint: true });
  if (!regular(entry) || (candidate.entry && !sameFile(entry, candidate.entry))) {
    throw fileError(`Unsafe or changed Pi session file: ${path}`);
  }
  const handle = await open(path, readFlags);
  try {
    const opened = await handle.stat({ bigint: true });
    await directory(folder.path, folder.entry);
    if (!regular(opened) || !sameFile(opened, entry) || pathKey(await realpath(path)) !== pathKey(path)) {
      throw fileError(`Unsafe or changed Pi session file: ${path}`);
    }
    return await read(handle, opened);
  } finally {
    await handle.close();
  }
}

async function readBytes(handle, length, position = 0) {
  const buffer = Buffer.allocUnsafe(length);
  let offset = 0;
  while (offset < length) {
    const { bytesRead } = await handle.read(buffer, offset, length - offset, position + offset);
    if (!bytesRead) break;
    offset += bytesRead;
  }
  return buffer.subarray(0, offset);
}

async function readHeader(handle, size, charge) {
  const buffer = Buffer.allocUnsafe(Math.min(size, maxHeaderBytes));
  let offset = 0;
  let charged = 0;
  while (offset < buffer.length) {
    // Most headers fit in the first KiB. Do not count 64 KiB of unrelated
    // transcript body for every file in the shared session store.
    const length = Math.min(Math.max(1024, offset), buffer.length - offset);
    charge(length);
    charged += length;
    const { bytesRead } = await handle.read(buffer, offset, length, offset);
    if (!bytesRead) break;
    const chunk = buffer.subarray(offset, offset + bytesRead);
    offset += bytesRead;
    if (chunk.includes(10)) break;
  }
  return { bytes: buffer.subarray(0, offset), charged };
}

function parseHeader(bytes, path) {
  const newline = bytes.indexOf(10);
  if (newline >= maxHeaderBytes || (newline < 0 && bytes.length >= maxHeaderBytes)) {
    throw fileError(`Pi session header exceeds the size limit: ${path}`);
  }
  let header;
  try { header = JSON.parse(utf8.decode(newline < 0 ? bytes : bytes.subarray(0, newline))); }
  catch { throw fileError(`Invalid Pi session header: ${path}`); }
  if (header?.type !== 'session' || !validId(header.id) || !absoluteWorkspace(header.cwd) ||
      (header.version !== undefined && (!Number.isSafeInteger(header.version) || header.version < 1))) {
    throw fileError(`Invalid Pi session header: ${path}`);
  }
  return { header, bodyStart: newline < 0 ? bytes.length : newline + 1 };
}

async function scanSessions(target, sourceId) {
  const root = sessionsRoot();
  const matches = new Map();
  let mismatch = false;
  let scanned = 0;
  let bytesLeft = maxScanBytes;
  const charge = (length) => {
    if (length > bytesLeft) {
      throw Object.assign(new Error('Pi sessions scan exceeds the byte limit'), { code: 'PI_SESSION_SCAN_BUDGET' });
    }
    bytesLeft -= length;
  };

  async function scan(path, depth) {
    const folder = { path, entry: await directory(path) };
    const dir = await opendir(path);
    try { await directory(path, folder.entry); }
    catch (error) { await dir.close(); throw error; }
    for await (const entry of dir) {
      if (++scanned > maxEntries) throw new Error('Pi sessions scan exceeds the directory entry limit');
      const path = join(folder.path, entry.name);
      if (entry.isDirectory()) {
        if (depth >= maxDepth) throw new Error('Pi sessions scan exceeds the directory depth limit');
        await scan(path, depth + 1);
      } else if (entry.isFile() && entry.name.endsWith('.jsonl')) {
        const candidate = { folder, path };
        try {
          await directory(folder.path, folder.entry);
          const statEntry = await lstat(path, { bigint: true });
          if (!regular(statEntry) || pathKey(await realpath(path)) !== pathKey(path)) {
            throw fileError(`Unsafe or changed Pi session file: ${path}`);
          }
          const cached = getCachedMetadata(path, statEntry);
          let header;
          if (cached) {
            charge(cached.headerCharge);
            header = cached.header;
            if (!header) throw fileError(`Invalid Pi session header: ${path}`);
          } else {
            await withSource({ ...candidate, entry: statEntry }, async (handle, opened) => {
              const { bytes, charged } = await readHeader(handle, Number(opened.size), charge);
              try {
                ({ header } = parseHeader(bytes, path));
              } catch (error) {
                if (error.code === 'PI_SESSION_FILE') setCachedMetadata(path, opened, { headerCharge: charged, header: null });
                throw error;
              }
              setCachedMetadata(path, opened, { headerCharge: charged, header });
            });
          }
          if (sourceId !== undefined && sourceId !== header.id) continue;
          if (!(await matchesWorkspace(header.cwd, target))) { mismatch = true; continue; }
          // Do not resolve ambiguous IDs by filesystem enumeration order.
          matches.set(header.id, matches.has(header.id) ? null : { ...candidate, entry: statEntry, id: header.id });
        } catch (error) { if (!skippable(error)) throw error; }
      }
    }
  }

  try { await lstat(root); }
  catch (error) {
    if (error.code !== 'ENOENT') throw error;
    return { matches, mismatch, charge };
  }
  await scan(root, 0);
  return { matches, mismatch, charge };
}

function messageText(content) {
  if (typeof content === 'string') return content;
  return Array.isArray(content) ? content.filter((block) => block?.type === 'text' && typeof block.text === 'string')
    .map((block) => block.text).join(' ') : '';
}

// pi-acp joins the text blocks of a saved assistant message before replaying
// its tool calls. Keep the original, public text boundaries by tool call ID.
function collectReplayAnchors(content, anchors, order) {
  if (!Array.isArray(content)) return order;
  const parts = [];
  let length = 0;
  const calls = [];
  for (const block of content) {
    if (block?.type === 'text' && typeof block.text === 'string') {
      parts.push(block.text);
      length += Buffer.byteLength(block.text, 'utf8');
    } else if (block?.type === 'toolCall' && typeof block.id === 'string') {
      const args = block.arguments;
      const path = [args?.path, args?.file_path, args?.filePath].find((item) => typeof item === 'string' && item.trim());
      calls.push({ id: block.id, offset: length, order: ++order,
        path: /^(?:read|read_file|read_text_file)$/i.test(block.name ?? '') ? path : undefined });
    }
  }
  if (calls.length) {
    const text = parts.join('');
    for (const { id, ...anchor } of calls) anchors.set(id, anchors.has(id) ? null : { ...anchor, text });
  }
  return order;
}

async function readSession(candidate, target, charge, { withReplay = false, needBody = true } = {}) {
  if (!withReplay && !needBody) {
    await directory(candidate.folder.path, candidate.folder.entry);
    const statEntry = await lstat(candidate.path, { bigint: true });
    if (!regular(statEntry) || (candidate.entry && !sameFile(statEntry, candidate.entry)) ||
        pathKey(await realpath(candidate.path)) !== pathKey(candidate.path)) {
      throw fileError(`Unsafe or changed Pi session file: ${candidate.path}`);
    }
    const cached = getCachedMetadata(candidate.path, statEntry);
    if (cached && cached.bodyValidated) {
      if (statEntry.size > maxSessionBytes) throw fileError(`Pi session exceeds the ${maxSessionBytes}-byte limit: ${candidate.path}`);
      charge(Number(statEntry.size));
      if (!cached.bodyValid) throw fileError(cached.bodyError);
      if (candidate.id !== cached.header.id || !(await matchesWorkspace(cached.header.cwd, target))) {
        throw fileError(`Pi session ID or workspace changed: ${candidate.path}`);
      }
      return {
        header: cached.header,
        title: cached.title,
        updatedAt: cached.updatedAt,
        bodyLength: cached.bodyLength,
        bodyHash: cached.bodyHash,
        bodyStart: cached.bodyStart,
        bodyEnd: cached.bodyEnd,
      };
    }
  }
  return withSource(candidate, async (handle, entry) => {
    if (entry.size > maxSessionBytes) throw fileError(`Pi session exceeds the ${maxSessionBytes}-byte limit: ${candidate.path}`);
    const size = Number(entry.size);
    charge(size);
    // Read a bounded snapshot: an active Pi can append after this size was observed.
    const bytes = await readBytes(handle, size);
    if (bytes.length !== size) throw fileError(`Pi session shrank while being read: ${candidate.path}`);
    const { header, bodyStart } = parseHeader(bytes, candidate.path);
    const existing = getCachedMetadata(candidate.path, entry);
    const headerCharge = existing?.headerCharge ?? Math.min(size, Math.max(1024, bodyStart));
    if (candidate.id !== header.id || !(await matchesWorkspace(header.cwd, target))) {
      throw fileError(`Pi session ID or workspace changed: ${candidate.path}`);
    }
    let updatedAt = readTimestamp(header.timestamp);
    let name = '';
    let firstMessage = '';
    let end = bytes.length;
    const replayAnchors = withReplay ? new Map() : undefined;
    let order = 0;
    for (let start = bodyStart, line = 2; start < bytes.length; line++) {
      const newline = bytes.indexOf(10, start);
      const raw = bytes.subarray(start, newline < 0 ? bytes.length : newline);
      let record;
      const corrupt = () => {
        const error = fileError(`Invalid Pi session record at line ${line}: ${candidate.path}`);
        setCachedMetadata(candidate.path, entry, { headerCharge, header, bodyValidated: true, bodyValid: false, bodyError: error.message });
        return error;
      };
      try {
        const text = utf8.decode(raw);
        if (text.trim()) record = JSON.parse(text);
      } catch {
        // A final record without LF may be an in-progress append. Keep it if it parsed.
        if (newline >= 0) throw corrupt();
        end = start;
        break;
      }
      if (record !== undefined) {
        if (!record || typeof record.type !== 'string' || !record.type || record.type === 'session') throw corrupt();
        if (record.type === 'session_info') name = typeof record.name === 'string' ? record.name.trim() : '';
        if (replayAnchors && record.type === 'message' && record.message?.role === 'assistant') {
          order = collectReplayAnchors(record.message.content, replayAnchors, order);
        }
        if (!firstMessage && record.type === 'message' && record.message?.role === 'user') {
          firstMessage = messageText(record.message.content).trim();
        }
        const time = readTimestamp(record.timestamp);
        if (Number.isFinite(time) && (!Number.isFinite(updatedAt) || time > updatedAt)) updatedAt = time;
      }
      start = newline < 0 ? bytes.length : newline + 1;
    }
    const title = (name || firstMessage || 'Untitled Pi session').replace(/\s+/g, ' ').slice(0, 160);
    const updatedIso = new Date(Number.isFinite(updatedAt) ? updatedAt : Number(entry.mtimeMs)).toISOString();
    const body = bytes.subarray(bodyStart, end);
    // A copy may add a final LF to an otherwise unchanged transcript.
    const trimmed = body.at(-1) === 10 ? body.subarray(0, -1) : body;
    const bodyHash = hashBytes(trimmed);
    const bodyEnd = bodyStart + trimmed.length;
    setCachedMetadata(candidate.path, entry, {
      headerCharge,
      header,
      title,
      updatedAt: updatedIso,
      bodyValidated: true,
      bodyValid: true,
      bodyLength: trimmed.length,
      bodyHash,
      bodyStart,
      bodyEnd,
    });
    return {
      header,
      title,
      updatedAt: updatedIso,
      body,
      bodyLength: trimmed.length,
      bodyHash,
      bodyStart,
      bodyEnd,
      replayAnchors,
    };
  });
}

// Match the scope of Pi's session stats (all persisted entries, not just the
// current branch). Count ledger charges, never the receipt in tool details:
// the same child can appear in a launch, completion and subsequent wait.
function accumulateCosts(bytes, state = { main: 0, sub: 0, reported: false }) {
  let { main, sub, reported } = state;
  for (const line of utf8.decode(bytes).split('\n')) {
    if (!line.trim()) continue;
    const entry = JSON.parse(line);
    if (!entry || typeof entry.type !== 'string' || entry.type === 'session') return null;
    const message = entry.type === 'message' ? entry.message : null;
    let usage, owner;
    if (message?.role === 'assistant') {
      if (!message.usage) return null;
      usage = message.usage;
      owner = 'main';
    } else if (message?.role === 'toolResult') {
      usage = message.usage;
      if (typeof message.toolName === 'string' && /^subagent(?:_\w+)?$/.test(message.toolName)) owner = 'sub';
    } else if (entry.type === 'usage') {
      if (!entry.usage) return null;
      usage = entry.usage;
      if (entry.kind === 'subagent') owner = 'sub';
      if (entry.kind === 'cache_warm') owner = 'main';
    } else if (entry.type === 'compaction' || entry.type === 'branch_summary') {
      usage = entry.usage;
      if (entry.fromHook !== true) owner = 'main';
    }
    if (usage == null) continue;
    const cost = usage.cost?.total;
    if (!Number.isFinite(cost) || cost < 0 || (!owner && cost !== 0)) return null;
    if (!owner) continue;
    reported = true;
    if (owner === 'main') main += cost;
    else sub += cost;
  }
  if (!Number.isFinite(main + sub)) return null;
  return { main, sub, reported };
}

export function piSessionCostReader(cwd, id) {
  let target, candidate, tracker;
  return async () => {
    if (!validId(id)) return;
    target ??= await workspace(cwd);
    if (!candidate) {
      candidate = (await scanSessions(target, id)).matches.get(id);
      tracker = undefined;
    }
    if (!candidate) return;
    try {
      return await withSource(candidate, async (handle, entry) => {
        if (entry.size > maxSessionBytes) {
          tracker = undefined;
          return;
        }
        const size = Number(entry.size);
        const canIncremental = tracker && tracker.dev === entry.dev && tracker.ino === entry.ino &&
          tracker.birthtimeNs === entry.birthtimeNs && size >= tracker.size;
        if (canIncremental) {
          if (size === tracker.size) {
            if (tracker.mtimeNs === entry.mtimeNs) {
              return tracker.resultReported ? { main: tracker.resultMain, sub: tracker.resultSub, currency: 'USD' } : undefined;
            }
          } else {
            const verifyLen = Math.min(tracker.tail.length, tracker.offset);
            const verifyStart = tracker.offset - verifyLen;
            const deltaLength = size - verifyStart;
            const chunk = await readBytes(handle, deltaLength, verifyStart);
            if (chunk.length !== deltaLength) {
              tracker = undefined;
              return;
            }
            if (chunk.subarray(0, verifyLen).equals(tracker.tail)) {
              const delta = chunk.subarray(verifyLen);
              const next = accumulateCosts(delta, tracker);
              if (!next) {
                tracker = undefined;
                return;
              }
              const lastNewline = delta.lastIndexOf(10);
              const hasTrailing = lastNewline < delta.length - 1;
              const complete = hasTrailing
                ? (lastNewline >= 0 ? accumulateCosts(delta.subarray(0, lastNewline + 1), tracker) : tracker)
                : next;
              if (!complete) {
                tracker = undefined;
                return;
              }
              const nextOffset = lastNewline < 0 ? tracker.offset : tracker.offset + lastNewline + 1;
              const nextTailEnd = verifyLen + (nextOffset - tracker.offset);
              const nextTail = nextTailEnd === verifyLen
                ? tracker.tail
                : Buffer.from(chunk.subarray(Math.max(0, nextTailEnd - 64), nextTailEnd));
              tracker = {
                main: complete.main,
                sub: complete.sub,
                reported: complete.reported,
                resultMain: next.main,
                resultSub: next.sub,
                resultReported: next.reported,
                dev: entry.dev,
                ino: entry.ino,
                birthtimeNs: entry.birthtimeNs,
                mtimeNs: entry.mtimeNs,
                size,
                offset: nextOffset,
                tail: nextTail,
              };
              return next.reported ? { main: next.main, sub: next.sub, currency: 'USD' } : undefined;
            }
          }
        }
        tracker = undefined;
        const bytes = await readBytes(handle, size);
        if (bytes.length !== size) return;
        const { header, bodyStart } = parseHeader(bytes, candidate.path);
        if (header.id !== id || !(await matchesWorkspace(header.cwd, target))) return;
        const body = bytes.subarray(bodyStart);
        const totals = accumulateCosts(body);
        if (!totals) return;
        const lastNewline = body.lastIndexOf(10);
        const hasTrailing = lastNewline < body.length - 1;
        const complete = hasTrailing
          ? (lastNewline >= 0 ? accumulateCosts(body.subarray(0, lastNewline + 1)) : { main: 0, sub: 0, reported: false })
          : totals;
        if (!complete) return;
        const nextOffset = lastNewline < 0 ? bodyStart : bodyStart + lastNewline + 1;
        tracker = {
          main: complete.main,
          sub: complete.sub,
          reported: complete.reported,
          resultMain: totals.main,
          resultSub: totals.sub,
          resultReported: totals.reported,
          dev: entry.dev,
          ino: entry.ino,
          birthtimeNs: entry.birthtimeNs,
          mtimeNs: entry.mtimeNs,
          size,
          offset: nextOffset,
          tail: Buffer.from(bytes.subarray(Math.max(0, nextOffset - 64), nextOffset)),
        };
        return totals.reported ? { main: totals.main, sub: totals.sub, currency: 'USD' } : undefined;
      });
    } catch (error) {
      tracker = undefined;
      if (!skippable(error) && !(error instanceof SyntaxError || error instanceof TypeError)) throw error;
      if (skippable(error)) candidate = undefined;
    }
  };
}

async function discardFile(folder, path, created) {
  if (!created) return;
  try {
    await directory(folder.path, folder.entry);
    const current = await lstat(path, { bigint: true });
    if (!current.isFile() || !sameFile(current, created)) throw new Error(`Refusing to discard a replaced Pi fork: ${path}`);
    await unlink(path);
  } catch (error) { if (error.code !== 'ENOENT') throw error; }
}

async function writePrivateFile(folder, path, parts) {
  await directory(folder.path, folder.entry);
  if (!windows) {
    const handle = await open(path, 'wx', 0o600);
    let created;
    try {
      try {
        created = await handle.stat({ bigint: true });
        await directory(folder.path, folder.entry);
        for (const part of parts) await handle.writeFile(part);
      } finally {
        await handle.close();
      }
    } catch (error) {
      await discardFile(folder, path, created);
      throw error;
    }
    return created;
  }
  // Windows ignores POSIX modes. Create with a private DACL (not inherited) as the broker does.
  const script = `
$ErrorActionPreference = 'Stop'
try {
  $acl = [System.Security.AccessControl.FileSecurity]::new()
  $acl.SetAccessRuleProtection($true, $false)
  $sid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
  $acl.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new($sid, 'FullControl', 'Allow'))
  $file = [System.IO.FileStream]::new($env:CHAT_BRIDGE_PI_FORK_FILE, 'CreateNew', 'FullControl', 'None', 4096, 'None', $acl)
  try {
    [Console]::OpenStandardInput().CopyTo($file)
    $file.Dispose()
  } catch {
    $file.Dispose()
    [System.IO.File]::Delete($env:CHAT_BRIDGE_PI_FORK_FILE)
    throw
  }
} catch {
  $reason = $_.Exception.GetBaseException()
  [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
  [Console]::Error.WriteLine($reason.GetType().Name + ': ' + ($reason.Message -replace '[\\r\\n]+', ' '))
  exit 1
}
`;
  const child = promisify(execFile)(join(process.env.SystemRoot ?? 'C:\\Windows', 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe'),
    ['-NoProfile', '-NonInteractive', '-EncodedCommand', Buffer.from(script, 'utf16le').toString('base64')], {
      // Windows PowerShell 5.1's FileStream otherwise rejects deep paths, even when Node can open them.
      windowsHide: true, env: { ...process.env, CHAT_BRIDGE_PI_FORK_FILE: toNamespacedPath(path) },
    });
  const [exited, written] = await Promise.allSettled([child, pipeline(Readable.from(parts), child.child.stdin)]);
  if (exited.status === 'rejected') {
    const reason = typeof exited.reason.stderr === 'string' ? exited.reason.stderr.trim().slice(0, 512) : '';
    throw new Error(`Could not create private Pi session copy: ${reason || exited.reason.code || 'PowerShell failed'}`);
  }
  const created = await lstat(path, { bigint: true });
  if (written.status === 'rejected') {
    await discardFile(folder, path, created);
    throw written.reason;
  }
  return created;
}

export function isSubagentSessionTitle(title) {
  // pi-subagents names its run transcripts subagent-<agent>-<run UUID>,
  // sometimes with a suffix after the UUID.
  return typeof title === 'string' && /^subagent-[\w.-]+-[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}/i.test(title);
}

function isStrictTranscriptPrefix(prefix, transcript) {
  const length = prefix.length;
  return length < transcript.length && (length === 0 || transcript[length] === 10) &&
    prefix.equals(transcript.subarray(0, length));
}

async function hasStrictTranscriptPrefix(smaller, larger) {
  const length = smaller.bodyLength;
  if (length >= larger.bodyLength) return false;
  if (length === 0) return true;
  if (smaller.bytes && larger.bytes) return isStrictTranscriptPrefix(smaller.bytes, larger.bytes);
  try {
    const largerPrefix = await withSource(larger.candidate, async (handle, entry) => {
      if (!sameFile(entry, larger.candidate.entry) || entry.mtimeNs !== larger.candidate.entry.mtimeNs ||
          entry.size !== larger.candidate.entry.size) {
        return null;
      }
      const bytes = await readBytes(handle, length + 1, larger.bodyStart);
      return bytes.length === length + 1 ? bytes : null;
    });
    if (!largerPrefix || largerPrefix[length] !== 10) return false;
    return hashBytes(largerPrefix.subarray(0, length)) === smaller.bodyHash;
  } catch (error) {
    if (!skippable(error)) throw error;
    return false;
  }
}

export async function listPiSessions(cwd, openIds) {
  const target = await workspace(cwd);
  const { matches, charge } = await scanSessions(target);
  const sessions = [];
  const byPath = new Map();
  // Prioritize recently modified transcripts before spending the body budget.
  // The final display order still uses timestamps recorded in the sessions.
  const candidates = [...matches.values()].filter(Boolean)
    .sort((a, b) => Number(b.entry.mtimeNs - a.entry.mtimeNs) || a.id.localeCompare(b.id));
  for (const candidate of candidates) {
    try {
      const { title, updatedAt, header, body, bodyLength, bodyHash, bodyStart } =
        await readSession(candidate, target, charge, { needBody: false });
      if (openIds && isSubagentSessionTitle(title)) continue;
      const item = { sessionId: candidate.id, title, updatedAt };
      sessions.push(item);
      if (openIds) {
        const bytes = body ? (body.at(-1) === 10 ? body.subarray(0, -1) : body) : undefined;
        byPath.set(pathKey(candidate.path), {
          item,
          candidate,
          parent: absoluteWorkspace(header.parentSession),
          bodyLength,
          bodyHash,
          bodyStart,
          bytes,
        });
      }
    } catch (error) {
      // The header scan must finish to detect ambiguous IDs; the body scan
      // can safely return the validated subset when the budget runs out.
      if (error.code === 'PI_SESSION_SCAN_BUDGET') break;
      if (!skippable(error)) throw error;
    }
  }
  if (openIds) {
    // Compare lineage in the already-scanned workspace only. Never open a path
    // named in a header, and never merge independent chats based on their title.
    const nodes = [...byPath.values()];
    for (const node of nodes) node.root = node;
    function root(node) {
      while (node.root !== node) {
        node.root = node.root.root;
        node = node.root;
      }
      return node;
    }
    // Hide a shorter transcript only when the related transcript contains every record.
    const shorter = [];
    for (const node of nodes) {
      const parent = node.parent && byPath.get(pathKey(node.parent));
      if (!parent || parent === node) continue;
      if (parent.bodyLength === node.bodyLength) {
        if (parent.bodyHash === node.bodyHash) root(node).root = root(parent);
      } else {
        const [smaller, larger] = parent.bodyLength < node.bodyLength ? [parent, node] : [node, parent];
        if (await hasStrictTranscriptPrefix(smaller, larger)) shorter.push(smaller);
      }
    }
    const hidden = new Set(shorter.map(root));
    for (const node of nodes) if (openIds.has(node.item.sessionId)) hidden.add(root(node));
    sessions.length = 0;
    for (const node of nodes) {
      if (node.root === node && !hidden.has(node)) sessions.push(node.item);
    }
  }
  return sessions.sort((a, b) => b.updatedAt.localeCompare(a.updatedAt) || a.sessionId.localeCompare(b.sessionId)).slice(0, maxResults);
}

export async function forkPiSession(cwd, sourceId) {
  if (!validId(sourceId)) throw new Error('Invalid Pi source session ID');
  const target = await workspace(cwd);
  const { matches, mismatch, charge } = await scanSessions(target, sourceId);
  const source = matches.get(sourceId);
  if (source === null) throw new Error(`Ambiguous Pi source session ID: ${sourceId}`);
  if (!source) throw new Error(`Pi source session ${mismatch ? 'belongs to a different workspace' : 'not found'}: ${sourceId}`);
  const { header, title, body, replayAnchors } = await readSession(source, target, charge, { withReplay: true });
  const sessionId = randomUUID();
  const timestamp = new Date().toISOString();
  const path = join(source.folder.path, `${timestamp.replace(/[:.]/g, '-')}_${sessionId}.jsonl`);
  const forkHeader = { ...header, id: sessionId, timestamp, cwd: target.path, parentSession: source.path };

  // Publish only after the private file is complete; link fails if the final name exists.
  const temporary = `${path}.tmp`;
  const encodedHeader = Buffer.from(`${JSON.stringify(forkHeader)}\n`);
  if (encodedHeader.length > maxHeaderBytes) throw new Error('Pi fork header exceeds the size limit');
  const parts = [encodedHeader, body];
  if (body.length && body[body.length - 1] !== 10) parts.push(Buffer.from('\n'));
  if (parts.reduce((total, part) => total + part.length, 0) > maxSessionBytes) {
    throw new Error(`Pi fork exceeds the ${maxSessionBytes}-byte limit`);
  }
  const created = await writePrivateFile(source.folder, temporary, parts);
  let published = false;
  try {
    await directory(source.folder.path, source.folder.entry);
    const current = await lstat(temporary, { bigint: true });
    if (!regular(current) || !sameFile(created, current)) throw new Error(`Pi fork staging file was replaced: ${temporary}`);
    await link(temporary, path);
    published = true;
    await discardFile(source.folder, temporary, created);
  } catch (error) {
    try {
      if (published) await discardFile(source.folder, path, created);
      await discardFile(source.folder, temporary, created);
    } catch (cleanup) {
      throw new AggregateError([error, cleanup], `Could not publish or discard Pi fork: ${path}`);
    }
    throw error;
  }
  let discardPromise;
  const discard = () => discardPromise ??= discardFile(source.folder, path, created);
  return { sessionId, sourceId, sourcePath: source.path, title, path, replayAnchors, discard };
}
