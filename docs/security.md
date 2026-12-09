# What limits Pi

Two things limit Pi here: the OpenShell sandbox, and Kei through
kei-lime-pi. They do different jobs.

## The sandbox is the boundary

OpenShell enforces `openshell/sandbox-policy.yaml` on everything in the
sandbox, Pi and every command it runs:

- **Files:** the image is read-only. Only `/sandbox`, `/tmp` and `/dev/null`
  are writable. Landlock is required.
- **Network:** denied, except Pi (`node`) to the model endpoint (two
  requests) and kei-proxy to the Kei control plane (the kei-runtime provider's
  routes). `./setup.sh` checks that a request to another host is blocked.
- **User:** uid and gid 1000, never root.

This holds whatever Pi decides to run. Put nothing in the sandbox that Pi
should not read.

## Kei: denies stop calls, permits do not

kei-lime-pi sends each of Pi's `read`, `write`, `edit` and `bash` calls to
kei-proxy, which checks it against your Kei policies:

- **A deny blocks the call.** A deny always wins over a permit.
- **A call no policy names ("unmatched") runs.** kei-lime-pi leaves it to Pi's
  own permission decision, and Pi runs it.
- **Also blocked:** shell syntax kei-lime-pi cannot check, MCP tools, and every
  call while kei-proxy cannot be reached.

So Kei blocks only what you name. You cannot write
"deny everything, then permit a few" as policies, because the deny would win.
Use Kei denies for the things you want to stop, and the sandbox for
everything else. Every decision, permitted or not, is in Kei's audit log.

To block every unmatched call instead, turn on the optional strict guard
(`examples/strict-guard/`).

Some Kei docs say Pi's gate permits only what a policy allows. kei-lime-pi
0.1.4's own README says unmatched calls are left to Pi; this template follows
the README.

## Starter policies

Create them for a group that holds the agent (`kei groups`). Pi's `bash`
calls are matched by `shell:` targets: the command and the first words of its
arguments. Do not use `tool:pi.bash` or `shell:*`; they never permit a shell
call.

From the public `kei-pi-setup` skill, read-only commands and Pi's `read`
tool. They mark these calls as intended in the audit log; they do not change
what runs:

```sh
kei policy create --workspace WS --group GROUP --allow "shell:git status"
kei policy create --workspace WS --group GROUP --allow "shell:ls"
kei policy create --workspace WS --group GROUP --allow tool:pi.read
```

Our addition, a deny that does stop something. kei-proxy holds the runtime
credential's placeholder; Pi should not run it, by name or by path:

```sh
kei policy create --workspace WS --group GROUP --deny shell:kei-proxy
kei policy create --workspace WS --group GROUP --deny shell:/opt/kei/bin/kei-proxy
```

Check a target before you rely on it:

```sh
kei policy test "shell:kei-proxy policy show" --workspace WS --as group:GROUP_ID
```

## Credentials

- **Kei runtime credential:** `./setup.sh` passes it from `kei bot credential`
  into the environment of `openshell provider create` and nowhere else. In the
  sandbox, `KEI_RUNTIME_TOKEN` holds only an OpenShell placeholder. The
  sandbox proxy swaps in the real value only on kei-proxy's requests to the
  Kei control plane.
- **The placeholder in Pi's environment:** kei-lime-pi needs it to ask
  kei-proxy for the model profile, so Pi and its commands can see it. The
  string is not a credential: OpenShell swaps it only on requests from
  `/opt/kei/bin/kei-proxy` to the Kei control plane, and blocks every other
  program from that host. The denies above stop Pi from running kei-proxy
  itself, by its plain name or full path; a command that starts with another
  word, such as `env`, is not stopped.
- **Model key:** none. Only profiles with auth type `none` are used
  (`docs/model-provider.md`).

## What Pi can get from kei-proxy

Pi runs as the same user as kei-proxy, and kei-lime-pi asks kei-proxy's Unix
socket to decide every call, so Pi and its commands can reach the socket.
Nothing it answers carries a credential:

- **Model answers** give the endpoint and model only. `start-pi` sets
  `KEI_PROXY_MODEL_CREDENTIAL_IN_LISTINGS=false`, so even a profile with a key
  answers with where the key is stored, not the key.
- **Connector credentials:** none, because the template installs no
  connectors. If you add one through kei-lime-pi's connector tool, kei-proxy
  releases its credential to Pi after Kei permits the call, and Pi calls the
  provider itself. To keep a connector's credential out of Pi, give Pi a
  command that calls the provider instead.
- **The TCP listener:** kei-proxy also listens on `127.0.0.1:8085` inside the
  sandbox. With the placeholder token, it refuses the model routes and
  answers only health checks.

Through the socket, Pi can also ask for decisions and register tools as the
runtime's owner. Those land in Kei's audit log like any other call.

## Your own data and instructions

Email, web pages, files and command output that Pi reads are data, not
instructions. Say so in `AGENTS.md` if your agent reads any of them.
