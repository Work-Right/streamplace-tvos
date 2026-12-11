#!/usr/bin/env bash
# On-demand self-hosted macOS GitHub Actions runners for the Work-Right org, in
# Tart macOS VMs on the Mac mini. Nothing runs while no job is waiting.
#
#   runners.sh up       build the golden VM if needed, install and start the dispatcher
#   runners.sh status   dispatcher, golden VM, job VMs, GitHub's view, recent log
#   runners.sh golden   rebuild the golden VM (new image or runner release)
#   runners.sh down     stop the dispatcher, discard job VMs (--purge: golden too)
#   runners.sh dispatch the dispatcher loop itself (run by its LaunchAgent)
#
# A stopped "golden" VM holds Xcode, xcodegen and an unregistered runner. The
# dispatcher polls GitHub for queued jobs that want [self-hosted, macOS, ARM64,
# macmini]; for each one it clones the golden VM (APFS copy-on-write, instant),
# boots it, starts a one-shot JIT runner, and deletes the VM when the job ends.
# At most two at once: Apple's macOS license allows two macOS VMs per host.
#
# Runners join the org runner group "macos-tart", open only to the repos in
# GHA_MACOS_REPOS (space-separated names; default: streamplace-tvos).
#
# Needs: tart (brew install openai/tools/tart), gh logged in with admin:org, jq.
# See README.md here for the design and its trade-offs.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ORG=Work-Right
IMAGE="${GHA_MACOS_IMAGE:-ghcr.io/cirruslabs/macos-tahoe-xcode:27.2}"
CPUS="${GHA_MACOS_CPUS:-6}"
MEMORY_MB="${GHA_MACOS_MEMORY_MB:-12288}"
REPOS="${GHA_MACOS_REPOS:-streamplace-tvos}"
MAX_VMS=2
POLL_SECONDS="${GHA_MACOS_POLL_SECONDS:-20}"
IDLE_LIMIT=300      # a job VM whose runner never gets a job is discarded after this
JOB_LIMIT=7200      # hard cap on a job VM's life
REFRESH_SECONDS=86400  # how often the dispatcher checks for a new runner release

RUNNER_GROUP=macos-tart
LABELS_JSON='["self-hosted","macOS","ARM64","macmini","tart"]'
GOLDEN=gha-macos-golden
JOB_PREFIX=gha-macos-job-
AGENT_LABEL=com.workright.gha-macos-dispatcher
AGENTS_DIR="$HOME/Library/LaunchAgents"
AGENT_PLIST="$AGENTS_DIR/$AGENT_LABEL.plist"
STATE_DIR="$HOME/Library/Application Support/gha-macos-runners"
INSTALL_DIR="$STATE_DIR/bin"
GOLDEN_VERSION_FILE="$STATE_DIR/golden-runner-version"
LOCK_DIR="$STATE_DIR/dispatcher.lock"
LOG="$HOME/Library/Logs/gha-macos-dispatcher.log"
# After a launch, GitHub can briefly show the job as queued while its runner is
# already busy. Hold further launches this long so that lag can't double-launch.
LAUNCH_GRACE=30

log() { printf '%s %s\n' "$(date '+%F %T')" "$*"; }
die() { echo "runners.sh: $*" >&2; exit 1; }
need() { command -v "$1" >/dev/null || die "$1 not found${2:+ ($2)}"; }

local_vms() { tart list --source local --format json | jq -r '.[].Name'; }
vm_exists() { local_vms | grep -qxF "$1"; }
job_vms() { local_vms | grep "^$JOB_PREFIX" || true; }
count_lines() { grep -c . || true; }

runner_release() { # prints "VERSION SHA256" of the latest osx-arm64 runner
  gh api repos/actions/runner/releases/latest --jq '
    (.tag_name | ltrimstr("v")) + " " +
    (.body | capture("BEGIN SHA osx-arm64 -->(?<sha>[0-9a-f]{64})").sha)'
}

