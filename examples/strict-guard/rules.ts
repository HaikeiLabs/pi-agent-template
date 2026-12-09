// Allowlist decisions for Pi tool calls. Every call that is not an explicit
// allow returns a block; callers treat a thrown error as a block too.
import { lstatSync, readFileSync, realpathSync } from "node:fs";
import { dirname, isAbsolute, join, resolve, sep } from "node:path";

export type Block = { block: true; reason: string };

export const REASON = {
  tool: "guard: tool not allowed",
  command: "guard: command not allowed",
  path: "guard: path not allowed",
  error: "guard: error",
} as const;

const block = (reason: string): Block => ({ block: true, reason });

/** What allow.txt permits. */
export type Allow = {
  /** Command prefixes, as words: ["git", "status"] allows `git status --short`. */
  commands: readonly (readonly string[])[];
  /** Real paths of folders whose files Pi may read, write and edit. */
  folders: readonly string[];
};

const MAX_COMMAND_BYTES = 4096;
const MAX_PATH_BYTES = 4096;
const MAX_ALLOW_BYTES = 64 * 1024;

// Shell metacharacters (; | & $ ` < > ( ) { } \ * ? [ ] ~ ! #), all ASCII
// control characters (newline, CR, tab, NUL, ESC, ...) and DEL. What is left
// is plain words, spaces and quotes, so the words the guard checks are the
// words bash runs.
const FORBIDDEN_COMMAND = /[;|&$`<>(){}\\*?[\]~!#\u0000-\u001f\u007f]/;

// Pi rewrites some paths before use (a leading "@", "~", file: URLs, unicode
// spaces). Accepting only this plain ASCII set makes the path the guard
// checks the path Pi opens.
const SAFE_PATH = /^[A-Za-z0-9._/-]+$/;

/**
 * Paths no call may touch, even inside an allowed folder: /proc (it shows
 * other processes' environment, kei-proxy's included) and kei-proxy's state
 * folder in the sandbox. A command naming one is refused too.
 */
export const DENIED_PREFIXES: readonly string[] = ["/proc", "/sandbox/kei"];

const underDenied = (p: string) => DENIED_PREFIXES.some((d) => p === d || p.startsWith(d + sep));
const under = (target: string, dir: string) => target === dir || target.startsWith(dir + sep);

/**
 * Parse allow.txt. One rule per line; blank lines and lines starting with #
 * are skipped:
 *   command <word> [<word>...]   a command prefix Pi's bash may run
 *   folder <absolute path>       a folder Pi may read and write in
 * Throws on anything else, so a broken file blocks every call.
 */
export function parseAllow(text: string): Allow {
  const commands: string[][] = [];
  const folders: string[] = [];
  for (const raw of text.split("\n")) {
    const line = raw.trim();
    if (line === "" || line.startsWith("#")) continue;
    const [kind, ...rest] = line.split(/\s+/);
    if (kind === "command") {
      if (rest.length === 0 || rest.some((w) => !/^[A-Za-z0-9._/:=@+,-]+$/.test(w))) throw new Error("bad command rule");
      commands.push(rest);
    } else if (kind === "folder") {
      if (rest.length !== 1 || !isAbsolute(rest[0]) || !SAFE_PATH.test(rest[0])) throw new Error("bad folder rule");
      const real = realpathSync(rest[0]);
      if (real === "/" || underDenied(real)) throw new Error("folder not allowed");
      folders.push(real);
    } else {
      throw new Error("unknown rule");
    }
  }
  return { commands, folders };
}

/** Read and parse the allow file at path. */
export function loadAllow(path: string): Allow {
  const data = readFileSync(path);
  if (data.length > MAX_ALLOW_BYTES) throw new Error("allow file too large");
  return parseAllow(data.toString("utf8"));
}

/**
 * Decide one tool call. undefined lets the call through to the next extension
 * (kei-lime-pi); otherwise a block with a fixed reason. cwd is where Pi
 * resolves relative paths.
 */
export function decide(call: { tool: string; input: Record<string, unknown> }, allow: Allow, cwd: string): Block | undefined {
  switch (call.tool) {
    case "bash":
      return commandAllowed(call.input.command, allow) ? undefined : block(REASON.command);
    case "read":
    case "write":
    case "edit":
      return pathAllowed(call.input.path, allow, cwd) ? undefined : block(REASON.path);
    default:
      return block(REASON.tool);
  }
}

function commandAllowed(command: unknown, allow: Allow): boolean {
  if (typeof command !== "string" || Buffer.byteLength(command, "utf8") > MAX_COMMAND_BYTES) return false;
  if (FORBIDDEN_COMMAND.test(command)) return false;
  if (DENIED_PREFIXES.some((d) => command.includes(d))) return false;
  const argv = words(command);
  if (argv === undefined || argv.length === 0) return false;
  return allow.commands.some((prefix) => prefix.length <= argv.length && prefix.every((w, i) => argv[i] === w));
}

/**
 * The shell words of a command that passed FORBIDDEN_COMMAND: inside "..."
 * nothing is special, and '...' is literal. Words split on spaces outside
 * quotes. undefined for an unterminated quote.
 */
export function words(command: string): string[] | undefined {
  const out: string[] = [];
  let cur = "";
  let inWord = false;
  let quote: string | undefined;
  for (const ch of command) {
    if (quote) {
      if (ch === quote) quote = undefined;
      else cur += ch;
    } else if (ch === "'" || ch === '"') {
      quote = ch;
      inWord = true;
    } else if (ch === " ") {
      if (inWord) out.push(cur);
      cur = "";
      inWord = false;
    } else {
      cur += ch;
      inWord = true;
    }
  }
  if (quote) return undefined;
  if (inWord) out.push(cur);
  return out;
}

/** Whether p, after symlinks, is strictly inside an allowed folder. */
function pathAllowed(p: unknown, allow: Allow, cwd: string): boolean {
  if (typeof p !== "string" || !SAFE_PATH.test(p) || p.length > MAX_PATH_BYTES || !isAbsolute(cwd)) return false;
  try {
    const abs = resolve(cwd, p);
    const target = canonical(abs);
    if (underDenied(abs) || underDenied(target)) return false;
    return allow.folders.some((f) => under(target, f) && target !== f);
  } catch {
    return false;
  }
}

/**
 * Real path of abs. An existing entry (a symlink included, dangling or not) is
 * realpath'd, so a dangling link throws. For a missing entry the nearest
 * existing ancestor is realpath'd and the missing tail appended.
 */
function canonical(abs: string): string {
  const tail: string[] = [];
  let cur = abs;
  for (;;) {
    let exists = true;
    try {
      lstatSync(cur);
    } catch (err) {
      if ((err as NodeJS.ErrnoException).code !== "ENOENT") throw err;
      exists = false;
    }
    if (exists) return tail.length === 0 ? realpathSync(cur) : join(realpathSync(cur), ...tail.reverse());
    const parent = dirname(cur);
    if (parent === cur) throw new Error("no existing ancestor");
    tail.push(cur.slice(parent.length).replace(/^\/+/, ""));
    cur = parent;
  }
}
