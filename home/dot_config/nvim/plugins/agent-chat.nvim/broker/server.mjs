import { execFile, spawn } from 'node:child_process';
import { randomBytes, randomUUID, timingSafeEqual } from 'node:crypto';
import { once } from 'node:events';
import { link, open, realpath, rm, stat } from 'node:fs/promises';
import { createServer } from 'node:net';
import { isAbsolute, join, relative, resolve, sep, toNamespacedPath } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { promisify } from 'node:util';
import { createExecutableResolver, isBackend } from './backend_commands.mjs';
import { forkPiSession, isSubagentSessionTitle, listPiSessions, piSessionCostReader, sessionsRoot } from './pi_history.mjs';
import { readSubagentCompletion } from './pi_subagent_results.mjs';

const windows = process.platform === 'win32';
const system32 = windows && join(process.env.SystemRoot ?? 'C:\\Windows', 'System32');
const maxLine = 4 * 1024 * 1024;
const maxQueuedPrompts = 16;
const maxQueuedPromptBytes = 256 * 1024;
const maxAttachmentLabels = 64;
const maxAttachmentLabelCodePoints = 256;
const snapshotIntervalMs = 32;
const piContextMarker = 'AgentChat Pi context v1 ';
const piPlanMarker = 'AgentChat Pi plan v1 ';
const text = (value) => typeof value === 'string';
const object = (value) => value !== null && typeof value === 'object' && !Array.isArray(value);
const rpcId = (value) => text(value) || Number.isSafeInteger(value);
const message = (error) => error instanceof Error ? error.message : String(error);
const encode = (value) => JSON.stringify(value) + '\n';
const time = () => new Date().toTimeString().slice(0, 5);
const array = (value) => Array.isArray(value) ? value : [];
const nonempty = (value) => text(value) && value.trim() !== '';
const nonnegative = (value) => Number.isFinite(value) && value >= 0;
const nonnegativeInteger = (value) => Number.isSafeInteger(value) && value >= 0;
const promptHeading = (value) => value.split(/\r?\n/).find(nonempty)?.trim().slice(0, 256);

function sanitizeAttachmentLabels(value) {
  const labels = [];
  for (const label of array(value).slice(0, maxAttachmentLabels)) {
    if (!text(label)) continue;
    // Bound the scan before removing controls, and keep surrogate pairs intact.
    let prefix = '';
    let codePoints = 0;
    for (const point of label) {
      prefix += point;
      if (++codePoints === maxAttachmentLabelCodePoints) break;
    }
    const clean = prefix.replace(/[\p{Cc}\p{Cs}\p{Zl}\p{Zp}\p{Bidi_Control}]/gu, '');
    if (nonempty(clean)) labels.push(clean);
  }
  return labels.length ? labels : undefined;
}

function piContextPaths(report) {
  if (report.length > 64 * 1024) return;
  let paths;
  try { paths = JSON.parse(report); } catch { return; }
  if (!Array.isArray(paths) || paths.length > 128 || paths.some((path) =>
    !text(path) || path.length > 4096 || !isAbsolute(path) || /[\p{Cc}\p{Cs}\p{Zl}\p{Zp}\p{Bidi_Control}]/u.test(path))) return;
  return [...new Set(paths)];
}

// Byte offsets point to the separators in the exact text sent to ACP. Keep
// the wire prompt intact and avoid duplicating attachment bodies in snapshots.
function sanitizeAttachmentOffsets(prompt, offsets) {
  if (!Array.isArray(offsets) || !offsets.length) return;
  const bytes = Buffer.from(prompt);
  let labelEnd = -1;
  for (const offset of offsets) {
    if (!nonnegativeInteger(offset) || offset <= labelEnd || bytes[offset] !== 10 || bytes[offset + 1] !== 10) return;
    labelEnd = bytes.indexOf(10, offset + 2);
    if (labelEnd < 0) return;
  }
  return offsets;
}

function readLines(stream, onLine, onOverflow) {
  let partial = '';
  stream.setEncoding('utf8');
  stream.on('data', (chunk) => {
    const lines = chunk.split('\n');
    lines[0] = partial + lines[0];
    partial = lines.pop();
    for (const line of lines) {
      if (line.length > maxLine) return onOverflow();
      if (line.trim()) onLine(line);
    }
    if (partial.length > maxLine) onOverflow();
  });
}

class Acp {
  nextId = 0;
  pending = new Map();
  failure = undefined;

  constructor(child, onMessage, onFailure) {
    this.child = child;
    this.onFailure = onFailure;
    child.on('error', (error) => this.fail(error));
    child.on('exit', (code, signal) => this.fail(new Error(`ACP backend exited (${signal ?? code})`)));
    child.stdin.on('error', (error) => this.fail(error));
    child.stdout.on('error', (error) => this.fail(error));
    readLines(child.stdout, (line) => {
      if (this.failure) return;
      let packet;
      try { packet = JSON.parse(line); } catch { this.fail(new Error('Invalid ACP JSON')); return; }
      if (packet?.jsonrpc !== '2.0') { this.fail(new Error('Invalid ACP message')); return; }
      if (text(packet.method)) {
        onMessage(packet);
      } else if (this.pending.has(packet.id)) {
        const { succeed, reject, timer } = this.pending.get(packet.id);
        this.pending.delete(packet.id);
        clearTimeout(timer);
        if (packet.error) reject(new Error(text(packet.error.message) ? packet.error.message : 'ACP request failed'));
        else succeed(packet.result);
      }
    }, () => this.fail(new Error('ACP message exceeded the line limit')));
  }

  write(packet) {
    if (!this.failure) this.child.stdin.write(encode({ jsonrpc: '2.0', ...packet }));
  }

  request(method, params, timeout) {
    if (this.failure) return Promise.reject(this.failure);
    const id = ++this.nextId;
    return new Promise((succeed, reject) => {
      const timer = timeout && setTimeout(() => this.fail(new Error(`ACP ${method} timed out`)), timeout);
      this.pending.set(id, { succeed, reject, timer });
      this.write({ id, method, params });
    });
  }

  fail(error) {
    if (this.failure) return;
    this.failure = error;
    for (const { reject, timer } of this.pending.values()) {
      clearTimeout(timer);
      reject(error);
    }
    this.pending.clear();
    this.onFailure(error);
    this.child.stdin.end();
    const { child } = this;
    const timer = setTimeout(() => {
      if (!child.pid || child.exitCode !== null || child.signalCode !== null) return;
      if (windows) {
        execFile(join(system32, 'taskkill.exe'), ['/pid', String(child.pid), '/t', '/f'], { windowsHide: true }, (err) => {
          if (err) child.kill('SIGKILL');
        });
      } else child.kill('SIGKILL');
    }, 1000).unref();
    child.once('close', () => clearTimeout(timer));
  }
}