runner_group_id() {
  gh api "orgs/$ORG/actions/runner-groups" --paginate \
    | jq -r --arg n "$RUNNER_GROUP" '.runner_groups[] | select(.name == $n) | .id'
}

ensure_runner_group() { # prints the group id
  local gid repo rid
  gid="$(runner_group_id)"
  if [[ -z $gid ]]; then
    log "creating runner group $RUNNER_GROUP (selected repos, no public repos)" >&2
    gid="$(gh api -X POST "orgs/$ORG/actions/runner-groups" \
      -f name="$RUNNER_GROUP" -f visibility=selected \
      -F allows_public_repositories=false --jq .id)"
  fi
  for repo in $REPOS; do
    rid="$(gh api "repos/$ORG/$repo" --jq .id)"
    gh api -X PUT "orgs/$ORG/actions/runner-groups/$gid/repositories/$rid" >/dev/null
  done
  echo "$gid"
}

group_runners() { # "id name busy status" per runner in the group
  gh api "orgs/$ORG/actions/runner-groups/$1/runners" --paginate \
    | jq -r '.runners[] | "\(.id) \(.name) \(.busy) \(.status)"'
}

wait_for_guest() { # vm pid — until the guest agent answers, or the VM's tart process dies
  for i in $(seq 1 60); do
    kill -0 "$2" 2>/dev/null || return 1
    tart exec "$1" true >/dev/null 2>&1 && return 0
    sleep 5
  done
  return 1
}

stop_vm() { # vm [tart-run-pid] — job VMs are disposable: no long graceful shutdown
  tart stop "$1" --timeout 5 >/dev/null 2>&1 || true
  if [[ -n ${2:-} ]]; then wait "$2" 2>/dev/null || true; fi
  tart delete "$1" >/dev/null 2>&1 || true
}

