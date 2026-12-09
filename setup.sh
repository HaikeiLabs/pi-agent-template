#!/usr/bin/env bash
# Set up Pi in an OpenShell sandbox, governed by Kei: the image, a Kei runtime
# installation, the OpenShell provider that holds its credential, the model
# profile, and the sandbox.
#
#   ./setup.sh [--workspace WS] [--profile PROFILE] [--model-allowed-ip CIDR]...
#   ./setup.sh check
#   ./setup.sh remove [--yes]
#
# Needs kei, openshell, podman and jq. KEI, OPENSHELL and PODMAN override the
# three binaries (the tests use stand-ins).
#
# Steps (a step already done is skipped; see .setup/state):
#   1. check the tools          5. Kei runtime installation (kei bot init)
#   2. kei login, if needed     6. credential into the OpenShell provider;
#   3. workspace and model         the model profile assigned to the agent
#      profile                  7. sandbox
#   4. build the image          8. check: Pi answers, a request is blocked
#
# The runtime credential goes from `kei bot credential` straight into the
# environment of `openshell provider create`: never into a file, an
# argument, a log or the terminal. .setup/state holds names and ids, no
# secret. `remove` deletes only what .setup/state lists, after asking.
set -euo pipefail
set +x

here=$(cd "$(dirname "$0")" && pwd -P)
state_dir=$here/.setup
state=$state_dir/state
wait_s=${SETUP_WAIT:-5}
tries=${SETUP_TRIES:-24}
name=pi-agent
image=localhost/pi-agent:dev

kei() { "${KEI:-kei}" "$@"; }
openshell() { "${OPENSHELL:-openshell}" "$@"; }
podman() { "${PODMAN:-podman}" "$@"; }

say() { printf '%s\n' "$*"; }
step() { printf '\n== %s\n' "$*"; }
die() { printf 'setup: %s\n' "$1" >&2; exit "${2:-1}"; }

# --- state: key=value lines, names and ids only.
get() { [ -f "$state" ] && sed -n "s/^$1=//p" "$state" | tail -1 || true; }
put() {
	mkdir -p "$state_dir"
	chmod 700 "$state_dir"
	local tmp=$state.tmp
	{ [ -f "$state" ] && grep -v "^$1=" "$state" || true; printf '%s=%s\n' "$1" "$2"; } >"$tmp"
	chmod 600 "$tmp"
	mv "$tmp" "$state"
}

ask() { # ask VAR "question"
	local reply
	[ -t 0 ] || die "$2: not given and no terminal to ask on (pass it as a flag)" 2
	read -r -p "$2 " reply
	printf -v "$1" '%s' "$reply"
}

uuid='^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'