function permissionDiffs(toolCall) {
  const diffs = [];
  let size = 0;
  for (const item of Array.isArray(toolCall.content) ? toolCall.content : []) {
    if (item?.type !== 'diff' || !text(item.path) || !text(item.newText) ||
        (item.oldText != null && !text(item.oldText))) continue;
    const oldText = item.oldText ?? '';
    size += Buffer.byteLength(oldText) + Buffer.byteLength(item.newText);
    if (size > 200_000 || diffs.length >= 10) break;
    diffs.push({ path: item.path, oldText, newText: item.newText });
  }
  return diffs;
}

function toolDetails(update) {
  const details = [];
  for (const location of Array.isArray(update.locations) ? update.locations : []) {
    if (text(location?.path)) details.push(`${location.path}${Number.isInteger(location.line) ? `:${location.line}` : ''}`);
  }
  for (const item of Array.isArray(update.content) ? update.content : []) {
    if (item?.type === 'content' && item.content?.type === 'text' && text(item.content.text)) details.push(item.content.text);
    if (item?.type === 'diff' && text(item.path)) details.push(item.path);
  }
  return [...new Set(details)];
}

function isRead(tool) {
  return tool.kind === 'read' || /^(?:read|read_file|read_text_file)$/i.test(tool.title ?? '');
}

function isEdit(tool) {
  return tool.kind === 'edit' || /^(?:edit|edit_file|write|write_file|write_text_file|apply_patch|str_replace)$/i.test(tool.title ?? '');
}

function fileTarget(cwd, path) {
  const localPath = isAbsolute(path) ? relative(cwd, path) : '';
  return (localPath && localPath !== '..' && !localPath.startsWith(`..${sep}`) && !isAbsolute(localPath)
    ? localPath : path).split(sep).join('/');
}

function replayPosition(owner, peers, anchor) {
  if (!anchor?.text) return undefined;
  if (owner.text === anchor.text) return { owner, offset: anchor.offset };
  let result;
  for (const nearby of peers) {
    const start = nearby.text.indexOf(anchor.text);
    if (start < 0) continue;
    if (result || nearby.text.indexOf(anchor.text, start + 1) >= 0) return undefined;
    result = { owner: nearby, offset: Buffer.byteLength(nearby.text.slice(0, start), 'utf8') + anchor.offset };
  }
  return result;
}

function updateConfigOptions(view, options) {
  if (!Array.isArray(options)) return false;
  view.configOptions = options.filter((option) => option?.type === 'select' && nonempty(option.id) && nonempty(option.name));
  const model = view.configOptions.find((option) =>
    (option.category === 'model' || option.id === 'model') && nonempty(option.currentValue));
  if (model) view.usage = { ...view.usage, model: model.currentValue };
  return true;
}

function updateSessionView(view, update) {
  if (update.sessionUpdate === 'available_commands_update' && Array.isArray(update.availableCommands)) {
    view.commands = update.availableCommands
      .filter((command) => text(command?.name) && text(command.description))
      .map(({ name, description }) => ({ name, description }));
    return true;
  }
  if (update.sessionUpdate === 'session_info_update' && nonempty(update.title)) {
    view.title = update.title.trim().slice(0, 256);
    return true;
  }
  if (update.sessionUpdate === 'config_option_update') return updateConfigOptions(view, update.configOptions);
  if (update.sessionUpdate !== 'usage_update') return false;
  const usage = {};
  if (nonnegativeInteger(update.used)) usage.used = update.used;
  if (nonnegativeInteger(update.size) && update.size > 0) usage.size = update.size;
  if (nonnegative(update.cost?.amount) && nonempty(update.cost.currency)) {
    usage.cost = { amount: update.cost.amount, currency: update.cost.currency };
  }
  if (nonempty(update.model)) usage.model = update.model;
  if (!Object.keys(usage).length) return false;
  // ACP sends current context occupancy and cumulative session cost, not increments.
  view.usage = { ...view.usage, ...usage };
  return true;
}

function subagentRequests(input) {
  if (!object(input)) return [];
  // Built-in pi-subagents workflows publish these keys instead of the launch indices.
  const tasks = input.tasks ?? (input.name === 'parallel' ? input.args?.tasks : undefined);
  if (Array.isArray(tasks)) return tasks.map((task, i) => [task, `task-${i + 1}`]);
  const chain = input.chain ?? input.options?.chain;
  if (Array.isArray(chain)) return chain.flatMap((step, i) => Array.isArray(step?.parallel)
    ? step.parallel.map((task, j) => [task, `step-${i + 1}-${j + 1}`])
    : [[step, `step-${i + 1}`]]);
  return [[input]];
}

function subagentResultStatus(result, toolStatus) {
  if (result.detached === true) return 'detached';
  if (result.stopped === true) return 'stopped';
  if (result.interrupted === true) return 'paused';
  if (nonempty(result.status)) return result.status;
  // Streaming SingleResult snapshots start with exitCode 0, even before the child exits.
  if (['completed', 'failed'].includes(toolStatus) && Number.isSafeInteger(result.exitCode)) {
    return result.exitCode === 0 ? 'completed' : 'failed';
  }
  return result.progress?.status;
}

function recordChildActivity(child, entry, status) {
  if (nonempty(status) && status !== child.status) {
    (child.activity ??= []).push({ kind: 'status', text: status });
  }
  const active = nonempty(entry.currentTool) ? `${entry.currentTool}${nonempty(entry.currentPath) ? ` · ${entry.currentPath}` : ''}` : undefined;
  if (active && (entry.currentTool !== child.lastTool || (nonempty(entry.currentPath) && entry.currentPath !== child.lastPath))) {
    (child.activity ??= []).push({ kind: 'activeTool', text: active.slice(0, 512) });
  }
  for (const recent of array(entry.recentTools)) {
    if (!nonempty(recent?.tool) || !nonnegative(recent.endMs)) continue;
    const name = recent.tool.slice(0, 120);
    if (child.activity?.some((step) => step.kind === 'tool' && step.endMs === recent.endMs && step.text === name)) continue;
    (child.activity ??= []).push({ kind: 'tool', text: name, endMs: recent.endMs });
  }
  if (child.activity?.length > 40) child.activity.splice(0, child.activity.length - 40);
}