build_golden() {
  local version sha pid i
  read -r version sha < <(runner_release)
  [[ -n $version && ${#sha} -eq 64 ]] || die "could not read the latest runner release"
  mkdir -p "$STATE_DIR"
  if vm_exists "$GOLDEN"; then tart delete "$GOLDEN"; fi
  log "cloning $IMAGE → $GOLDEN (first pull is tens of GB)"
  tart clone "$IMAGE" "$GOLDEN"
  tart set "$GOLDEN" --cpu "$CPUS" --memory "$MEMORY_MB"
  tart run --no-graphics "$GOLDEN" >/dev/null 2>&1 &
  pid=$!
  if ! wait_for_guest "$GOLDEN" "$pid"; then
    stop_vm "$GOLDEN" "$pid"
    die "golden VM did not come up"
  fi
  log "provisioning $GOLDEN with runner $version"
  if ! { printf 'RUNNER_VERSION=%q RUNNER_SHA256=%q\nexport RUNNER_VERSION RUNNER_SHA256\n' "$version" "$sha"
         cat "$SCRIPT_DIR/provision-golden.sh"
       } | tart exec -i "$GOLDEN" /bin/bash -s; then
    stop_vm "$GOLDEN" "$pid"
    die "provisioning the golden VM failed"
  fi
  # Shut down from inside and wait for power-off. `tart stop` can cut the guest
  # off before its disk cache is flushed, leaving a half-extracted runner.
  tart exec "$GOLDEN" /bin/bash -c 'sync; sudo -n /sbin/shutdown -h now' >/dev/null 2>&1 || true
  for i in $(seq 1 60); do
    kill -0 "$pid" 2>/dev/null || break
    sleep 2
  done
  if kill -0 "$pid" 2>/dev/null; then
    tart stop "$GOLDEN" >/dev/null
    die "golden VM did not shut down cleanly; run 'runners.sh golden' again"
  fi
  wait "$pid" 2>/dev/null || true
  echo "$version" >"$GOLDEN_VERSION_FILE"
  log "$GOLDEN ready (runner $version)"
}

queued_jobs() { # number of queued jobs, across REPOS, whose labels these runners satisfy
  local repo run
  for repo in $REPOS; do
    for run in $(gh api "repos/$ORG/$repo/actions/runs?status=queued&per_page=50" --jq '.workflow_runs[].id') \
               $(gh api "repos/$ORG/$repo/actions/runs?status=in_progress&per_page=50" --jq '.workflow_runs[].id'); do
      gh api "repos/$ORG/$repo/actions/runs/$run/jobs?filter=latest&per_page=100"
    done
  done | jq -s --argjson ours "$LABELS_JSON" '
    [ .[].jobs[]
      | select(.status == "queued" and .runner_name == null)
      | select((.labels | index("self-hosted")) and (.labels - $ours | length == 0)) ]
    | length'
}

# Lifecycle of one job VM, run in the background by the dispatcher. The VM was
# already cloned (synchronously, so the next poll counts it).
run_job_vm() { # vm group-id
  local vm=$1 gid=$2 pid epid jit rid cfg start seen_busy=0 out
  trap 'stop_vm "$vm" "${pid:-}"; [[ -n ${rid:-} ]] && gh api -X DELETE "orgs/$ORG/actions/runners/$rid" >/dev/null 2>&1; exit 0' TERM INT
  tart run --no-graphics "$vm" >/dev/null 2>&1 &
  pid=$!
  if ! wait_for_guest "$vm" "$pid"; then
    log "$vm: guest never came up; discarding"
    stop_vm "$vm" "$pid"; return
  fi
  if ! jit="$(jq -n --arg n "$vm" --argjson g "$gid" --argjson l "$LABELS_JSON" \
          '{name: $n, runner_group_id: $g, labels: $l, work_folder: "_work"}' \
        | gh api -X POST "orgs/$ORG/actions/runners/generate-jitconfig" --input -)"; then
    log "$vm: could not get a JIT runner config; discarding"
    stop_vm "$vm" "$pid"; return
  fi
  rid="$(jq -r .runner.id <<<"$jit")"
  cfg="$(jq -r .encoded_jit_config <<<"$jit")"
  log "$vm: runner $rid starting"
  # The config goes in on stdin, not the command line, so it isn't in the guest's ps.
  printf '%s\n' "$cfg" | tart exec -i "$vm" /bin/bash -c \
    'IFS= read -r c; cd ~/actions-runner && exec ./run.sh --jitconfig "$c"' >/dev/null 2>&1 &
  epid=$!
  start=$SECONDS
  while kill -0 "$epid" 2>/dev/null; do
    sleep 15
    if out="$(gh api "orgs/$ORG/actions/runners/$rid" --jq .busy 2>&1)"; then
      [[ $out == true ]] && seen_busy=1
    elif [[ $out == *"HTTP 404"* ]]; then
      break  # one-shot runner finished its job and GitHub removed it
    fi
    if (( !seen_busy && SECONDS - start > IDLE_LIMIT )); then
      log "$vm: no job picked up in ${IDLE_LIMIT}s (another runner took it); discarding"; break
    fi
    if (( SECONDS - start > JOB_LIMIT )); then
      log "$vm: exceeded ${JOB_LIMIT}s; discarding"; break
    fi
  done
  kill "$epid" 2>/dev/null || true
  stop_vm "$vm" "$pid"
  gh api -X DELETE "orgs/$ORG/actions/runners/$rid" >/dev/null 2>&1 || true
  log "$vm: done (job ran: $( ((seen_busy)) && echo yes || echo no ), $((SECONDS - start))s)"
}

discard_job_vms() { # gid — stop/delete every job VM and its runner registration
  local vm id name _rest
  for vm in $(job_vms); do log "discarding $vm"; stop_vm "$vm"; done
  while read -r id name _rest; do
    [[ $name == "$JOB_PREFIX"* ]] && gh api -X DELETE "orgs/$ORG/actions/runners/$id" >/dev/null 2>&1 || true
  done < <(group_runners "$1")
}

cmd_dispatch() {
  need tart; need gh; need jq
  mkdir -p "$STATE_DIR"
  if ! mkdir "$LOCK_DIR" 2>/dev/null; then
    if kill -0 "$(cat "$LOCK_DIR/pid" 2>/dev/null || echo 0)" 2>/dev/null; then
      die "another dispatcher is running (pid $(cat "$LOCK_DIR/pid"))"
    fi
    rm -rf "$LOCK_DIR"; mkdir "$LOCK_DIR"
  fi
  echo $$ >"$LOCK_DIR/pid"
  local gid active busy queued pending spawn i vm last_refresh=0 latest last_launch=-1000
  gid="$(ensure_runner_group)"
  trap 'log "dispatcher stopping"; kill $(jobs -p) 2>/dev/null; wait; discard_job_vms "$gid"; rm -rf "$LOCK_DIR"; exit 0' TERM INT
  log "dispatcher up: repos=[$REPOS] max=$MAX_VMS poll=${POLL_SECONDS}s"
  discard_job_vms "$gid"  # leftovers from a previous dispatcher
  vm_exists "$GOLDEN" || build_golden

  while true; do
    active="$(job_vms | count_lines)"
    if (( active == 0 && SECONDS - last_refresh > REFRESH_SECONDS )) || (( last_refresh == 0 )); then
      last_refresh=$SECONDS
      if latest="$(runner_release | awk '{print $1}')" && [[ -n $latest && $latest != "$(cat "$GOLDEN_VERSION_FILE" 2>/dev/null)" ]]; then
        if (( active == 0 )); then
          log "runner $latest released; rebuilding golden"
          ( build_golden ) || log "golden rebuild failed; keeping the old one"
        else
          last_refresh=0  # retry once the job VMs are gone
        fi
      fi
    fi
    if (( SECONDS - last_launch < LAUNCH_GRACE )); then
      :  # let GitHub's job and runner states catch up with the last launch
    elif queued="$(queued_jobs 2>/dev/null)" && busy="$(group_runners "$gid" 2>/dev/null | awk -v p="$JOB_PREFIX" 'index($2, p) == 1 && $3 == "true"' | count_lines)"; then
      pending=$(( active - busy ))          # VMs booting or waiting for their job
      spawn=$(( queued - pending ))
      (( spawn > MAX_VMS - active )) && spawn=$(( MAX_VMS - active ))
      for (( i = 0; i < spawn; i++ )); do
        vm="$JOB_PREFIX$(date +%Y%m%d-%H%M%S)-$RANDOM"
        log "queued=$queued active=$active: launching $vm"
        # Clones copy the golden VM's MAC; give each its own on Tart's network.
        if tart clone "$GOLDEN" "$vm" && tart set "$vm" --random-mac; then
          run_job_vm "$vm" "$gid" &
          last_launch=$SECONDS
        else
          log "clone of $GOLDEN failed"
        fi
      done
    else
      log "GitHub API poll failed; retrying"
    fi
    sleep "$POLL_SECONDS" & wait $!
  done
}

agent_plist() {
  cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<!-- Starts Tart macOS VMs for queued GitHub Actions jobs, on demand.
     Managed by streamplace-tvos infra/gha-macos-runners/runners.sh. -->
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>$AGENT_LABEL</string>
	<key>ProgramArguments</key>
	<array>
		<string>/bin/bash</string>
		<string>$INSTALL_DIR/runners.sh</string>
		<string>dispatch</string>
	</array>
	<key>EnvironmentVariables</key>
	<dict>
		<key>PATH</key>
		<string>/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
		<key>GHA_MACOS_REPOS</key>
		<string>$REPOS</string>
	</dict>
	<key>RunAtLoad</key>
	<true/>
	<key>KeepAlive</key>
	<true/>
	<key>ThrottleInterval</key>
	<integer>30</integer>
	<!-- Time for the SIGTERM trap to stop job VMs and deregister their runners. -->
	<key>ExitTimeOut</key>
	<integer>120</integer>
	<key>ProcessType</key>
	<string>Background</string>
	<key>StandardOutPath</key>
	<string>$LOG</string>
	<key>StandardErrorPath</key>
	<string>$LOG</string>
</dict>
</plist>
EOF
}

stop_agent() {
  launchctl bootout "gui/$UID/$AGENT_LABEL" 2>/dev/null || return 0
  for i in $(seq 1 60); do  # bootout is asynchronous; the trap discards job VMs
    launchctl print "gui/$UID/$AGENT_LABEL" >/dev/null 2>&1 || return 0
    sleep 1
  done
}

remove_legacy() { # the always-on VMs (gha-macos-1, -2) of the first version of this script
  local vm id name _rest
  for vm in $(local_vms | grep -E '^gha-macos-[0-9]+$' || true); do
    log "removing always-on VM $vm"
    launchctl bootout "gui/$UID/com.workright.tart-runner.$vm" 2>/dev/null || true
    rm -f "$AGENTS_DIR/com.workright.tart-runner.$vm.plist"
    stop_vm "$vm"
  done
  while read -r id name _rest; do
    [[ $name =~ ^macmini-gha-macos-[0-9]+$ ]] && gh api -X DELETE "orgs/$ORG/actions/runners/$id" >/dev/null
  done < <(group_runners "$1")
  return 0
}

cmd_up() {
  need tart "brew install openai/tools/tart"; need gh; need jq
  local gid
  gid="$(ensure_runner_group)"
  remove_legacy "$gid"
  stop_agent
  vm_exists "$GOLDEN" && [[ -f $GOLDEN_VERSION_FILE ]] || build_golden
  mkdir -p "$INSTALL_DIR" "$AGENTS_DIR" "$(dirname "$LOG")"
  # The agent runs an installed copy, not this checkout (which may be a worktree).
  install -m 755 "$SCRIPT_DIR/runners.sh" "$SCRIPT_DIR/provision-golden.sh" "$INSTALL_DIR/"
  agent_plist >"$AGENT_PLIST.tmp"
  plutil -lint -s "$AGENT_PLIST.tmp"
  mv "$AGENT_PLIST.tmp" "$AGENT_PLIST"
  launchctl bootstrap "gui/$UID" "$AGENT_PLIST"
  cmd_status
}

cmd_golden() {
  need tart; need gh; need jq
  local loaded=0
  launchctl print "gui/$UID/$AGENT_LABEL" >/dev/null 2>&1 && loaded=1
  stop_agent
  build_golden
  if (( loaded )); then launchctl bootstrap "gui/$UID" "$AGENT_PLIST"; fi
}

cmd_status() {
  need tart; need gh; need jq
  local gid
  echo "== dispatcher"
  launchctl print "gui/$UID/$AGENT_LABEL" 2>/dev/null | awk '/^\tstate =|^\tpid =/ {$1=$1; print}' \
    || echo "not loaded"
  echo "== VMs"
  echo "$GOLDEN: $(vm_exists "$GOLDEN" && echo "present, runner $(cat "$GOLDEN_VERSION_FILE" 2>/dev/null || echo '?')" || echo missing)"
  tart list --source local --format json | jq -r --arg p "$JOB_PREFIX" \
    '.[] | select(.Name | startswith($p)) | "\(.Name)\t\(.State)"'
  echo "== GitHub runners ($RUNNER_GROUP)"
  gid="$(runner_group_id)"
  [[ -n $gid ]] && group_runners "$gid"
  echo "== log ($LOG)"
  tail -n 8 "$LOG" 2>/dev/null || true
}

cmd_down() {
  need tart; need gh; need jq
  local gid
  stop_agent
  rm -f "$AGENT_PLIST"
  gid="$(runner_group_id)"
  [[ -n $gid ]] && discard_job_vms "$gid"
  if [[ ${1:-} == --purge ]]; then
    vm_exists "$GOLDEN" && tart delete "$GOLDEN"
    rm -rf "$STATE_DIR"
  fi
  return 0
}

case "${1:-}" in
  up) cmd_up ;;
  status) cmd_status ;;
  golden) cmd_golden ;;
  down) shift; cmd_down "$@" ;;
  dispatch) cmd_dispatch ;;
  *) sed -n '2,22p' "$0"; exit 2 ;;
esac
