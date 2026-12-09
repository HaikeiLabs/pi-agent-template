#!/usr/bin/env bash
# Smoke-test a built agent image for one platform:
#
#   scripts/image-smoke.sh IMAGE PLATFORM      e.g. ... localhost:5000/pi-agent@sha256:... linux/arm64
#
# Checks that kei-proxy and Pi run, that the image runs as 1000:1000, and
# that Node's package managers are removed. A foreign platform runs under QEMU.
# DOCKER overrides the binary (podman works too).
set -euo pipefail

image=${1:?usage: image-smoke.sh IMAGE PLATFORM}
platform=${2:?usage: image-smoke.sh IMAGE PLATFORM}
docker=${DOCKER:-docker}

run() { "$docker" run --rm --platform "$platform" --entrypoint /bin/sh "$image" -c "$1"; }
fail() { echo "image-smoke: $platform: $1" >&2; exit 1; }

arch=$(run 'uname -m')
case "$platform:$arch" in
  linux/amd64:x86_64 | linux/arm64:aarch64) ;;
  *) fail "runs as $arch" ;;
esac
run '/opt/kei/bin/kei-proxy --version' | grep -q '^kei-proxy ' || fail "kei-proxy does not run"
run 'node /opt/pi/bin/pi --version' >/dev/null || fail "pi does not run"
[ "$(run 'id -u'):$(run 'id -g')" = "1000:1000" ] || fail "does not run as 1000:1000"
run 'for b in npm npx corepack yarn; do ! command -v "$b" >/dev/null || exit 1; done' \
  || fail "npm, npx, corepack or yarn is left in the image"
run 'test -x /opt/agent/bin/start-pi && test -f /opt/agent/AGENTS.md' || fail "start-pi or AGENTS.md missing"
echo "image-smoke: $platform ok ($arch)"