function updateSubagents(tool, source, update) {
  const children = source.subagents ??= new Map();
  const workflowIndices = new Map();
  for (const [i, [request, workflowKey]] of subagentRequests(source.rawInput).entries()) {
    const id = String(i);
    if (workflowKey) workflowIndices.set(workflowKey, id);
    const child = children.get(id) ?? { id };
    if (nonempty(request?.agent)) child.agent ??= request.agent;
    if (nonempty(request?.task)) child.task ??= request.task;
    const model = request?.model ?? source.rawInput.model;
    if (nonempty(model)) child.requestedModel ??= model;
    if (child.agent || child.task) children.set(child.id, child);
  }

  const details = update.rawOutput?.details;
  function merge(entry, status, output, progress) {
    const workflowKey = entry.workflowKey ?? entry.childId;
    const id = nonempty(workflowKey) ? workflowIndices.get(workflowKey) ?? workflowKey
      : nonnegativeInteger(entry.index) ? String(entry.index) : entry.resultKey;
    if (id === undefined) return;
    const child = children.get(id) ?? { id };
    for (const key of ['agent', 'model', 'task']) {
      // pi-subagents deliberately redacts the result prompt; keep the ACP request if known.
      if (nonempty(entry[key]) && (key !== 'task' || entry.task !== '[prompt redacted]')) child[key] = entry[key];
    }
    recordChildActivity(child, entry, status);
    if (nonempty(status)) child.status = status;
    if (nonempty(entry.thinking)) child.effort = entry.thinking;
    if (nonempty(output)) child.output = output;
    if (nonempty(progress)) child.progress = progress;
    // Per-child usage is USD; keep run-wide totals separate.
    const amount = entry.usage?.cost;
    if (nonnegative(amount)) child.cost = { amount, currency: 'USD' };
    for (const key of ['input', 'output', 'cacheRead', 'cacheWrite', 'turns']) {
      if (nonnegativeInteger(entry.usage?.[key])) (child.usage ??= {})[key] = entry.usage[key];
    }
    if (nonempty(entry.currentTool)) child.lastTool = entry.currentTool;
    if (nonempty(entry.currentPath)) child.lastPath = entry.currentPath;
    children.set(id, child);
  }
  for (const entry of array(details?.workflowChildren?.children).filter(object)) {
    if (nonempty(entry.runId) && nonempty(entry.childId)) (source.workflowKeys ??= new Map()).set(entry.runId, entry.childId);
    merge(entry, entry.state);
  }
  for (const entry of array(details?.progress).filter(object)) {
    merge(entry, entry.status, undefined,
      entry.progressText || array(entry.recentOutput).filter(text).join('\n') || entry.currentTool);
  }
  for (const entry of array(details?.results).filter(object)) {
    merge(entry, subagentResultStatus(entry, tool.status), entry.finalOutput ?? entry.output);
  }
  if (nonempty(details?.runId)) tool.runId = details.runId;
  if (tool.runId && (details?.asyncId === tool.runId ||
      array(details?.mission?.runs).some((run) => run?.runId === tool.runId && run?.status === 'active'))) {
    source.backgroundMode = details.mode;
    if (children.size === 0 && details.mode === 'single') children.set('0', { id: '0' });
    for (const child of children.values()) {
      if (!child.status) {
        recordChildActivity(child, {}, 'running');
        child.status = 'running';
      }
    }
  }
  const total = details?.totalCost?.costUsd ?? details?.totalChildUsage?.cost;
  if (nonnegative(total)) tool.cost = { amount: total, currency: 'USD' };
  if (children.size) tool.subagents = [...children.values()];
}

function completeSubagents(run, completion) {
  const { tool, source } = run;
  const workflow = completion.workflowChildren;
  const keys = new Map(source.workflowKeys);
  for (const child of array(workflow?.children)) {
    if (nonempty(child?.runId) && nonempty(child.childId)) keys.set(child.runId, child.childId);
  }
  const results = array(completion.results).flatMap((entry, index) => {
    if (!object(entry)) return [];
    const workflowKey = entry.workflowKey ?? keys.get(entry.runId);
    const state = entry.success === true ? 'completed' : entry.success === false ? 'failed' : undefined;
    return [{ ...entry, workflowKey, status: entry.status ?? state,
      ...((source.backgroundMode ?? completion.mode) === 'single' && completion.results.length === 1 ? { index: 0 } : {}),
      // A completion can omit child IDs. Keep accounting rows separate rather
      // than guessing which parallel launch request they came from.
      resultKey: nonempty(entry.runId) && entry.runId !== completion.runId ? `run:${entry.runId}` : `result-${index}` }];
  });
  if (!results.length) return false;
  updateSubagents(tool, source, { rawOutput: { details: { workflowChildren: workflow, results } } });
  run.completed = true;
  return true;
}

class Session {
  snapshot;
  clients = new Set();
  pendingPermissions = new Map();
  earlySessionViews = new Map();
  toolUpdates = new Map();
  subagentRuns = new Map();
  assistant = undefined;
  cancelRequested = false;
  promptQueue = [];
  queuePaused = false;
  lastTurnAllowsQueue = true;

  constructor(backend, cwd, { command, args, options }) {
    this.snapshot = { id: randomUUID(), backend, cwd, messages: [], busy: false, commands: [], permissions: [] };
    if (backend === 'pi') {
      const token = randomUUID();
      this.piContextPrefix = piContextMarker + token + ' ';
      this.piPlanPrefix = piPlanMarker + token + ' ';
      options = { ...options, env: { ...(options?.env ?? process.env), AGENT_CHAT_PI_CONTEXT_TOKEN: token } };
    }
    const child = spawn(command, args, { ...options, cwd, windowsHide: true, stdio: ['pipe', 'pipe', 'ignore'] });
    this.acp = new Acp(child, (packet) => this.receive(packet), (error) => {
      if (!this.snapshot.closed) this.finish(message(error));
    });
  }

  close() {
    this.snapshot.closed = true;
    this.snapshot.busy = false;
    this.snapshot.error = 'Session closed';
    this.promptQueue.length = 0;
    this.updateQueueView();
    this.pendingPermissions.clear();
    this.snapshot.permissions = [];
    clearTimeout(this.subagentTimer);
    this.acp.fail(new Error('Session closed'));
    this.publish();
    this.clients.clear();
  }

