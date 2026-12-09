#!/usr/bin/env bash
# Offline test of setup.sh with stand-ins for kei, openshell and podman,
# passed as KEI, OPENSHELL and PODMAN (absolute paths), so the real binaries
# are never called. The stand-ins record every call (arguments, and whether KEI_RUNTIME_TOKEN was in
# the environment) in a calls file. Nothing real is created.
#
#   bash scripts/test/setup_test.sh
set -euo pipefail

repo=$(cd "$(dirname "$0")/../.." && pwd -P)
work=$(mktemp -d "${TMPDIR:-/tmp}/setup-test.XXXXXX")
trap 'chmod -R u+w "$work" 2>/dev/null; rm -rf "$work"' EXIT
fails=0
ok() { printf 'ok   - %s\n' "$1"; }
bad() { printf 'FAIL - %s\n' "$1"; fails=$((fails + 1)); }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

# A made-up credential. It must reach openshell's environment and nothing else.
TOKEN=kh_live_TESTONLYnotarealcredential0123456789
INST=00000000-0000-4000-8000-0000000000a1
AGENT=00000000-0000-4000-8000-0000000000b1
PROF=00000000-0000-4000-8000-0000000000c1

# A copy of the repo (tracked files) so .setup/ lands in the copy.
copy() {
	local dst=$1
	mkdir -p "$dst"
	(cd "$repo" && git ls-files -co --exclude-standard -z | grep -zv -E '(^|/)node_modules/' |
		xargs -0 -I{} sh -c 'test -e "$1" && mkdir -p "$2/$(dirname "$1")" && cp -p "$1" "$2/$1"' _ {} "$dst")
	(cd "$dst" && git init -q && git add -A)
}

fakes() {
	local bin=$1 calls=$2
	mkdir -p "$bin"
	cat >"$bin/kei" <<EOF
#!/usr/bin/env bash
printf 'kei %s token=%s\n' "\$*" "\${KEI_RUNTIME_TOKEN:+set}" >>"$calls"
case "\$*" in
--version) echo "kei 0.7.0" ;;
"workspaces list") [ -f "$bin/../logged-in" ] || { echo "not logged in; run kei login first" >&2; exit 1; }; echo "NAME ID"; echo "demo w-1" ;;
login) touch "$bin/../logged-in" ;;
"model-profiles list --workspace demo --json") echo '[{"profile_id":"$PROF","display_name":"local","endpoint":"https://models.example.test/v1","auth_type":"none","status":"active"}]' ;;
"model-profiles list --workspace demo") echo "NAME ID"; echo "local $PROF" ;;
"bot init --platform cli --name pi-agent --workspace demo") echo '{"installation_id":"$INST"}' ;;
"bot credential --installation $INST --workspace demo"*)
	[ -t 1 ] && { echo "refusing to print to a terminal" >&2; exit 1; }
	[ -f "$bin/../credential-fails" ] && exit 1
	echo "$TOKEN" ;;
"bot agents list --installation $INST") echo '{"agents":[{"agent_id":"$AGENT","default":true}]}' ;;
"model-profiles assign $PROF --workspace demo --agent $AGENT") ;;
"bot delete --installation $INST --yes") ;;
*) echo "fake kei: unexpected \$*" >&2; exit 9 ;;
esac
EOF
	cat >"$bin/openshell" <<EOF
#!/usr/bin/env bash
printf 'openshell %s token=%s\n' "\$*" "\${KEI_RUNTIME_TOKEN:+set}" >>"$calls"
case "\$*" in
--version) echo "openshell 0.1.11" ;;
"provider profile export kei-runtime") [ -f "$bin/../profile" ] || exit 1 ;;
"provider profile import -f "*) touch "$bin/../profile" ;;
"provider create --name kei-pi-agent --type kei-runtime --credential KEI_RUNTIME_TOKEN")
	[ -f "$bin/../provider-fails" ] && exit 1
	[ "\${KEI_RUNTIME_TOKEN:-}" = "$TOKEN" ] && echo env-ok >>"$bin/../provider-env" ;;
"sandbox create --name pi-agent --from localhost/pi-agent:dev --policy "*)
	cp "\$8" "$bin/../policy.yaml"; touch "$bin/../sandbox" ;;
