import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

const readOnlyTools = new Set(["read", "grep", "find", "ls"]);
const guidance = `AgentChat Plan mode is active. Investigate using only the available read-only tools. Do not make changes, run commands, or delegate work. Reply with a concrete implementation plan: affected files, ordered steps, verification, and any open questions. Wait for an explicit implementation request after Plan mode is disabled.`;

export default function (pi: ExtensionAPI) {
  // Only register in Pi processes launched by the AgentChat broker.
  const token = process.env.AGENT_CHAT_PI_CONTEXT_TOKEN;
  if (!token || !/^[0-9a-f-]{36}$/.test(token)) return;

  let previousTools: string[] | undefined;

  for (const [name, enabled] of [["planon", true], ["planoff", false]] as const) {
    pi.registerCommand(name, {
      description: enabled ? "Enable read-only Plan mode" : "Disable Plan mode",
      handler: async (args, ctx) => {
        if (args.trim() !== "") {
          ctx.ui.notify(`Usage: \\${name}`, "warning");
          return;
        }
        if (!ctx.isIdle()) {
          ctx.ui.notify("Wait for the current turn to finish before changing Plan mode.", "warning");
          return;
        }
        if (enabled && previousTools === undefined) {
          const active = [...pi.getActiveTools()];
          pi.setActiveTools(active.filter((tool) => readOnlyTools.has(tool)));
          previousTools = active;
        } else if (!enabled && previousTools !== undefined) {
          pi.setActiveTools(previousTools);
          previousTools = undefined;
        }
        ctx.ui.notify(`AgentChat Pi plan v1 ${token} ${enabled ? "on" : "off"}`, "info");
      },
    });
  }

  pi.on("before_agent_start", (event) => {
    if (previousTools !== undefined) event.systemPromptOptions.sections.agent_chat_plan = guidance;
  });

  // Also reject calls not in the allowlist if another extension later exposes
  // more tools or the model attempts to call a tool from earlier in the chat.
  pi.on("tool_call", (event) => {
    if (previousTools !== undefined && !readOnlyTools.has(event.toolName)) {
      return { block: true, reason: "AgentChat Plan mode permits only read-only tools." };
    }
  });
}