  async initialize(copy) {
    const initialized = await this.acp.request('initialize', { protocolVersion: 1, clientCapabilities: {} }, 30_000);
    if (initialized?.protocolVersion !== 1) throw new Error('Unsupported ACP protocol version');
    const params = { cwd: this.snapshot.cwd, mcpServers: [] };
    if (copy) {
      this.sessionId = copy.sessionId;
      this.replaying = true;
      try {
        const loaded = await this.acp.request('session/load', { ...params, sessionId: this.sessionId }, 30_000);
        this.restoreReplayPositions(copy.replayAnchors);
        this.piSessionFiles = [copy.path, copy.sourcePath];
        this.snapshot.piSessionId = this.sessionId;
        this.snapshot.importedFrom = copy.sourceId;
        if (!this.snapshot.title && nonempty(copy.title)) this.snapshot.title = copy.title;
        updateConfigOptions(this.snapshot, loaded?.configOptions);
        await this.refreshSubagentCompletions().catch(() => {}); // Optional local telemetry.
        this.refreshPiCosts();
      } finally {
        this.replaying = false;
      }
      return;
    }
    const session = await this.acp.request('session/new', params, 30_000);
    if (!session?.sessionId || !text(session.sessionId)) throw new Error('ACP backend returned no session ID');
    this.sessionId = session.sessionId;
    if (this.snapshot.backend === 'pi') this.snapshot.piSessionId = this.sessionId;
    updateConfigOptions(this.snapshot, session.configOptions);
    const early = this.earlySessionViews.get(this.sessionId);
    if (early) {
      if (early.commands) this.snapshot.commands = early.commands;
      if (early.title) this.snapshot.title = early.title;
      if (early.configOptions) this.snapshot.configOptions = early.configOptions;
      if (early.usage) this.snapshot.usage = { ...this.snapshot.usage, ...early.usage };
    }
    this.earlySessionViews.clear();
  }

  async refreshPiCosts() {
    if (this.snapshot.backend !== 'pi' || !this.sessionId) return;
    this.piCostsPending = true;
    if (this.refreshingPiCosts) return;
    this.refreshingPiCosts = true;
    this.readPiCosts ??= piSessionCostReader(this.snapshot.cwd, this.sessionId);
    try {
      while (this.piCostsPending) {
        this.piCostsPending = false;
        const latest = await this.readPiCosts().catch(() => undefined);
        if (this.piCostsPending) continue;
        const old = this.snapshot.costBreakdown;
        if (old?.main === latest?.main && old?.sub === latest?.sub) continue;
        if (latest) this.snapshot.costBreakdown = latest;
        else delete this.snapshot.costBreakdown;
        this.publish();
      }
    } finally {
      this.refreshingPiCosts = false;
    }
  }

  pendingSubagentCompletions() {
    const now = Date.now();
    return [...this.subagentRuns.entries()].filter(([id, run]) => run.source.backgroundMode && !run.completed &&
      now < run.refreshUntil && /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(id)).slice(-128);
  }

  async refreshSubagentCompletions() {
    if (this.refreshingSubagents || this.acp.failure) return;
    const pending = this.pendingSubagentCompletions();
    if (!pending.length) return;
    this.refreshingSubagents = true;
    const owners = { sessionIds: [this.sessionId, this.snapshot.importedFrom].filter(Boolean),
      sessionFiles: this.piSessionFiles ?? [], sessionsRoot: sessionsRoot() };
    let changed = false;
    try {
      for (let i = 0; i < pending.length; i += 8) {
        await Promise.all(pending.slice(i, i + 8).map(async ([id, run]) => {
          const completion = await readSubagentCompletion(id, owners);
          if (completion && !run.completed && completeSubagents(run, completion)) changed = true;
        }));
      }
    } finally {
      this.refreshingSubagents = false;
    }
    if (changed) this.publish();
  }

  scheduleSubagentRefresh() {
    if (this.subagentTimer || !this.clients.size || this.acp.failure || !this.pendingSubagentCompletions().length) return;
    this.subagentTimer = setTimeout(async () => {
      this.subagentTimer = undefined;
      if (!this.clients.size) return;
      await this.refreshSubagentCompletions().catch(() => {});
      this.scheduleSubagentRefresh();
    }, 3_000).unref();
  }

  recordTurnCost() {
    if (!this.assistant || !this.turnCostBaseline) return;
    const cost = this.snapshot.usage?.cost;
    if (!cost || cost.currency !== this.turnCostBaseline.currency) return;
    const delta = cost.amount - this.turnCostBaseline.amount;
    if (nonnegative(delta)) {
      this.assistant.turnCost = { amount: delta, currency: cost.currency };
    }
  }

  publish({ streaming = false } = {}) {
    for (const client of this.clients) client.publishSnapshot(this.snapshot, streaming);
  }

  receive({ id, method, params }) {
    if (rpcId(id)) {
      if (method === 'session/request_permission') this.requestPermission(id, params);
      else this.acp.write({ id, error: { code: -32601, message: 'Method not supported' } });
      return;
    }
    if (method !== 'session/update' || !text(params?.sessionId) || !object(params.update)) return;
    const { sessionId, update } = params;
    if (this.sessionId !== undefined && sessionId !== this.sessionId) return;
    if (this.sessionId === undefined) {
      const early = this.earlySessionViews.get(sessionId) ?? {};
      if (updateSessionView(early, update)) this.earlySessionViews.set(sessionId, early);
      return;
    }
    const notification = update._meta?.piAcp?.notify;
    const report = update.sessionUpdate === 'agent_message_chunk' && notification?.level === 'info'
      && update.content?.type === 'text' && text(update.content.text) ? update.content.text : undefined;
    if (this.piPlanPrefix && report?.startsWith(this.piPlanPrefix)) {
      const value = report.slice(this.piPlanPrefix.length);
      if (this.assistant && !this.replaying && (value === 'on' || value === 'off')) {
        this.snapshot.planMode = value === 'on';
        this.assistant.text += this.snapshot.planMode ? 'Plan mode: ON (読み取りのみ)' : 'Plan mode: OFF';
        this.publish();
      }
      return;
    }
    if (this.piContextPrefix && report?.startsWith(this.piContextPrefix)) {
      // Only accept our own Pi extension's UI packet in an active turn, never
      // guessed paths from assistant replies, tool events, or replayed history.
      const paths = piContextPaths(report.slice(this.piContextPrefix.length));
      if (this.assistant && !this.replaying && paths) {
        this.snapshot.piContextPaths = paths;
        this.publish();
      }
      return;
    }
    if (updateSessionView(this.snapshot, update)) {
      this.recordTurnCost();
      this.publish();
    } else if (this.replaying) {
      this.replay(update);
    } else if (this.assistant && update.sessionUpdate === 'agent_message_chunk' &&
               update.content?.type === 'text' && text(update.content.text)) {
      this.assistant.text += update.content.text;
      this.publish({ streaming: true });
    } else if (['tool_call', 'tool_call_update'].includes(update.sessionUpdate) && this.updateTool(update)) {
      this.publish();
    }
  }