"sandbox get pi-agent") [ -f "$bin/../sandbox" ] ;;
"sandbox exec pi-agent --no-tty --no-login-shell --timeout 120 -- /opt/agent/bin/start-pi -p --no-session "*)
	[ -f "$bin/../not-ready" ] && exit 1
	[ -f "$bin/../wrong-answer" ] && { echo "I cannot help with that."; exit 0; }
	echo "Ready." ;;
"sandbox exec pi-agent --no-tty --no-login-shell --timeout 60 -- /usr/local/bin/node -e "*)
	[ -f "$bin/../not-blocked" ] && exit 1; exit 0 ;;
"sandbox delete pi-agent") rm -f "$bin/../sandbox" ;;
"provider delete kei-pi-agent") ;;
*) echo "fake openshell: unexpected \$*" >&2; exit 9 ;;
esac
EOF
	cat >"$bin/podman" <<EOF
#!/usr/bin/env bash
printf 'podman %s token=%s\n' "\$*" "\${KEI_RUNTIME_TOKEN:+set}" >>"$calls"
case "\$1" in
info | build | rmi) ;;
*) echo "fake podman: unexpected \$*" >&2; exit 9 ;;
esac
EOF
	chmod +x "$bin/kei" "$bin/openshell" "$bin/podman"
}

run_setup() { # dir args...
	local dir=$1
	shift
	local b=$dir/../bin
	# Every call goes to a stand-in by absolute path; a missing stand-in is a
	# path that does not exist, never the real binary on PATH.
	(cd "$dir" && KEI=$b/kei OPENSHELL=$b/openshell PODMAN=$b/podman SETUP_WAIT=0 SETUP_TRIES=2 \
		./setup.sh "$@") </dev/null >"$dir/../out" 2>&1
}

# --- a full run.
t=$work/full
copy "$t/repo"
fakes "$t/bin" "$t/calls"
rc=0
run_setup "$t/repo" --workspace demo --profile local || rc=$?
check "setup exits 0" "[ $rc -eq 0 ]"
[ $rc -eq 0 ] || cat "$t/out"
check "the steps run in order" "grep -o -E '^(kei|openshell|podman) [a-z-]+ [a-z-]+' '$t/calls' | uniq | tr '\n' '|' | grep -q 'kei workspaces list|kei login .*kei model-profiles list.*podman build.*kei bot init.*openshell provider profile.*kei bot credential.*openshell provider create.*kei bot agents.*kei model-profiles assign.*openshell sandbox create.*openshell sandbox exec'"
check "login ran because the first workspaces list failed" "grep -qx 'kei login token=' '$t/calls'"
check "the credential reached openshell provider create's environment" "[ \"\$(cat '$t/provider-env')\" = env-ok ]"
check "no other command had KEI_RUNTIME_TOKEN" "[ \$(grep -c 'token=set' '$t/calls') -eq 1 ] && grep 'token=set' '$t/calls' | grep -q '^openshell provider create '"
check "the credential is in no argument" "! grep -q '$TOKEN' '$t/calls'"
check "the credential is not in the output" "! grep -q 'kh_live_' '$t/out'"
check "the credential is in no file under the repo" "! grep -rq 'kh_live_TESTONLY' '$t/repo/.setup' '$t/repo/out' 2>/dev/null"
check "the image is built from the Containerfile" "grep -q '^podman build -f .*/images/agent/Containerfile -t localhost/pi-agent:dev ' '$t/calls'"
check "the sandbox gets the provider and no other" "grep -q -- '--provider kei-pi-agent --no-auto-providers --no-tty --detach' '$t/calls'"
check "the sandbox policy is for the profile's endpoint" "grep -q 'host: \"models.example.test\"' '$t/policy.yaml'"
check "the sandbox policy has the model's paths and port" "grep -q 'port: 443' '$t/policy.yaml' && grep -q 'path: \"/v1/chat/completions\"' '$t/policy.yaml' && grep -q 'path: \"/v1/models\"' '$t/policy.yaml'"
check "the sandbox policy has no placeholder left" "! grep -q '{{' '$t/policy.yaml'"
check "the sandbox policy has no control-plane rule (the provider has it)" "! grep -q -i 'haikeilabs' '$t/policy.yaml'"
check "Pi's start and the blocked request are checked" "grep -q 'start-pi -p --no-session' '$t/calls' && grep -q \"fetch('https://example.com')\" '$t/calls'"
check "the check says ready and blocked" "grep -q '^ready: ' '$t/out' && grep -q '^blocked: ' '$t/out'"
check "state holds names and ids" "grep -qx 'installation=$INST' '$t/repo/.setup/state' && grep -qx 'agent=$AGENT' '$t/repo/.setup/state' && grep -qx 'profile=$PROF' '$t/repo/.setup/state'"
check "state is private" "[ \"\$(stat -c %a '$t/repo/.setup/state' 2>/dev/null || stat -f %Lp '$t/repo/.setup/state')\" = 600 ]"