# --- 1. tools.
check_tools() {
	step "1. tools"
	local missing=() t
	for t in "kei=${KEI:-kei}" "openshell=${OPENSHELL:-openshell}" "podman=${PODMAN:-podman}" jq=jq; do
		command -v "${t#*=}" >/dev/null 2>&1 || missing+=("${t%%=*}")
	done
	[ ${#missing[@]} -eq 0 ] || die "missing: ${missing[*]}"
	podman info >/dev/null 2>&1 || die "podman is not running (on macOS: podman machine start)"
	say "kei, openshell, podman and jq found"
}

# --- 2. kei login.
login() {
	step "2. kei login"
	if kei workspaces list >/dev/null 2>&1; then
		say "already logged in"
		return
	fi
	kei login
	kei workspaces list >/dev/null 2>&1 || die "kei login did not finish"
}

# --- 3. workspace and model profile.
choose() {
	step "3. workspace and model profile"
	local ws=${opt_workspace:-$(get workspace)} prof=${opt_profile:-$(get profile)} found
	if [ -z "$ws" ]; then
		kei workspaces list
		ask ws "Workspace (name or id):"
	fi
	[[ $ws =~ ^[A-Za-z0-9][A-Za-z0-9\ ._-]{0,99}$ ]] || die "bad workspace name" 2
	if [ -z "$prof" ]; then
		kei model-profiles list --workspace "$ws"
		ask prof "Model profile (name or id, auth type none):"
	fi
	# The listing is an array of profiles (or an object holding one).
	found=$(kei model-profiles list --workspace "$ws" --json | jq -c --arg p "$prof" '
		(if type == "array" then . else ([.. | arrays] | add // []) end)
		| map(select(type == "object" and (.profile_id == $p or .display_name == $p)))') ||
		die "cannot read the model profiles of $ws"
	case $(jq length <<<"$found") in
	1) ;;
	0) die "no model profile $prof in $ws" ;;
	*) die "more than one profile is called $prof; give its id" ;;
	esac
	local id endpoint auth status
	id=$(jq -r '.[0].profile_id // ""' <<<"$found")
	endpoint=$(jq -r '.[0].endpoint // ""' <<<"$found")
	auth=$(jq -r '.[0].auth_type // ""' <<<"$found")
	status=$(jq -r '.[0].status // "active"' <<<"$found")
	[[ $id =~ $uuid ]] || die "model profile $prof has no id"
	[ "$status" = active ] || die "model profile $prof is $status, not active"
	[ "$auth" = none ] || die "model profile $prof has auth type $auth; only none is used (docs/model-provider.md)"
	[[ $endpoint =~ ^https://[a-z0-9.-]+(:[0-9]{1,5})?(/[A-Za-z0-9._~/-]*)?$ ]] ||
		die "model profile $prof has an endpoint this template cannot use: https, a host, a path, nothing else"
	put workspace "$ws"
	put profile "$id"
	put model_endpoint "$endpoint"
	say "workspace $ws, profile $id ($endpoint)"
}

# --- 4. image.
build() {
	step "4. image"
	podman build -f "$here/images/agent/Containerfile" -t "$image" "$here" >/dev/null
	put image "$image"
	say "built $image"
}

# --- 5. Kei runtime installation.
installation() {
	step "5. Kei runtime installation"
	if [ -n "$(get installation)" ]; then
		say "have installation $(get installation)"
		return
	fi
	local id
	id=$(kei bot init --platform cli --name "$name" --workspace "$(get workspace)" | jq -r '.installation_id // ""') ||
		die "kei bot init failed"
	[[ $id =~ $uuid ]] || die "kei bot init returned no installation id"
	put installation "$id"
	say "created installation $id"
}

# --- 6. credential into the provider, then the model profile.
provider() {
	step "6. credential and model profile"
	local inst ws tok rc agent
	inst=$(get installation)
	ws=$(get workspace)
	if ! openshell provider profile export kei-runtime >/dev/null 2>&1; then
		openshell provider profile import -f "$here/openshell/providers/kei-runtime.yaml" >/dev/null ||
			die "cannot import the kei-runtime provider profile"
		say "imported provider profile kei-runtime"
	fi
	if [ -z "$(get provider)" ]; then
		# Issued once; after a failed provider create the next run rotates it.
		local rotate=()
		[ -z "$(get credential_issued)" ] || rotate=(--rotate)
		put credential_issued 1
		tok=$(kei bot credential --installation "$inst" --workspace "$ws" ${rotate[@]+"${rotate[@]}"} 2>/dev/null) || {
			tok=""
			die "kei bot credential failed"
		}
		if [[ ! $tok =~ ^kh_live_[A-Za-z0-9_-]+$ ]] || [ "${#tok}" -lt 20 ] || [ "${#tok}" -gt 4096 ]; then
			tok=""
			die "kei bot credential did not print one runtime credential"
		fi
		rc=0
		KEI_RUNTIME_TOKEN=$tok openshell provider create \
			--name "kei-$name" --type kei-runtime --credential KEI_RUNTIME_TOKEN >/dev/null || rc=$?
		tok=""
		[ "$rc" -eq 0 ] || die "openshell provider create failed (exit $rc); run ./setup.sh again"
		put provider "kei-$name"
		say "created provider kei-$name"
	fi
	if [ -z "$(get agent)" ]; then
		agent=$(kei bot agents list --installation "$inst" | jq -r '[.. | objects | .agent_id? | strings] | unique | if length == 1 then .[0] else "" end') ||
			die "cannot list the agents of installation $inst"
		[[ $agent =~ $uuid ]] || die "installation $inst does not have exactly one agent yet; run ./setup.sh again"
		put agent "$agent"
	fi
	kei model-profiles assign "$(get profile)" --workspace "$ws" --agent "$(get agent)" >/dev/null ||
		die "kei model-profiles assign failed"
	say "agent $(get agent) uses profile $(get profile)"
}

# Fill in the sandbox policy template for the model endpoint.
policy() {
	local ep=$1 out=$2 hostport base host port ips=""
	hostport=${ep#https://}
	hostport=${hostport%%/*}
	base=${ep#https://"$hostport"}
	base=${base%/}
	host=${hostport%%:*}
	port=443
	[ "$host" = "$hostport" ] || port=${hostport#*:}
	if [ ${#allowed_ips[@]} -gt 0 ]; then
		ips="allowed_ips: [$(printf '"%s", ' "${allowed_ips[@]}" | sed 's/, $//')]"
	fi
	sed -e "s|{{MODEL_HOST}}|$host|" -e "s|{{MODEL_PORT}}|$port|" -e "s|{{MODEL_BASE}}|$base|g" \
		-e "s|{{ALLOWED_IPS}}|$ips|" "$here/openshell/sandbox-policy.yaml" >"$out"
}

# --- 7. sandbox.
sandbox() {
	step "7. sandbox"
	local file rc=0
	if [ -n "$(get sandbox)" ] && openshell sandbox get "$(get sandbox)" >/dev/null 2>&1; then
		say "have sandbox $(get sandbox)"
		return
	fi
	file=$(mktemp "${TMPDIR:-/tmp}/sandbox-policy.XXXXXX")
	trap 'rm -f "$file"' RETURN
	policy "$(get model_endpoint)" "$file"
	openshell sandbox create --name "$name" --from "$(get image)" --policy "$file" \
		--provider "$(get provider)" --no-auto-providers --no-tty --detach >/dev/null || rc=$?
	[ "$rc" -eq 0 ] || die "openshell sandbox create failed (exit $rc)"
	put sandbox "$name"
	say "created sandbox $name"
}

# --- 8. check.
check() {
	step "8. check"
	local sb out n=0
	sb=$(get sandbox)
	[ -n "$sb" ] || die "no sandbox yet; run ./setup.sh"
	while :; do
		out=$(openshell sandbox exec "$sb" --no-tty --no-login-shell --timeout 120 -- \
			/opt/agent/bin/start-pi -p --no-session "Reply with the one word ready." 2>/dev/null) && break
		n=$((n + 1))
		[ "$n" -lt "$tries" ] || die "Pi did not answer in the sandbox (openshell sandbox get $sb)"
		sleep "$wait_s"
	done
	grep -qi 'ready' <<<"$out" || die "Pi answered, but not with \"ready\": ${out:0:200}"
	say "ready: Pi answered"
	# Node may reach only the model endpoint: any other host is blocked.
	if openshell sandbox exec "$sb" --no-tty --no-login-shell --timeout 60 -- \
		/usr/local/bin/node -e "fetch('https://example.com').then(()=>process.exit(1),()=>process.exit(0))" >/dev/null 2>&1; then
		say "blocked: a request to example.com was refused"
	else
		die "a request to example.com was NOT blocked; check the sandbox policy"
	fi
}

next_steps() {
	cat <<EOF

Done. Pi runs in sandbox $(get sandbox).

  Talk to Pi:          openshell sandbox exec $(get sandbox) --tty -- start-pi
  Add Kei policies:    docs/security.md
  Check it again:      ./setup.sh check
  Remove everything:   ./setup.sh remove
EOF
}

remove() {
	local yes=$1 sb pv inst img
	sb=$(get sandbox) pv=$(get provider) inst=$(get installation) img=$(get image)
	if [ -z "$sb$pv$inst$img" ]; then
		say "nothing to remove (.setup/state lists nothing)"
		return
	fi
	say "This deletes:"
	[ -z "$sb" ] || say "  OpenShell sandbox    $sb"
	[ -z "$pv" ] || say "  OpenShell provider   $pv"
	[ -z "$inst" ] || say "  Kei installation     $inst (its credential stops working)"
	[ -z "$img" ] || say "  podman image         $img"
	if [ "$yes" != 1 ]; then
		local reply=""
		[ -t 0 ] || die "remove needs --yes when there is no terminal to ask on" 2
		read -r -p "Delete them? [y/N] " reply
		case "$reply" in y | Y | yes) ;; *) say "nothing deleted"; return ;; esac
	fi
	if [ -n "$sb" ]; then openshell sandbox delete "$sb" >/dev/null && put sandbox ""; fi
	if [ -n "$pv" ]; then openshell provider delete "$pv" >/dev/null && put provider ""; fi
	if [ -n "$inst" ]; then
		kei bot delete --installation "$inst" --yes >/dev/null && { put installation ""; put agent ""; put credential_issued ""; }
	fi
	if [ -n "$img" ]; then podman rmi "$img" >/dev/null && put image ""; fi
	if [ -z "$(get sandbox)$(get provider)$(get installation)$(get image)" ]; then
		rm -rf "$state_dir"
		say "removed"
	else
		die "some deletes failed; .setup/state lists what is left"
	fi
}

cmd=setup opt_workspace="" opt_profile="" yes=0
allowed_ips=()
case "${1:-}" in
check | remove) cmd=$1; shift ;;
esac
while [ $# -gt 0 ]; do
	case "$cmd:$1" in
	setup:--workspace) opt_workspace=${2:?}; shift 2 ;;
	setup:--profile) opt_profile=${2:?}; shift 2 ;;
	setup:--model-allowed-ip)
		[[ ${2:-} =~ ^[0-9a-fA-F.:]+/[0-9]{1,3}$ ]] || die "bad --model-allowed-ip (want an address/prefix)" 2
		allowed_ips+=("$2"); shift 2 ;;
	remove:--yes) yes=1; shift ;;
	*) die "usage: ./setup.sh [--workspace WS] [--profile PROFILE] [--model-allowed-ip CIDR]... | check | remove [--yes]" 2 ;;
	esac
done

case $cmd in
setup)
	check_tools
	login
	choose
	build
	installation
	provider
	sandbox
	check
	next_steps
	;;
check) check ;;
remove) remove "$yes" ;;
esac
