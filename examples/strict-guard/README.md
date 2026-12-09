# Strict guard (optional)

A Pi extension that blocks every tool call you did not name. It is not
loaded unless you turn it on.

## What it adds

Without it, kei-lime-pi lets Pi run any call that no Kei policy names
(`docs/security.md`). With it, before kei-lime-pi sees a call:

- **bash** runs only a command that starts with a prefix in `allow.txt`
  (`command git status` allows `git status --short`, not `git push`). Shell
  metacharacters are refused: `; | & $ \` < > ( ) { } \ * ? [ ] ~ ! #`, and
  control characters such as newline and tab. So an allowed command cannot
  carry another one.
- **read, write, edit** work only on files inside a `folder` in `allow.txt`,
  after symlinks are followed. `/proc` and `/sandbox/kei` are always refused.
- **Every other tool** is blocked.
- If `allow.txt` is missing or broken, **every call** is blocked.

Calls it lets through still go to Kei, so Kei denies still apply.

A command's own arguments are not checked as paths: `command cat` lets Pi
read any file the sandbox allows. Name the narrowest commands you can.

## Turn it on

1. Edit `allow.txt`: one `command` line per command prefix, one `folder` line
   per folder (absolute path). Pi works in `/sandbox/work`.
2. In `images/agent/Containerfile`, uncomment the line under
   "The strict guard ... is off":

   ```dockerfile
   COPY examples/strict-guard/guard.ts examples/strict-guard/rules.ts examples/strict-guard/allow.txt /opt/agent/guard/
   ```

   `start-pi` loads `/opt/agent/guard/guard.ts` before kei-lime-pi when the
   file is there.
3. Rebuild and recreate the sandbox:

   ```sh
   openshell sandbox delete pi-agent && ./setup.sh
   ```

4. Check it: ask Pi to run a command that is not in `allow.txt`. Pi reports
   `guard: command not allowed`.

To turn it off, comment the line out again and repeat step 3.

## Test

```sh
npm ci && npm test && npx tsc --noEmit
```