  replay(update) {
    const { sessionUpdate, content, toolCallId } = update;
    const rows = this.snapshot.messages;
    // pi-acp replays one complete saved message per chunk. Do not join saved
    // assistant messages: their Markdown (especially fences) must stay isolated.
    if (['user_message_chunk', 'agent_message_chunk'].includes(sessionUpdate) &&
        content?.type === 'text' && nonempty(content.text)) {
      const role = sessionUpdate === 'user_message_chunk' ? 'user' : 'assistant';
      if (role === 'user') this.recordPrompt(content.text);
      rows.push({ role, text: content.text, time: '履歴' });
    } else if (['tool_call', 'tool_call_update'].includes(sessionUpdate) && nonempty(toolCallId)) {
      if (this.toolUpdates.has(toolCallId)) {
        this.updateTool(update);
        return;
      }
      let owner = rows.at(-1);
      if (owner?.role !== 'assistant') {
        owner = { role: 'assistant', text: '', time: '履歴' };
        rows.push(owner);
      }
      this.updateTool(update, owner);
    }
  }

  restoreReplayPositions(anchors) {
    if (!anchors?.size) return;
    const restoreTurn = (peers) => {
      const placements = new Map();
      let sequence = 0;
      for (const message of peers) {
        for (const [i, tool] of array(message.tools).entries()) {
          const anchor = anchors.get(tool.id);
          if (isRead(tool) && !tool.target && anchor?.path) tool.target = fileTarget(this.snapshot.cwd, anchor.path);
          const position = replayPosition(message, peers, anchor);
          const owner = position?.owner ?? message;
          const entries = placements.get(owner) ?? [];
          entries.push({ tool, offset: position?.offset ?? message.toolOffsets?.[i] ?? Buffer.byteLength(message.text, 'utf8'),
            order: position && anchor.order, sequence: sequence++ });
          placements.set(owner, entries);
        }
      }
      for (const message of peers) {
        const entries = placements.get(message);
        if (!entries) {
          delete message.tools;
          delete message.toolOffsets;
          continue;
        }
        // Missing hints keep ACP order at an equal offset. Only sort by the
        // recorded call order when all tools at that offset have a hint.
        const unanchored = new Set(entries.filter((entry) => entry.order === undefined).map((entry) => entry.offset));
        entries.sort((a, b) => a.offset - b.offset || (unanchored.has(a.offset) ? a.sequence - b.sequence : a.order - b.order));
        message.tools = entries.map((entry) => entry.tool);
        message.toolOffsets = entries.map((entry) => entry.offset);
        for (const { tool } of entries) {
          const cached = this.toolUpdates.get(tool.id);
          if (cached?.tool === tool) cached.owner = message;
        }
      }
    };
    let peers = [];
    for (const message of this.snapshot.messages) {
      if (message.role === 'assistant') peers.push(message);
      else {
        restoreTurn(peers);
        peers = [];
      }
    }
    restoreTurn(peers);
    this.snapshot.messages = this.snapshot.messages.filter((message) => message.role !== 'assistant' || message.text || message.tools?.length);
  }

  updateTool(update, current = this.assistant) {
    const id = update.toolCallId;
    if (!text(id) || !id) return false;
    let cached = this.toolUpdates.get(id);
    if (update.sessionUpdate === 'tool_call' && current && cached?.owner !== current) cached = undefined;
    const owner = cached?.owner ?? current;
    if (!owner) return false;
    const { tool, source } = cached ?? { tool: { id, status: 'pending' }, source: {} };
    if (!cached) {
      // Capture the first event's position. Later output/status packets update
      // the same card, even when they arrive after later text or tool starts.
      (owner.tools ??= []).push(tool);
      (owner.toolOffsets ??= []).push(Buffer.byteLength(owner.text, 'utf8'));
    }
    for (const key of ['title', 'status', 'kind']) if (text(update[key])) tool[key] = update[key];
    // Content and locations can be replaced independently by partial ACP updates.
    for (const key of ['content', 'locations']) if (Array.isArray(update[key])) source[key] = update[key];
    if (this.snapshot.backend === 'pi' && /^subagent\w*$/.test(tool.title ?? '')) {
      const details = update.rawOutput?.details;
      if (tool.title === 'subagent_wait') {
        for (const completion of array(details?.completions)) {
          const run = this.subagentRuns.get(completion?.runId);
          if (run) completeSubagents(run, completion);
        }
      } else if (tool.title === 'subagent_status') {
        const run = this.subagentRuns.get(details?.runId);
        if (run && details.workflowChildren) {
          updateSubagents(run.tool, run.source, { rawOutput: { details: { workflowChildren: details.workflowChildren } } });
        }
      } else {
        if (object(update.rawInput)) source.rawInput = update.rawInput;
        updateSubagents(tool, source, update);
        if ((tool.title === 'subagent' || tool.title === 'subagent_workflow') && tool.runId) {
          if (!this.subagentRuns.has(tool.runId)) {
            this.subagentRuns.set(tool.runId, { tool, source, refreshUntil: Date.now() + 30 * 60_000 });
          }
          this.scheduleSubagentRefresh();
        }
      }
    }
    // A read preview displays the contents reported by the backend, not a
    // fresh filesystem read. Some ACP adapters put it only in rawOutput.
    if (isRead(tool) && Array.isArray(update.rawOutput?.content)) {
      source.rawContent = update.rawOutput.content.filter((item) => item?.type === 'text' && text(item.text))
        .map((item) => ({ type: 'content', content: { type: 'text', text: item.text } }));
    }
    const details = toolDetails(!source.content?.length && source.rawContent ? { ...source, content: source.rawContent } : source);
    if (details.length) tool.details = details;
    else delete tool.details;
    const inputCommand = [update.rawInput?.command, update.rawInput?.cmd].find(nonempty);
    if (inputCommand) source.inputCommand = inputCommand;
    if (source.inputCommand && (tool.kind === 'execute' || /^(?:powershell|pwsh|bash|shell)$/i.test(tool.title ?? ''))) {
      tool.command = source.inputCommand;
    }
    const inputPath = [update.rawInput?.path, update.rawInput?.file_path, update.rawInput?.filePath].find(nonempty);
    if (inputPath) source.inputPath = inputPath;
    if (isRead(tool) || isEdit(tool)) {
      const path = array(source.locations).find((item) => nonempty(item?.path))?.path
        ?? array(source.content).find((item) => item?.type === 'diff' && nonempty(item.path))?.path
        ?? source.inputPath;
      if (path) tool.target = fileTarget(this.snapshot.cwd, path);
    }
    this.toolUpdates.set(id, { tool, source, owner });
    return true;
  }

  requestPermission(rpc, params) {
    const { toolCall, options } = params ?? {};
    const cancel = () => this.acp.write({ id: rpc, result: { outcome: { outcome: 'cancelled' } } });
    if (!this.assistant || this.cancelRequested || params?.sessionId !== this.sessionId || !text(toolCall?.title) ||
        !Array.isArray(options) || !options.length ||
        !options.every((option) => text(option?.optionId) && text(option.name) && text(option.kind))) {
      cancel();
      return;
    }
    const id = randomUUID();
    const diffs = permissionDiffs(toolCall);
    this.pendingPermissions.set(id, { rpc, view: {
      id, title: toolCall.title, options: options.map(({ optionId, name, kind }) => ({ optionId, name, kind })),
      ...(diffs.length ? { diffs } : {}),
    } });
    this.publishPermissions();
  }

