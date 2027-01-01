import assert from 'node:assert/strict';
import { realpathSync } from 'node:fs';
import { join } from 'node:path';
import { createInterface } from 'node:readline';

const [backend, loadFixture] = process.argv.slice(2);
if (!['pi', 'opencode'].includes(backend)) process.exit(0);
const sessionId = `fake-${backend}`;
const plan = backend === 'pi' && loadFixture === 'plan';
const rpc = (packet) => process.stdout.write(JSON.stringify({ jsonrpc: '2.0', ...packet }) + '\n');
const reply = (id, result) => rpc({ id, result });
const update = (sessionUpdate, data, session = sessionId) => rpc({ method: 'session/update', params: {
  sessionId: session, update: { sessionUpdate, ...data },
} });
const chunk = (text, session) => update('agent_message_chunk', { content: { type: 'text', text } }, session);
const toolCall = { toolCallId: 'tool-1', title: 'SubAgent: inspect docs', kind: 'other', status: 'in_progress',
  content: [{ type: 'diff', path: 'README.md', oldText: 'old\n', newText: 'new\n' }],
};
const configOptions = (currentValue) => [{ type: 'select', id: 'model', category: 'model', name: 'Model',
  currentValue, options: [{ value: 'provider/main', name: 'Main' }, { value: 'provider/next', name: 'Next' }],
}];
const content = (text) => [{ type: 'content', content: { type: 'text', text } }];
const subagentUpdate = (status, details, text) => update('tool_call_update', {
  toolCallId: 'subagent-call', status,
  ...(details && { rawOutput: { details, ...(text && { content: [{ type: 'text', text }] }) } }),
  ...(text && { content: content(text) }),
});
const options = [
  { optionId: 'yes', name: 'Allow once', kind: 'allow_once' },
  { optionId: 'no', name: 'Reject once', kind: 'reject_once' },
];
let initialized = false;
let prompt;
let cancelStopReason = 'cancelled';
const unsupported = new Set();

