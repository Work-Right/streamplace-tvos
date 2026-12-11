#!/usr/bin/env bash
# Self-hosted macOS GitHub Actions runners for the Work-Right org, each in its
# own Tart macOS VM on the Mac mini. The macOS counterpart of the OrbStack
# "runner" VM that hosts the Linux runners: jobs never run as the host user.
#
#   infra/gha-macos-runners/runners.sh up [COUNT]   create/start COUNT VMs (default 2) and register them
#   infra/gha-macos-runners/runners.sh status       VMs, LaunchAgents and GitHub's view of the runners
#   infra/gha-macos-runners/runners.sh down         deregister the runners, stop and delete the VMs
#
# Runners join the org runner group "macos-tart", open only to the repos in
# GHA_MACOS_REPOS (space-separated names; default: streamplace-tvos).
#
# Needs: tart (brew install openai/tools/tart), gh logged in with admin:org.
# Apple's macOS license caps a host at two concurrent macOS VMs, hence COUNT ≤ 2.
# See README.md here for the design and its trade-offs.
set -euo pipefail
cd "$(dirname "$0")"

ORG=Work-Right
ORG_URL="https://github.com/$ORG"
IMAGE="${GHA_MACOS_IMAGE:-ghcr.io/cirruslabs/macos-tahoe-xcode:27.2}"
CPUS="${GHA_MACOS_CPUS:-4}"
MEMORY_MB="${GHA_MACOS_MEMORY_MB:-12288}"
PREFIX=gha-macos
# Dedicated runner group, limited to the repos listed here rather than every
# private repo in the org (the Default group).
RUNNER_GROUP=macos-tart
REPOS="${GHA_MACOS_REPOS:-streamplace-tvos}"
AGENT_PREFIX=com.workright.tart-runner
AGENTS_DIR="$HOME/Library/LaunchAgents"
LOG_DIR="$HOME/Library/Logs"

die() { echo "runners.sh: $*" >&2; exit 1; }
need() { command -v "$1" >/dev/null || die "$1 not found${2:+ ($2)}"; }

vm_exists() { tart list --format json | jq -e --arg n "$1" 'any(.[]; .Name == $n)' >/dev/null; }
vm_running() { tart list --format json | jq -e --arg n "$1" 'any(.[]; .Name == $n and .State == "running")' >/dev/null; }
runner_name() { echo "macmini-$1"; }  # GitHub-side name for VM $1

agent_plist() { # vm
  cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<!-- Keeps Tart VM $1 (a GitHub Actions macOS runner) running.
     Managed by streamplace-tvos infra/gha-macos-runners/runners.sh. -->
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>$AGENT_PREFIX.$1</string>
	<key>ProgramArguments</key>
	<array>
		<string>$(command -v tart)</string>
		<string>run</string>
		<string>--no-graphics</string>
		<string>$1</string>
	</array>
	<key>RunAtLoad</key>
	<true/>
	<key>KeepAlive</key>
	<true/>
	<key>ThrottleInterval</key>
	<integer>30</integer>
	<key>ProcessType</key>
	<string>Background</string>
	<key>StandardOutPath</key>
	<string>$LOG_DIR/$AGENT_PREFIX.$1.log</string>
	<key>StandardErrorPath</key>
	<string>$LOG_DIR/$AGENT_PREFIX.$1.log</string>
</dict>
</plist>
EOF
}

start_agent() { # vm
  local vm=$1 plist="$AGENTS_DIR/$AGENT_PREFIX.$1.plist"
  local target="gui/$UID/$AGENT_PREFIX.$vm" i
  agent_plist "$vm" >"$plist.tmp"
  plutil -lint -s "$plist.tmp"
  if launchctl print "$target" >/dev/null 2>&1; then
    # Already loaded: leave the running VM alone unless the plist changed.
    if cmp -s "$plist.tmp" "$plist"; then rm -f "$plist.tmp"; return 0; fi
    launchctl bootout "$target" 2>/dev/null || true
    # bootout is asynchronous; bootstrapping before it finishes fails (error 5).
    for i in $(seq 1 30); do
      launchctl print "$target" >/dev/null 2>&1 || break
      sleep 1
    done
  fi
  mv "$plist.tmp" "$plist"
  launchctl bootstrap "gui/$UID" "$plist"
}

wait_for_guest() { # vm — until the guest agent answers (boot + auto-login)
  local i
  for i in $(seq 1 60); do
    tart exec "$1" true >/dev/null 2>&1 && return 0
    sleep 5
  done
  die "$1 did not come up within 5 minutes (log: $LOG_DIR/$AGENT_PREFIX.$1.log)"
}

