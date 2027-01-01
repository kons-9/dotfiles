import assert from 'node:assert/strict';
import { createInterface } from 'node:readline';

const sessionId = 'burst-fixture';
const encode = (packet) => JSON.stringify({ jsonrpc: '2.0', ...packet }) + '\n';
const chunk = (text) => encode({ method: 'session/update', params: { sessionId, update: {
  sessionUpdate: 'agent_message_chunk', content: { type: 'text', text },
} } });
const reply = (id, result) => encode({ id, result });

createInterface({ input: process.stdin }).on('line', (line) => {
  const { id, method, params } = JSON.parse(line);
  const done = () => reply(id, { stopReason: 'end_turn' });
  switch (method) {
    case 'initialize': process.stdout.write(reply(id, { protocolVersion: 1 })); break;
    case 'session/new': process.stdout.write(reply(id, { sessionId })); break;
    case 'session/prompt': {
      const text = params.prompt[0].text;
      if (text === 'seed history') {
        process.stdout.write(chunk('h'.repeat(1_350_000)) + done());
        break;
      }
      assert.equal(text, 'burst');
      const batch = chunk('x').repeat(16);
      let batches = 0;
      // Spread batches across several flush intervals while keeping the client paused.
      const timer = setInterval(() => {
        process.stdout.write(batch);
        if (++batches === 32) {
          clearInterval(timer);
          process.stdout.write(chunk('done') + done());
        }
      }, 12);
      break;
    }
    default: throw new Error(`Unexpected method ${method}`);
  }
});