createInterface({ input: process.stdin }).on('line', (line) => {
  const { jsonrpc, id, method, params, result, error } = JSON.parse(line);
  assert.equal(jsonrpc, '2.0');
  switch (method) {
    case 'initialize':
      assert.equal(params.protocolVersion, 1);
      assert.deepEqual(params.clientCapabilities, {});
      initialized = true;
      reply(id, { protocolVersion: 1 });
      break;
    case 'session/new':
      assert(initialized);
      assert.equal(params.cwd, realpathSync(process.cwd()));
      assert.deepEqual(params.mcpServers, []);
      const availableCommands = [{ name: 'inspect', description: `Inspect ${backend}` }];
      if (plan) availableCommands.push({ name: 'planon', description: 'Enable Plan mode' },
        { name: 'planoff', description: 'Disable Plan mode' });
      update('available_commands_update', { availableCommands });
      if (backend === 'pi') {
        update('usage_update', { used: 999 }, 'other-session');
        update('usage_update', { used: 0, size: 128_000 });
      }
      reply(id, { sessionId, ...(backend === 'pi' && { configOptions: configOptions('provider/main') }) });
      break;
    case 'session/load': {
      assert.equal(backend, 'pi');
      assert.equal(params.cwd, realpathSync(process.cwd()));
      const { sessionId: loaded } = params;
      assert.match(loaded, /^[a-f0-9-]{36}$/);
      if (loadFixture === 'read-replay') {
        update('user_message_chunk', { content: { type: 'text', text: 'Read the fixture' } }, loaded);
        chunk('Saved read summary', loaded);
        update('tool_call', { toolCallId: 'saved-read', title: 'Read', kind: 'read', status: 'pending' }, loaded);
        update('tool_call_update', { toolCallId: 'saved-read', status: 'completed',
          content: content('Saved read content') }, loaded);
        reply(id, { configOptions: configOptions('provider/main') });
      } else {
        rpc({ id, error: { code: -32603, message: 'fixture refused session/load' } });
      }
      break;
    }
    case 'session/set_config_option':
      assert.equal(params.sessionId, sessionId);
      assert.equal(params.configId, 'model');
      assert(['provider/main', 'provider/next'].includes(params.value));
      setTimeout(() => reply(id, { configOptions: configOptions(params.value) }), 50);
      break;
    case 'session/prompt': {
      assert.equal(params.sessionId, sessionId);
      assert(!prompt);
      const [{ type, text }] = params.prompt;
      assert.equal(type, 'text');
      if (plan && /^\/plan(on|off)$/.test(text)) {
        update('agent_message_chunk', {
          content: { type: 'text', text: `AgentChat Pi plan v1 ${process.env.AGENT_CHAT_PI_CONTEXT_TOKEN} ${text.slice(5)}` },
          _meta: { piAcp: { notify: { level: 'info' } } },
        });
        reply(id, { stopReason: 'end_turn' });
        break;
      }
      if (text === 'backend exit') process.exit(17);
      if (text === 'backend error') { rpc({ id, error: { code: -32603, message: 'fake prompt failed' } }); break; }
      prompt = id;
      chunk('wrong-session', 'other-session');
      chunk(`${backend}: `);
      if (text === 'wait for cancel' || text === 'wait for cancel racing end_turn') {
        cancelStopReason = text === 'wait for cancel' ? 'cancelled' : 'end_turn';
        break;
      }
      if (text.trimStart().startsWith('queue echo ') || text.startsWith('queue stop ')) {
        const stopReason = text.startsWith('queue stop ') ? text.slice('queue stop '.length) : 'end_turn';
        chunk(text);
        reply(prompt, stopReason === 'missing' ? {} : { stopReason });
        prompt = undefined;
        break;
      }
      if (text === 'report Pi context' || text === 'report empty Pi context') {
        const context = (paths, token = process.env.AGENT_CHAT_PI_CONTEXT_TOKEN, session) => update('agent_message_chunk', {
          content: { type: 'text', text: `AgentChat Pi context v1 ${token} ${JSON.stringify(paths)}` },
          _meta: { piAcp: { notify: { level: 'info' } } },
        }, session);
        const path = join(process.cwd(), 'AGENTS.md');
        context([path], undefined, 'other-session');
        context(text === 'report Pi context' ? [path, path] : []);
        context(['not-absolute']); // Invalid packets cannot replace a valid report.
        chunk('response');
        reply(prompt, { stopReason: 'end_turn' });
        prompt = undefined;
        break;
      }
      if (text === 'plain prompt') {
        chunk('こんにちは');
        reply(prompt, { stopReason: 'end_turn' });
        prompt = undefined;
        break;
      }
      if (text === 'shell timeline') {
        update('tool_call', { toolCallId: 'shell-1', title: 'powershell', kind: 'other', status: 'pending' });
        update('tool_call_update', { toolCallId: 'shell-1', status: 'in_progress', rawInput: { command: 'Get-Location\r\nGet-Date' } });
        update('tool_call_update', { toolCallId: 'shell-1', status: 'completed' });
        update('tool_call', { toolCallId: 'shell-2', title: 'bash', kind: 'execute', status: 'completed', rawInput: { cmd: 'pwd' } });
        reply(prompt, { stopReason: 'end_turn' });
        prompt = undefined;
        break;
      }
      if (text === 'edit timeline') {
        update('tool_call', { toolCallId: 'edit-1', title: 'edit', kind: 'edit', status: 'pending',
          locations: [{ path: join(process.cwd(), 'hoge.lua') }] });
        update('tool_call_update', { toolCallId: 'edit-1', status: 'completed' });
        update('tool_call', { toolCallId: 'edit-2', title: 'write_file', status: 'completed',
          rawInput: { file_path: 'src/new.lua' } });
        update('tool_call', { toolCallId: 'edit-3', title: 'apply_patch', kind: 'edit', status: 'completed',
          content: [{ type: 'diff', path: 'src/patched.lua', oldText: 'old', newText: 'new' }] });
        reply(prompt, { stopReason: 'end_turn' });
        prompt = undefined;
        break;
      }
      if (text === 'read timeline') {
        chunk('出力\n');
        update('tool_call', { toolCallId: 'read-1', title: 'read', kind: 'read', status: 'pending',
          locations: [{ path: join(process.cwd(), 'hoge.lua') }] });
        // A sparse progress event reserves the second position, even though its title is late.
        update('tool_call_update', { toolCallId: 'read-2', status: 'in_progress' });
        chunk('\nhogehogehoge\n');
        update('tool_call', { toolCallId: 'read-3', title: 'read', kind: 'read', status: 'completed',
          rawInput: { path: 'src/last.lua' } });
        update('tool_call_update', { toolCallId: 'read-1', status: 'completed', content: content('first read output') });
        update('tool_call_update', { toolCallId: 'read-2', title: 'Read', kind: 'read', status: 'completed',
          locations: [{ path: join(process.cwd(), 'second.lua') }] });
        chunk('\n**完了**');
        reply(prompt, { stopReason: 'end_turn' });
        prompt = undefined;
        break;
      }
      if (text === 'subagent background' || text === 'background wait') {
        const runId = 'c1500100-5a30-4dab-b5fa-e9896b674000';
        if (text === 'subagent background') {
          update('tool_call', { toolCallId: 'bg-launch', title: 'subagent', kind: 'other', status: 'pending',
            rawInput: { agent: 'scout', task: 'Check the fixtures', async: true } });
          update('tool_call_update', { toolCallId: 'bg-launch', status: 'completed',
            rawOutput: { details: { mode: 'single', asyncId: runId, runId, results: [], mission: { runs: [{ runId, status: 'active' }] } } } });
        } else {
          update('tool_call', { toolCallId: 'bg-wait', title: 'subagent_wait', kind: 'other', status: 'in_progress' });
          update('tool_call_update', { toolCallId: 'bg-wait', status: 'completed', rawOutput: { details: {
            mode: 'management', results: [], completions: [{ runId, mode: 'single', results: [{ agent: 'scout', model: 'provider/child',
              success: true, usage: { cost: 0.12, input: 20, output: 5, cacheRead: 12, cacheWrite: 3, turns: 2 } }] }],
          } } });
        }
        reply(prompt, { stopReason: 'end_turn' });
        prompt = undefined;
        break;
      }
      if (text === 'subagent single') {
        update('tool_call', { toolCallId: 'subagent-call', title: 'subagent', kind: 'other', status: 'in_progress',
          rawInput: { agent: 'scout', task: 'Inspect setup', model: 'requested/default' },
        });
        const child = { index: 0, agent: 'scout', task: '[prompt redacted]', model: 'provider/child', exitCode: 0,
          usage: { cost: 0, input: 1662, output: 35, cacheRead: 0, cacheWrite: 0, turns: 2 } };
        const progress = { index: 0, agent: child.agent, model: child.model, status: 'running', recentOutput: ['Read setup'],
          currentTool: 'read', currentPath: 'README.md' };
        subagentUpdate('in_progress', { mode: 'single', results: [{ ...child, progress }], progress: [progress] }, 'Agent running.');
        reply(prompt, { stopReason: 'end_turn' });
        prompt = undefined;
        // Detached/late notifications can be delivered after the parent turn ends.
        setTimeout(() => subagentUpdate('completed', { mode: 'single', results: [{ ...child, finalOutput: 'Setup inspected' }] }, 'Setup inspected'), 80);
        break;
      }
      if (text === 'subagent parallel' || text === 'subagent workflow') {
        const workflow = text === 'subagent workflow';
        update('tool_call', { toolCallId: 'subagent-call', title: 'subagent', kind: 'other', status: 'pending' });
        update('tool_call_update', { toolCallId: 'subagent-call', status: 'in_progress', locations: [{ path: 'README.md', line: 2 }],
          rawInput: { tasks: [{ agent: 'scout', task: 'Inspect docs' }, { agent: 'scout', task: 'Inspect tests' }] },
        });
        const mode = workflow ? 'workflow' : 'parallel';
        const first = { index: 0, agent: 'scout', model: 'provider/child', status: 'completed', recentOutput: ['Read README'] };
        const second = { index: workflow ? 0 : 1, agent: 'scout', model: 'provider/other-child', status: 'running' };
        if (workflow) {
          subagentUpdate('in_progress', { mode, results: [], workflowChildren: { version: 1, children: [
            { childId: 'task-2', state: second.status, agent: second.agent, model: second.model },
            { childId: 'task-1', state: first.status, agent: first.agent, model: first.model },
          ] } }, 'Workflow running.');
        } else {
          subagentUpdate('in_progress', { mode, progress: [first, second] }, 'Agents running.');
          subagentUpdate('in_progress', { mode, progress: [{ index: 1, status: 'running', progressText: 'Reading test files' }] });
        }
        // The final update can omit a child already reported by an earlier update.
        const result = { index: second.index, ...(workflow && { workflowKey: 'task-2' }), agent: 'scout', task: '[prompt redacted]',
          exitCode: 0, usage: { cost: 0.003 }, finalOutput: 'Tests inspected' };
        subagentUpdate('completed', { mode, results: [result], totalCost: { costUsd: 0.1 } }, 'Docs and tests inspected');
        update('config_option_update', { configOptions: configOptions('provider/wrong') }, 'other-session');
        update('config_option_update', { configOptions: configOptions('provider/next') });
        update('usage_update', { used: -10, size: 0, cost: { amount: -0.1, currency: 'USD' } });
        update('usage_update', { used: 200, size: 64_000, cost: { amount: workflow ? 0.03 : 0.01, currency: 'USD' } });
        reply(prompt, { stopReason: 'end_turn' });
        // Capacity and occupancy can change without a cost in the update (e.g. after compaction).
        update('usage_update', { used: 50 });
        prompt = undefined;
        break;
      }
      update('tool_call', toolCall);
      unsupported.add('fs');
      unsupported.add('terminal');
      rpc({ id: 'fs', method: 'fs/read_text_file', params: { sessionId, path: 'not-allowed' } });
      rpc({ id: 'terminal', method: 'terminal/create', params: { sessionId, command: 'not-allowed' } });
      rpc({ id: 'permission', method: 'session/request_permission', params: { sessionId, toolCall, options } });
      break;
    }
    case 'session/cancel':
      assert.equal(id, undefined);
      assert.equal(params.sessionId, sessionId);
      assert(prompt);
      chunk('cancelled');
      reply(prompt, { stopReason: cancelStopReason });
      prompt = undefined;
      cancelStopReason = 'cancelled';
      break;
    case undefined:
      if (id === 'permission') {
        assert.equal(unsupported.size, 0);
        const { outcome } = result;
        chunk(outcome.outcome === 'selected' ? `selected ${outcome.optionId}` : outcome.outcome);
        update('tool_call_update', { toolCallId: toolCall.toolCallId, status: 'completed',
          content: [{ type: 'content', content: { type: 'text', text: 'Docs inspected' } }],
        });
        reply(prompt, { stopReason: 'end_turn' });
        prompt = undefined;
      } else {
        assert(unsupported.delete(id));
        assert.equal(error.code, -32601);
      }
      break;
    default: throw new Error(`Unexpected method ${method}`);
  }
});