runner_release() { # prints "VERSION SHA256" of the latest osx-arm64 runner
  gh api repos/actions/runner/releases/latest --jq '
    (.tag_name | ltrimstr("v")) + " " +
    (.body | capture("BEGIN SHA osx-arm64 -->(?<sha>[0-9a-f]{64})").sha)'
}

ensure_runner_group() {
  local gid repo rid
  gid="$(gh api "orgs/$ORG/actions/runner-groups" --paginate \
    | jq -r --arg n "$RUNNER_GROUP" '.runner_groups[] | select(.name == $n) | .id')"
  if [[ -z $gid ]]; then
    echo "==> creating runner group $RUNNER_GROUP (selected repos, no public repos)"
    gid="$(gh api -X POST "orgs/$ORG/actions/runner-groups" \
      -f name="$RUNNER_GROUP" -f visibility=selected \
      -F allows_public_repositories=false --jq .id)"
  fi
  for repo in $REPOS; do
    rid="$(gh api "repos/$ORG/$repo" --jq .id)"
    gh api -X PUT "orgs/$ORG/actions/runner-groups/$gid/repositories/$rid" >/dev/null
  done
}

cmd_up() {
  local count=${1:-2} i vm token version sha
  [[ $count =~ ^[12]$ ]] || die "COUNT must be 1 or 2 (macOS allows two VMs per host)"
  need tart "brew install openai/tools/tart"
  need gh; need jq
  read -r version sha < <(runner_release)
  [[ -n $version && ${#sha} -eq 64 ]] || die "could not read the latest runner release"
  mkdir -p "$AGENTS_DIR" "$LOG_DIR"
  ensure_runner_group

  for i in $(seq 1 "$count"); do
    vm="$PREFIX-$i"
    if ! vm_exists "$vm"; then
      echo "==> cloning $IMAGE → $vm (first pull is tens of GB)"
      tart clone "$IMAGE" "$vm"
      tart set "$vm" --cpu "$CPUS" --memory "$MEMORY_MB"
    fi
    echo "==> starting $vm"
    start_agent "$vm"
    wait_for_guest "$vm"

    echo "==> provisioning runner $(runner_name "$vm")"
    token="$(gh api -X POST "orgs/$ORG/actions/runners/registration-token" --jq .token)"
    { printf 'RUNNER_TOKEN=%q RUNNER_NAME=%q RUNNER_VERSION=%q RUNNER_SHA256=%q ORG_URL=%q RUNNER_GROUP=%q\n' \
        "$token" "$(runner_name "$vm")" "$version" "$sha" "$ORG_URL" "$RUNNER_GROUP"
      printf 'export RUNNER_TOKEN RUNNER_NAME RUNNER_VERSION RUNNER_SHA256 ORG_URL RUNNER_GROUP\n'
      cat provision-vm.sh
    } | tart exec -i "$vm" /bin/bash -s
  done
  cmd_status
}

cmd_status() {
  need tart; need gh
  echo "== VMs"
  tart list --format json | jq -r --arg p "$PREFIX-" \
    '.[] | select(.Name | startswith($p)) | "\(.Name)\t\(.State)"'
  echo "== LaunchAgents"
  launchctl list | awk -v p="$AGENT_PREFIX." 'index($3, p) == 1 {print $3 "\tpid=" $1 "\tlast-exit=" $2}'
  echo "== GitHub ($ORG)"
  gh api "orgs/$ORG/actions/runners" --paginate --jq \
    '.runners[] | select(.name | startswith("macmini-gha-macos-")) | "\(.name)\t\(.status)\tbusy=\(.busy)\t\([.labels[].name] | join(","))"'
}

cmd_down() {
  need tart; need gh
  local vm id
  for vm in $(tart list --format json | jq -r --arg p "$PREFIX-" '.[] | select(.Name | startswith($p)) | .Name'); do
    echo "==> removing $vm"
    id="$(gh api "orgs/$ORG/actions/runners" --paginate \
      | jq -r --arg n "$(runner_name "$vm")" '.runners[] | select(.name == $n) | .id')"
    if [[ -n $id ]]; then gh api -X DELETE "orgs/$ORG/actions/runners/$id" >/dev/null; fi
    launchctl bootout "gui/$UID/$AGENT_PREFIX.$vm" 2>/dev/null || true
    rm -f "$AGENTS_DIR/$AGENT_PREFIX.$vm.plist"
    vm_running "$vm" && tart stop "$vm"
    tart delete "$vm"
  done
}

case "${1:-}" in
  up) shift; cmd_up "$@" ;;
  status) cmd_status ;;
  down) cmd_down ;;
  *) sed -n '2,12p' "$0"; exit 2 ;;
esac
