# Pi agent template

Pi, the coding agent, in an OpenShell sandbox, with its tool calls checked by
Kei through kei-lime-pi and its model taken from a Kei model profile.

## Start

You need `kei`, `openshell`, `podman` and `jq`, an OpenShell gateway, and a
Kei workspace with a model profile of auth type `none`
(`docs/model-provider.md`).

```sh
git clone <this repo> my-agent && cd my-agent
./setup.sh
```

It logs you in to Kei, builds the image, creates a Kei runtime installation,
hands its credential to OpenShell, and creates the sandbox. It finishes by
checking that Pi answers a prompt and that a request to another host is
blocked.

## What the image holds

`images/agent/Containerfile` builds one image with Pi, kei-proxy and
kei-lime-pi, each pinned to a version and checksum. `start-pi`, the image's
start script, starts kei-proxy and then runs Pi with kei-lime-pi as its only
extension. You do not install either one yourself.

### Pull the published image

`./setup.sh` builds the image locally. Each release also publishes it, for
linux/amd64 and linux/arm64, to `public.ecr.aws/o1a1k4g0/pi-agent`. Pull it
by the digest in `IMAGE_DIGEST.txt` on the GitHub release, not by tag:

```sh
docker pull public.ecr.aws/o1a1k4g0/pi-agent@sha256:<digest>
```

To mirror it into Azure Container Registry:

```sh
az acr import --name <registry> \
  --source public.ecr.aws/o1a1k4g0/pi-agent@sha256:<digest> \
  --image pi-agent:<version>
```

## Talk to Pi

```sh
openshell sandbox exec pi-agent --tty -- start-pi
openshell sandbox exec pi-agent --no-tty -- start-pi -p "a question"
```

Pi works in `/sandbox/work`. Your agent's instructions go in `AGENTS.md`
and `skill/SKILL.md`. They are built into the image, so after a change
rebuild and recreate the sandbox:

```sh
openshell sandbox delete pi-agent && ./setup.sh
```

## Add policies

Kei blocks a call only when a policy denies it; calls no policy names run.
The sandbox is the real boundary. Read `docs/security.md` before adding
policies. To block everything you did not name, see
`examples/strict-guard/`.

## Remove

```sh
./setup.sh remove
```