  publishPermissions() {
    this.snapshot.permissions = [...this.pendingPermissions.values()].map(({ view }) => view);
    this.publish();
  }

  permission(id, optionId) {
    const pending = this.pendingPermissions.get(id);
    if (!pending) throw new Error('Unknown permission request');
    if (optionId !== undefined && !pending.view.options.some((option) => option.optionId === optionId)) {
      throw new Error('Unknown permission option');
    }
    this.replyPermission(pending, optionId);
    this.pendingPermissions.delete(id);
    this.publishPermissions();
  }

  replyPermission({ rpc }, optionId) {
    const outcome = optionId === undefined ? { outcome: 'cancelled' } : { outcome: 'selected', optionId };
    this.acp.write({ id: rpc, result: { outcome } });
  }

  async setConfig(configId, value) {
    if (this.snapshot.busy || this.settingConfig) throw new Error('Session is busy');
    const option = this.snapshot.configOptions?.find((candidate) => candidate.id === configId &&
      (['model', 'thought_level'].includes(candidate.category) || candidate.id === 'model'));
    const choices = array(option?.options).flatMap((item) => array(item?.options).length ? item.options : [item]);
    if (!text(value) || !choices.some((item) => item?.value === value)) throw new Error('Unknown configuration option or value');
    this.settingConfig = true;
    try {
      const result = await this.acp.request('session/set_config_option', { sessionId: this.sessionId, configId, value }, 12_000);
      if (updateConfigOptions(this.snapshot, result?.configOptions)) this.publish();
    } finally {
      this.settingConfig = false;
    }
  }

  recordPrompt(prompt) {
    const heading = promptHeading(prompt);
    if (!heading) return;
    this.snapshot.firstPrompt ??= heading;
    this.snapshot.latestPrompt = heading;
  }

  requireIdleBackend() {
    if (this.acp.failure) throw this.acp.failure;
    if (this.snapshot.busy || this.settingConfig) throw new Error('Session is busy');
  }

  send(prompt, rawAttachmentLabels, rawAttachmentOffsets) {
    this.requireIdleBackend();
    if (this.promptQueue.length) throw new Error('Session has queued prompts');
    if (!nonempty(prompt)) throw new Error('Non-empty text is required');
    this.startPrompt(prompt, sanitizeAttachmentLabels(rawAttachmentLabels), sanitizeAttachmentOffsets(prompt, rawAttachmentOffsets));
  }

  enqueue(prompt, rawAttachmentLabels, rawAttachmentOffsets) {
    if (this.acp.failure) throw this.acp.failure;
    if (this.settingConfig) throw new Error('Session is busy');
    if (!nonempty(prompt)) throw new Error('Non-empty text is required');
    if (Buffer.byteLength(prompt) > maxQueuedPromptBytes) throw new Error('Queued text exceeds the size limit');
    if (this.promptQueue.length >= maxQueuedPrompts) throw new Error('Session queue is full');
    const id = randomUUID();
    const heading = prompt.split(/[\r\n]/, 1)[0].trim().slice(0, 256);
    const attachmentLabels = sanitizeAttachmentLabels(rawAttachmentLabels);
    const attachmentOffsets = sanitizeAttachmentOffsets(prompt, rawAttachmentOffsets);
    this.promptQueue.push({ id, heading, prompt, attachmentLabels, attachmentOffsets });
    const revision = (this.snapshot.queueRevision ?? 0) + 1;
    this.snapshot.queueRevision = revision;
    // A client enqueuing against a busy snapshot may arrive after the turn ended.
    if (this.snapshot.busy ? this.cancelRequested : !this.lastTurnAllowsQueue) this.queuePaused = true;
    if (!this.startQueuedPrompt()) this.publishQueue();
    return { id, revision };
  }

  removeQueuedPrompt(id) {
    const index = this.promptQueue.findIndex((entry) => entry.id === id);
    if (index < 0) throw new Error('Unknown queued prompt');
    this.promptQueue.splice(index, 1);
    if (!this.promptQueue.length) this.queuePaused = false;
    this.publishQueue();
  }

  resumeQueue() {
    this.requireIdleBackend();
    this.queuePaused = false;
    this.lastTurnAllowsQueue = true;
    if (!this.startQueuedPrompt()) this.publishQueue();
  }

  updateQueueView() {
    if (this.promptQueue.length) {
      this.snapshot.queue = this.promptQueue.map(({ id, heading, attachmentLabels }) => ({
        id, heading, ...(attachmentLabels && { attachmentLabels }),
      }));
    } else delete this.snapshot.queue;
    if (this.promptQueue.length && this.queuePaused) this.snapshot.queuePaused = true;
    else delete this.snapshot.queuePaused;
  }

  publishQueue() {
    this.updateQueueView();
    this.publish();
  }

  startQueuedPrompt() {
    if (this.snapshot.busy || this.settingConfig || this.queuePaused || this.acp.failure || !this.promptQueue.length) return false;
    const { prompt, attachmentLabels, attachmentOffsets } = this.promptQueue.shift();
    this.updateQueueView();
    this.startPrompt(prompt, attachmentLabels, attachmentOffsets);
    return true;
  }

  startPrompt(prompt, attachmentLabels, attachmentOffsets) {
    delete this.snapshot.error;
    delete this.snapshot.piContextPaths;
    this.snapshot.busy = true;
    this.snapshot.lastPromptAt = Date.now();
    this.cancelRequested = false;
    const currentCost = this.snapshot.usage?.cost;
    this.turnCostBaseline = currentCost
      ? { amount: currentCost.amount, currency: currentCost.currency }
      : { amount: 0, currency: 'USD' };
    this.assistant = { role: 'assistant', text: '', time: time(), streaming: true };
    this.recordPrompt(prompt);
    this.snapshot.messages.push({
      role: 'user', text: prompt, time: time(), ...(attachmentLabels && { attachmentLabels }),
      ...(attachmentOffsets && { attachmentOffsets }),
    }, this.assistant);
    this.publish();
    this.acp.request('session/prompt', { sessionId: this.sessionId, prompt: [{ type: 'text', text: prompt }] })
      .then((result) => this.finish(undefined, result?.stopReason), (error) => {
        if (!this.acp.failure) this.finish(message(error));
      });
  }