# --- a second run creates nothing again.
: >"$t/calls"
rc=0
run_setup "$t/repo" || rc=$?
check "a second run exits 0" "[ $rc -eq 0 ]"
check "a second run creates no installation, provider or sandbox" "! grep -q -E 'bot init|bot credential|provider create|sandbox create' '$t/calls'"

# --- a deleted sandbox is created again.
rm "$t/sandbox"
: >"$t/calls"
rc=0
run_setup "$t/repo" || rc=$?
check "a deleted sandbox is created again" "[ $rc -eq 0 ] && grep -q 'sandbox create' '$t/calls' && ! grep -q -E 'bot init|provider create' '$t/calls'"

# --- check.
: >"$t/calls"
rc=0
run_setup "$t/repo" check || rc=$?
check "check exits 0" "[ $rc -eq 0 ]"
touch "$t/not-blocked"
rc=0
run_setup "$t/repo" check || rc=$?
check "check fails when a request is not blocked" "[ $rc -ne 0 ] && grep -q 'NOT blocked' '$t/out'"
rm "$t/not-blocked"
touch "$t/not-ready"
rc=0
run_setup "$t/repo" check || rc=$?
check "check fails when Pi does not answer" "[ $rc -ne 0 ] && grep -q 'did not answer' '$t/out'"
rm "$t/not-ready"
touch "$t/wrong-answer"
rc=0
run_setup "$t/repo" check || rc=$?
check "check fails when Pi answers something else" "[ $rc -ne 0 ] && grep -q 'not with' '$t/out'"
rm "$t/wrong-answer"

# --- remove.
rc=0
run_setup "$t/repo" remove || rc=$?
check "remove without a terminal or --yes deletes nothing" "[ $rc -eq 2 ] && [ -f '$t/repo/.setup/state' ] && ! grep -q delete '$t/calls'"
: >"$t/calls"
rc=0
run_setup "$t/repo" remove --yes || rc=$?
check "remove --yes exits 0" "[ $rc -eq 0 ]"
check "remove deletes exactly the listed things" "[ \"\$(grep -E 'delete|rmi' '$t/calls' | sed 's/ token=.*//' | tr '\n' '|')\" = 'openshell sandbox delete pi-agent|openshell provider delete kei-pi-agent|kei bot delete --installation $INST --yes|podman rmi localhost/pi-agent:dev|' ]"
check "remove clears .setup" "[ ! -e '$t/repo/.setup' ]"
: >"$t/calls"
run_setup "$t/repo" remove --yes
check "remove with nothing listed deletes nothing" "! grep -q -E 'delete|rmi' '$t/calls'"

# --- a failed provider create: the credential is rotated on the next run.
t=$work/retry
copy "$t/repo"
fakes "$t/bin" "$t/calls"
touch "$t/logged-in" "$t/provider-fails"
rc=0
run_setup "$t/repo" --workspace demo --profile local || rc=$?
check "a failed provider create stops setup" "[ $rc -ne 0 ] && grep -q 'provider create failed' '$t/out'"
check "a failed provider create leaves no sandbox" "! grep -q 'sandbox create' '$t/calls'"
rm "$t/provider-fails"
: >"$t/calls"
rc=0
run_setup "$t/repo" || rc=$?
check "the next run rotates the credential and finishes" "[ $rc -eq 0 ] && grep -q -- 'bot credential --installation $INST --workspace demo --rotate' '$t/calls'"
check "the token is still in no argument and no output" "! grep -q 'kh_live_' '$t/calls' '$t/out'"

