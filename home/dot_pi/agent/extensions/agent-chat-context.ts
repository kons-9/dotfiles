import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

// This extension only observes context chosen by Pi. It does not load files,
// register a model tool, or add a message to the conversation.
export default function (pi: ExtensionAPI) {
  const token = process.env.AGENT_CHAT_PI_CONTEXT_TOKEN;
  if (!token || !/^[0-9a-f-]{36}$/.test(token)) return;

  pi.on("before_agent_start", (event, ctx) => {
    if (ctx.mode !== "rpc" || !Array.isArray(event.systemPromptOptions?.contextFiles)) return;
    const paths = [...new Set(event.systemPromptOptions.contextFiles.map((file) => file.path))];
    const report = JSON.stringify(paths);
    if (report.length <= 64 * 1024) ctx.ui.notify(`AgentChat Pi context v1 ${token} ${report}`, "info");
  });
}