  cancel() {
    if (!this.snapshot.busy || this.cancelRequested) return;
    this.cancelRequested = true;
    if (this.promptQueue.length) {
      this.queuePaused = true;
      this.updateQueueView();
    }
    this.acp.write({ method: 'session/cancel', params: { sessionId: this.sessionId } });
    for (const pending of this.pendingPermissions.values()) this.replyPermission(pending);
    this.pendingPermissions.clear();
    this.publishPermissions();
  }

  finish(error, stopReason) {
    if (error !== undefined) this.snapshot.error = error;
    // Refusals, limits and unknown stop reasons do not authorize another prompt.
    this.lastTurnAllowsQueue = error === undefined && stopReason === 'end_turn' && !this.cancelRequested;
    if (!this.lastTurnAllowsQueue && this.promptQueue.length) {
      this.queuePaused = true;
      this.updateQueueView();
    }
    const hadTurn = Boolean(this.assistant);
    const completed = hadTurn && this.lastTurnAllowsQueue;
    if (this.assistant) {
      this.recordTurnCost();
      const cancelled = stopReason === 'cancelled' || (stopReason == null && this.cancelRequested);
      delete this.assistant.streaming;
      this.snapshot.lastTurn = {
        index: this.snapshot.messages.length,
        finishedAt: Date.now(),
        outcome: error !== undefined ? 'error' : cancelled ? 'cancelled' : 'done',
      };
    }
    this.turnCostBaseline = undefined;
    this.assistant = undefined;
    this.snapshot.busy = false;
    for (const pending of this.pendingPermissions.values()) this.replyPermission(pending);
    this.pendingPermissions.clear();
    this.publishPermissions();
    if (completed) {
      const { id, backend, cwd, title, lastTurn, messages } = this.snapshot;
      // The user message immediately precedes its assistant response. Exclude appended context.
      const user = messages[lastTurn.index - 2];
      const request = user.attachmentOffsets
        ? Buffer.from(user.text).subarray(0, user.attachmentOffsets[0]).toString()
        : user.text;
      const event = { event: 'turn_completed', session: id, turn: lastTurn.index,
        backend, cwd, title, prompt: promptHeading(request) };
      for (const client of this.clients) if (client.turnEvents) client.reply(event);
    }
    this.startQueuedPrompt();
    if (hadTurn) this.refreshPiCosts(); // Read only at turn boundaries, not per streamed token.
  }
}

class Client {
  // Keep only live snapshot references while blocked, with non-token updates eligible for immediate delivery.
  pendingSnapshots = new Map();
  snapshotTimer;

  constructor(socket) {
    this.socket = socket;
    socket.on('drain', () => this.flushSnapshots());
  }

  reply(packet) {
    // Replies are not replaceable; the socket keeps them in write order even under backpressure.
    if (this.socket.writable) this.socket.write(encode(packet));
  }

  publishSnapshot(snapshot, streaming) {
    if (!this.socket.writable) return;
    if (!streaming || !this.pendingSnapshots.has(snapshot)) this.pendingSnapshots.set(snapshot, !streaming);
    if (streaming) this.scheduleSnapshots();
    else this.flushSnapshots();
  }

  scheduleSnapshots() {
    if (this.snapshotTimer || !this.socket.writable || this.socket.writableNeedDrain) return;
    this.snapshotTimer = setTimeout(() => {
      this.snapshotTimer = undefined;
      this.flushSnapshots(true);
    }, snapshotIntervalMs).unref();
  }

  flushSnapshots(includeStreaming = false) {
    if (!this.socket.writable || this.socket.writableNeedDrain) return;
    for (const [snapshot, immediate] of this.pendingSnapshots) {
      if (!immediate && !includeStreaming) continue;
      this.pendingSnapshots.delete(snapshot);
      if (!this.socket.write(encode({ event: 'snapshot', session: snapshot }))) break;
    }
    if (this.pendingSnapshots.size) this.scheduleSnapshots();
    else this.clearSnapshots();
  }

  clearSnapshots() {
    clearTimeout(this.snapshotTimer);
    this.snapshotTimer = undefined;
    this.pendingSnapshots.clear();
  }
}

async function openPrivateFile(path) {
  if (!windows) return open(path, 'wx', 0o600);
  // Windows ignores POSIX modes. Give the file a private DACL at creation so it
  // is never openable through inherited permissions, even before it has a token.
  const script = `
$ErrorActionPreference = 'Stop'
$acl = [System.Security.AccessControl.FileSecurity]::new()
$acl.SetAccessRuleProtection($true, $false)
$sid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
$acl.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new($sid, 'FullControl', 'Allow'))
$file = [System.IO.FileStream]::new($env:CHAT_BRIDGE_PRIVATE_FILE, 'CreateNew', 'FullControl', 'None', 4096, 'None', $acl)
$file.Dispose()
`;
  await promisify(execFile)(join(system32, 'WindowsPowerShell', 'v1.0', 'powershell.exe'),
    ['-NoProfile', '-NonInteractive', '-EncodedCommand', Buffer.from(script, 'utf16le').toString('base64')], {
      windowsHide: true, env: { ...process.env, CHAT_BRIDGE_PRIVATE_FILE: toNamespacedPath(path) },
    });
  return open(path, 'r+');
}

