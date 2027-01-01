import { execFileSync } from 'node:child_process';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

export function agentChatPaths() {
  const config = process.env.CHAT_BRIDGE_TEST_APPLIED === '1'
    ? execFileSync('nvim', ['--headless', '-u', 'NONE', '-i', 'NONE',
      '--cmd', 'lua io.stdout:write(vim.fn.stdpath("config"))', '+qa'], { encoding: 'utf8', windowsHide: true })
    : fileURLToPath(new URL('../home/dot_config/nvim', import.meta.url));
  return { config, runtime: join(config, 'plugins', 'agent-chat.nvim') };
}
