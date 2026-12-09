// Pi extension: block every tool call that allow.txt does not name, before
// kei-lime-pi sends it to Kei. Load it ahead of kei-lime-pi.
//
// kei-lime-pi lets Pi run a call that no Kei policy names ("unmatched"). This
// guard closes that gap: bash only for the command prefixes in allow.txt, with
// no shell metacharacters; read, write and edit only inside the folders in
// allow.txt; every other tool blocked. If allow.txt is missing or broken, every
// call is blocked.
//
// The allow file is allow.txt next to this file, or the path in
// STRICT_GUARD_ALLOW.
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { type Allow, type Block, REASON, decide, loadAllow } from "./rules.ts";

type Event = { toolName: string; input: unknown };
type Ctx = { cwd: string };

/** The tool_call handler for the allow file at path. */
export function createToolCallHandler(path: string): (event: Event, ctx: Ctx) => Block | undefined {
  let allow: Allow | undefined;
  try {
    allow = loadAllow(path);
  } catch {
    allow = undefined;
  }
  return (event, ctx) => {
    try {
      if (!allow) return { block: true, reason: REASON.error };
      const { toolName, input } = event;
      if (typeof toolName !== "string" || input === null || typeof input !== "object" || Array.isArray(input)) {
        return { block: true, reason: REASON.error };
      }
      return decide({ tool: toolName, input: input as Record<string, unknown> }, allow, ctx.cwd);
    } catch {
      return { block: true, reason: REASON.error };
    }
  };
}

export default function (pi: ExtensionAPI) {
  const path = process.env.STRICT_GUARD_ALLOW ?? join(dirname(fileURLToPath(import.meta.url)), "allow.txt");
  const handler = createToolCallHandler(path);
  pi.on("tool_call", async (event, ctx) => handler(event, ctx));
}
