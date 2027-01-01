import assert from 'node:assert/strict';
import { test } from 'node:test';
import extension from '../home/dot_pi/agent/extensions/agent-chat-plan.ts';

function setup(token) {
  const handlers = new Map();
  const notices = [];
  let tools = ['read', 'find', 'powershell', 'bash', 'edit', 'write', 'subagent', 'mcp_example'];
  const commands = new Map();
  const originalToken = process.env.AGENT_CHAT_PI_CONTEXT_TOKEN;
  try {
    if (token === undefined) delete process.env.AGENT_CHAT_PI_CONTEXT_TOKEN;
    else process.env.AGENT_CHAT_PI_CONTEXT_TOKEN = token;
    extension({
      registerCommand(name, { handler }) { commands.set(name, handler); },
      on(name, handler) { handlers.set(name, handler); },
      getActiveTools: () => tools,
      setActiveTools: (next) => { tools = next; },
    });
  } finally {
    if (originalToken === undefined) delete process.env.AGENT_CHAT_PI_CONTEXT_TOKEN;
    else process.env.AGENT_CHAT_PI_CONTEXT_TOKEN = originalToken;
  }
  return {
    names: [...commands.keys()],
    command: (name, args = '', idle = true) => commands.get(name)(args, {
      isIdle: () => idle, ui: { notify: (...notice) => notices.push(notice) },
    }),
    tools: () => tools,
    notices,
    call: (toolName) => handlers.get('tool_call')({ toolName }),
    before: () => {
      const sections = {};
      handlers.get('before_agent_start')({ systemPromptOptions: { sections } });
      return sections.agent_chat_plan;
    },
  };
}

test('Plan mode is opt-in, limits tool calls and restores the exact active set', async () => {
  assert.deepEqual(setup().names, []);
  const pi = setup('a1300000-1111-1111-1111-111111111111');
  assert.deepEqual(pi.names, ['planon', 'planoff']);
  const original = [...pi.tools()];
  assert.equal(pi.before(), undefined);
  await pi.command('planon', '', false);
  await pi.command('planon', 'extra');
  assert.deepEqual(pi.tools(), original);

  await pi.command('planon');
  await pi.command('planon');
  assert.deepEqual(pi.tools(), ['read', 'find']);
  assert.match(pi.before(), /concrete implementation plan/);
  assert.equal(pi.call('read'), undefined);
  for (const tool of ['powershell', 'bash', 'edit', 'write', 'subagent', 'mcp_example', 'codemode']) {
    assert.equal(pi.call(tool).block, true);
  }
  assert.match(pi.notices.at(-1)[0], / on$/);
  await pi.command('planoff');
  await pi.command('planoff');
  assert.deepEqual(pi.tools(), original);
  assert.equal(pi.before(), undefined);
  assert.equal(pi.call('edit'), undefined);
  assert.match(pi.notices.at(-1)[0], / off$/);
});