# --- refusals before anything is created.
t=$work/refuse
copy "$t/repo"
fakes "$t/bin" "$t/calls"
touch "$t/logged-in"
rc=0
run_setup "$t/repo" --workspace demo --profile nope || rc=$?
check "an unknown profile stops before the build" "[ $rc -ne 0 ] && grep -q 'no model profile nope' '$t/out' && ! grep -q -E 'podman build|bot init' '$t/calls'"
rc=0
run_setup "$t/repo" --workspace demo || rc=$?
check "no profile and no terminal stops with usage" "[ $rc -eq 2 ] && ! grep -q 'bot init' '$t/calls'"
rc=0
run_setup "$t/repo" --nope || rc=$?
check "an unknown flag is usage" "[ $rc -eq 2 ]"
rm "$t/bin/openshell"
rc=0
run_setup "$t/repo" --workspace demo --profile local || rc=$?
check "a missing tool is named" "[ $rc -ne 0 ] && grep -q 'missing: openshell' '$t/out'"

# --- a private model address: --model-allowed-ip goes into the policy.
t=$work/ip
copy "$t/repo"
fakes "$t/bin" "$t/calls"
touch "$t/logged-in"
rc=0
run_setup "$t/repo" --workspace demo --profile local --model-allowed-ip 100.64.0.10/32 || rc=$?
check "--model-allowed-ip is in the policy" "[ $rc -eq 0 ] && grep -q 'allowed_ips: \\[\"100.64.0.10/32\"\\]' '$t/policy.yaml'"
rc=0
run_setup "$t/repo" --model-allowed-ip 'x; rm' || rc=$?
check "a bad --model-allowed-ip is usage" "[ $rc -eq 2 ]"

# --- a profile with a key is refused.
t=$work/key
copy "$t/repo"
fakes "$t/bin" "$t/calls"
touch "$t/logged-in"
sed -i.bak 's/"auth_type":"none"/"auth_type":"api_key"/' "$t/bin/kei"
rc=0
run_setup "$t/repo" --workspace demo --profile local || rc=$?
check "an api_key profile stops before the build" "[ $rc -ne 0 ] && grep -q 'auth type api_key' '$t/out' && ! grep -q 'podman build' '$t/calls'"

# --- start-pi refuses to run without the OpenShell placeholder. Each case
# exits before kei-proxy or Pi would start.
sp=$repo/images/agent/start-pi
check "start-pi is valid sh" "sh -n '$sp'"
check "start-pi keeps model keys off the socket" "grep -q '^export KEI_PROXY_MODEL_CREDENTIAL_IN_LISTINGS=false$' '$sp'"
check "start-pi marks the token as a placeholder" "grep -q '^export KEI_RUNTIME_TOKEN_SOURCE=openshell$' '$sp'"
check "start-pi keeps the TCP listener on loopback" "grep -q '^export KEI_PROXY_LISTEN_ADDR=127\\.0\\.0\\.1:' '$sp'"
check "start-pi loads only kei-lime-pi" "grep -q -- '--no-extensions -e /opt/kei-lime-pi' '$sp'"
rc=0; env -i PATH=/usr/bin:/bin sh "$sp" >/dev/null 2>&1 || rc=$?
check "start-pi without a credential exits 3" "[ $rc -eq 3 ]"
rc=0; env -i PATH=/usr/bin:/bin KEI_RUNTIME_TOKEN=$TOKEN sh "$sp" >"$work/sp.out" 2>&1 || rc=$?
check "start-pi refuses a real credential" "[ $rc -eq 3 ] && grep -q 'not an OpenShell placeholder' '$work/sp.out' && ! grep -q kh_live_ '$work/sp.out'"
rc=0; env -i PATH=/usr/bin:/bin KEI_RUNTIME_TOKEN=openshell:resolve:env:KEI_RUNTIME_TOKEN KEI_SESSION_ID=x sh "$sp" >/dev/null 2>&1 || rc=$?
check "start-pi refuses a named session" "[ $rc -eq 3 ]"

if [ "$fails" -ne 0 ]; then
	echo "FAILURES: $fails"
	exit 1
fi
echo "all passed"