async function run(descriptor) {
  const guard = `${descriptor}.lock`;
  const token = randomBytes(32).toString('hex');
  const tokenBytes = Buffer.from(token);
  const resolver = createExecutableResolver();
  const sessions = new Map();
  const clients = new Set();
  const starting = new Set();
  let closing = false;
  let published = false;
  let temp;
  let lock;

  function sessionById(id) {
    const session = sessions.get(id);
    if (!session) throw new Error('Unknown session');
    return session;
  }

  async function workspace(requestedCwd) {
    if (!text(requestedCwd) || !isAbsolute(requestedCwd)) throw new Error('Absolute cwd is required');
    const cwd = await realpath(requestedCwd);
    if (!(await stat(cwd)).isDirectory()) throw new Error('cwd must be a directory');
    return cwd;
  }

  async function startSession(backend, cwd, copy) {
    let session;
    try {
      if (closing) throw new Error('Broker is shutting down');
      const executable = await resolver.launch(backend);
      if (closing) throw new Error('Broker is shutting down');
      session = new Session(backend, cwd, executable);
      starting.add(session);
      await session.initialize(copy);
      if (closing) throw new Error('Broker is shutting down');
      sessions.set(session.snapshot.id, session);
      return session;
    } catch (error) {
      if (error?.code === 'ENOENT') resolver.clearCache();
      const child = session?.acp.child;
      const closed = child && child.exitCode === null && child.signalCode === null
        ? once(child, 'close').catch(() => {}) : undefined;
      session?.acp.fail(error);
      if (copy) {
        if (closed) {
          const controller = new AbortController();
          try {
            await Promise.race([closed, delay(1800, undefined, { signal: controller.signal })]);
          } finally {
            controller.abort();
          }
        }
        try {
          await copy.discard();
        } catch (cleanupError) {
          throw new Error(`${message(error)}; could not remove the unused copy: ${message(cleanupError)}`);
        }
      }
      throw error;
    } finally {
      if (session) starting.delete(session);
    }
  }

  function attach(client, session) {
    if (client.socket.writable) {
      session.clients.add(client);
      session.scheduleSubagentRefresh();
    }
    return session.snapshot;
  }

  async function dispatch(client, method, params) {
    switch (method) {
      case 'open': {
        const { backend, session: id, cwd: requestedCwd } = params;
        if (!text(backend) || !isBackend(backend)) throw new Error('Unknown backend');
        const cwd = await workspace(requestedCwd);
        if (closing) throw new Error('Broker is shutting down');
        if (id === undefined) return attach(client, await startSession(backend, cwd));
        const session = sessionById(id);
        if (session.snapshot.backend !== backend || session.snapshot.cwd !== cwd) {
          throw new Error('Session backend or cwd does not match');
        }
        return attach(client, session);
      }
      case 'pi_sessions': {
        const cwd = await workspace(params.cwd);
        if (params.workspacePicker !== true) return listPiSessions(cwd);
        const openIds = new Set([...sessions.values()].flatMap(({ snapshot }) =>
          snapshot.cwd === cwd && snapshot.piSessionId ? [snapshot.piSessionId] : []));
        return listPiSessions(cwd, openIds);
      }
      case 'pi_import': {
        const cwd = await workspace(params.cwd);
        const copy = await forkPiSession(cwd, params.source);
        return attach(client, await startSession('pi', cwd, copy));
      }
      case 'list': return [...sessions.values()].map(({ snapshot: {
        id, backend, cwd, busy, title, firstPrompt, latestPrompt, lastPromptAt, lastTurn, piSessionId, usage,
      } }) => ({ id, backend, cwd, busy, title, firstPrompt, latestPrompt, lastPromptAt, lastTurn, piSessionId,
        ...(params.includeUsage === true && (usage?.used !== undefined || usage?.size !== undefined || usage?.model !== undefined) && {
          usage: {
            ...(usage.used !== undefined && { used: usage.used }),
            ...(usage.size !== undefined && { size: usage.size }),
            ...(usage.model !== undefined && { model: usage.model }),
          },
        }),
        ...(backend === 'pi' && isSubagentSessionTitle(title) && { subagent: true }) }));
      case 'close': {
        const session = sessionById(params.session);
        sessions.delete(params.session);
        session.close();
        return null;
      }
      case 'send': sessionById(params.session).send(params.text, params.attachmentLabels, params.attachmentOffsets); return null;
      case 'enqueue': return sessionById(params.session).enqueue(params.text, params.attachmentLabels, params.attachmentOffsets);
      case 'queue_remove': sessionById(params.session).removeQueuedPrompt(params.id); return null;
      case 'queue_resume': sessionById(params.session).resumeQueue(); return null;
      case 'cancel': sessionById(params.session).cancel(); return null;
      case 'permission': sessionById(params.session).permission(params.id, params.optionId); return null;
      case 'set_config': await sessionById(params.session).setConfig(params.configId, params.value); return null;
      default: throw new Error('Unknown method');
    }
  }

  async function request(client, line) {
    if (!client.socket.writable) return;
    let id = null;
    try {
      const packet = JSON.parse(line);
      if (rpcId(packet?.id)) id = packet.id;
      const supplied = text(packet?.token) ? Buffer.from(packet.token) : Buffer.alloc(0);
      if (supplied.length !== tokenBytes.length || !timingSafeEqual(supplied, tokenBytes)) throw new Error('Unauthorized');
      if (id === null || !text(packet.method) || !object(packet.params)) throw new Error('Invalid request');
      if (closing) throw new Error('Broker is shutting down');
      // Older Neovim clients only understand replies and snapshots.
      if (packet.turnEvents === true) client.turnEvents = true;
      if (packet.method === 'shutdown') {
        client.reply({ id, result: null });
        void shutdown(client);
        return;
      }
      const result = await dispatch(client, packet.method, packet.params);
      client.reply({ id, result });
    } catch (error) {
      client.reply({ id, error: message(error) });
    }
  }

  const server = createServer((socket) => {
    if (closing) { socket.destroy(); return; }
    const client = new Client(socket);
    clients.add(client);
    socket.on('error', () => socket.destroy());
    socket.on('close', () => {
      client.clearSnapshots();
      clients.delete(client);
      for (const session of sessions.values()) session.clients.delete(client);
    });
    readLines(socket, (line) => void request(client, line), () => socket.destroy());
  });

  async function cleanup() {
    if (published) await rm(descriptor, { force: true });
    if (temp) await rm(temp, { force: true });
    if (lock) {
      await lock.close();
      await rm(guard, { force: true });
    }
  }

  async function shutdown(replyClient) {
    if (closing) return;
    closing = true;
    server.close();
    for (const client of clients) {
      client.clearSnapshots();
      const { socket } = client;
      if (client === replyClient) {
        socket.end();
        socket.setTimeout(1000, () => socket.destroy());
      } else socket.destroy();
    }
    for (const session of [...starting, ...sessions.values()]) session.acp.fail(new Error('Broker is shutting down'));
    try { await cleanup(); } catch (error) { report(error); }
  }

  try {
    lock = await open(guard, 'wx', 0o600);
    await new Promise((succeed, reject) => {
      server.once('error', reject);
      server.listen(0, '127.0.0.1', succeed);
    });
    const path = `${descriptor}.${randomUUID()}.tmp`;
    const file = await openPrivateFile(path);
    temp = path;
    try {
      await file.writeFile(encode({ port: server.address().port, token }));
    } finally {
      await file.close();
    }
    // Publish all at once, without ever overwriting a pre-existing descriptor.
    await link(path, descriptor);
    published = true;
    await rm(path, { force: true });
    temp = undefined;
  } catch (error) {
    await shutdown();
    throw error;
  }
  server.on('error', (error) => { report(error); void shutdown(); });
  process.on('SIGINT', () => void shutdown());
  process.on('SIGTERM', () => void shutdown());
}

function report(error) {
  console.error(`chat broker: ${message(error)}`);
  process.exitCode = 1;
}

if (process.argv.length !== 3) report(new Error('Usage: node broker.mjs <descriptorPath>|--check'));
else if (process.argv[2] === '--check') process.stdout.write(encode(await createExecutableResolver().check()));
else await run(resolve(process.argv[2])).catch(report);
