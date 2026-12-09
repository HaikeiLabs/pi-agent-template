import { strict as assert } from "node:assert";
import { mkdirSync, mkdtempSync, readFileSync, realpathSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { createToolCallHandler } from "./guard.ts";
import { DENIED_PREFIXES, REASON, decide, parseAllow, words } from "./rules.ts";

const BLOCK = (reason: string) => ({ block: true, reason });

function fixture() {
  const root = realpathSync(mkdtempSync(join(tmpdir(), "strict-guard-")));
  const work = join(root, "work");
  mkdirSync(join(work, "src"), { recursive: true });
  mkdirSync(join(root, "secret"));
  writeFileSync(join(work, "src", "a.txt"), "a");
  writeFileSync(join(root, "secret", "key"), "k");
  const allow = parseAllow(`# test\ncommand ls\ncommand git status\n\nfolder ${work}\n`);
  return { root, work, allow };
}

const bash = (command: string) => ({ tool: "bash", input: { command } });
const file = (tool: string, path: string) => ({ tool, input: { path } });

test("named command prefixes run; anything else is blocked", () => {
  const { work, allow } = fixture();
  for (const c of ["ls", "ls -la src", "git status", "git status --short", "git  status", "'git' status"]) {
    assert.equal(decide(bash(c), allow, work), undefined, c);
  }
  for (const c of ["git push", "git", "lsof", "cat src/a.txt", "rm -rf src", "gitstatus", ""]) {
    assert.deepEqual(decide(bash(c), allow, work), BLOCK(REASON.command), c);
  }
});

test("shell metacharacters are blocked, so a named command cannot carry another", () => {
  const { work, allow } = fixture();
  for (const c of [
    "ls; rm -rf /", "ls && curl x", "ls | sh", "ls `id`", "ls $(id)", "ls $HOME", "ls > f", "ls < f",
    "ls *", "ls ~", "ls src\nrm x", "ls\trm", "ls 'unterminated", "ls # comment", "ls \\x", "ls {a,b}",
  ]) {
    assert.deepEqual(decide(bash(c), allow, work), BLOCK(REASON.command), JSON.stringify(c));
  }
});

test("a command naming a denied path is blocked", () => {
  const { work, allow } = fixture();
  assert.deepEqual([...DENIED_PREFIXES], ["/proc", "/sandbox/kei"]);
  for (const c of ["ls /proc/1", "ls /sandbox/kei"]) assert.deepEqual(decide(bash(c), allow, work), BLOCK(REASON.command), c);
});

test("files only inside the named folders, also after symlinks", () => {
  const { root, work, allow } = fixture();
  for (const t of ["read", "write", "edit"]) {
    assert.equal(decide(file(t, "src/a.txt"), allow, work), undefined, t);
    assert.equal(decide(file(t, join(work, "new", "b.txt")), allow, work), undefined, t);
    for (const p of ["../secret/key", join(root, "secret", "key"), "/etc/passwd", work, "/proc/self/environ", "~/x", "@src/a.txt", "src/a b"]) {
      assert.deepEqual(decide(file(t, p), allow, work), BLOCK(REASON.path), `${t} ${p}`);
    }
  }
  symlinkSync(join(root, "secret"), join(work, "link"));
  assert.deepEqual(decide(file("read", "link/key"), allow, work), BLOCK(REASON.path));
  symlinkSync(join(root, "missing"), join(work, "dangling"));
  assert.deepEqual(decide(file("write", "dangling"), allow, work), BLOCK(REASON.path));
});

test("other tools are blocked", () => {
  const { work, allow } = fixture();
  for (const t of ["grep", "find", "ls", "mcp__x__y", "web_search"]) {
    assert.deepEqual(decide({ tool: t, input: {} }, allow, work), BLOCK(REASON.tool), t);
  }
});

test("allow.txt rules are strict", () => {
  const { root } = fixture();
  for (const bad of ["command", "command git;rm", "folder relative/dir", "folder /", `folder ${root} extra`, "allow ls", "folder /proc"]) {
    assert.throws(() => parseAllow(bad), bad);
  }
  assert.deepEqual(parseAllow("# only comments\n\n"), { commands: [], folders: [] });
});

test("a missing or broken allow file blocks every call", () => {
  const { root, work } = fixture();
  for (const path of [join(root, "nope.txt"), (writeFileSync(join(root, "bad.txt"), "allow everything\n"), join(root, "bad.txt"))]) {
    const handler = createToolCallHandler(path);
    assert.deepEqual(handler({ toolName: "bash", input: { command: "ls" } }, { cwd: work }), BLOCK(REASON.error));
    assert.deepEqual(handler({ toolName: "read", input: { path: "src/a.txt" } }, { cwd: work }), BLOCK(REASON.error));
  }
  const good = join(root, "good.txt");
  writeFileSync(good, `command ls\nfolder ${work}\n`);
  const handler = createToolCallHandler(good);
  assert.equal(handler({ toolName: "bash", input: { command: "ls" } }, { cwd: work }), undefined);
  assert.deepEqual(handler({ toolName: "bash", input: null }, { cwd: work }), BLOCK(REASON.error));
});

test("the shipped allow.txt parses", () => {
  const { work } = fixture();
  const shipped = readFileSync(new URL("./allow.txt", import.meta.url), "utf8").replace("folder /sandbox/work", `folder ${work}`);
  const allow = parseAllow(shipped);
  assert.ok(allow.commands.some((c) => c.join(" ") === "git status"));
  assert.deepEqual(allow.folders, [work]);
});

test("words splits like bash for plain words and quotes", () => {
  assert.deepEqual(words(`git log "a b" 'c d'`), ["git", "log", "a b", "c d"]);
  assert.equal(words(`ls "x`), undefined);
});
