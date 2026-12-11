#!/usr/bin/env bash
# Build, install and launch the tvOS app and the iOS companion in simulators.
#
#   scripts/sim.sh [tv|phone|both] [options]
#
# Options:
#   --local             point the apps at the local node (infra/node.sh) instead of stream.place
#   --node URL          point the apps at any node
#   --play DID|HANDLE   TV starts playing this streamer immediately
#   --play-test         TV plays the local node's built-in test stream (implies --local)
#   --pair CODE         companion pairs with the first TV it finds using CODE
#                       (open Pair on the TV first, or pass --show-pairing for the TV)
#   --show-pairing      TV opens its pairing screen on launch
#   --no-build          skip xcodegen/xcodebuild
#
# Devices (override by name or UDID): TV_SIM="Apple TV 4K (4th generation)", PHONE_SIM="iPhone 17"
set -euo pipefail
cd "$(dirname "$0")/.."

which=both
case "${1:-}" in tv|phone|both) which=$1; shift ;; esac
node="" play="" pair="" show_pairing=0 build=1
while (( $# )); do
  case "$1" in
    --local) node=http://127.0.0.1:38080 ;;
    --node) node=$2; shift ;;
    --play) play=$2; shift ;;
    --play-test) node=http://127.0.0.1:38080; play="$(infra/node.sh test-stream-did)"
                 [[ -n "$play" ]] || { echo "local node has no test stream; run infra/node.sh up" >&2; exit 1; } ;;
    --pair) pair=$2; shift ;;
    --show-pairing) show_pairing=1 ;;
    --no-build) build=0 ;;
    -h|--help) sed -n '2,17p' "$0"; exit 0 ;;
    *) echo "unknown option $1" >&2; exit 2 ;;
  esac
  shift
done

TV_SIM="${TV_SIM:-Apple TV 4K (4th generation)}"
PHONE_SIM="${PHONE_SIM:-iPhone 17}"
DD=build/dd

# Resolve a simulator name or UDID to a UDID (prefers the newest runtime), booting it.
udid_for() {
  local want=$1 id
  if [[ $want =~ ^[0-9A-F-]{36}$ ]]; then id=$want
  else
    id="$(xcrun simctl list devices available -j | python3 -I -c '
import json, sys
want = sys.argv[1]
devs = json.load(sys.stdin)["devices"]
hits = [(rt, d["udid"]) for rt, ds in devs.items() for d in ds if d["name"] == want]
print(sorted(hits)[-1][1] if hits else "")' "$want")"
  fi
  [[ -n "$id" ]] || { echo "no simulator named '$want' (xcrun simctl list devices)" >&2; exit 1; }
  xcrun simctl bootstatus "$id" -b >/dev/null
  echo "$id"
}

build_app() { # scheme udid
  xcodebuild -project Streamplace.xcodeproj -scheme "$1" -destination "id=$2" \
    -derivedDataPath "$DD" build -quiet
}

if (( build )); then xcodegen generate --quiet; fi
open -a Simulator 2>/dev/null || open "$(xcode-select -p)/Applications/Simulator.app" 2>/dev/null || true

node_args=()
[[ -n "$node" ]] && node_args=(-place.stream.nodeURL "$node")

if [[ $which != phone ]]; then
  tv=$(udid_for "$TV_SIM")
  (( build )) && build_app StreamplaceTV "$tv"
  xcrun simctl install "$tv" "$DD/Build/Products/Debug-appletvsimulator/StreamplaceTV.app"
  args=(${node_args[@]+"${node_args[@]}"})
  [[ -n "$play" ]] && args+=(-SPAutoplay "$play")
  (( show_pairing )) && args+=(-SPShowPairing YES)
  xcrun simctl terminate "$tv" place.stream.workright.tv 2>/dev/null || true
  xcrun simctl launch "$tv" place.stream.workright.tv ${args[@]+"${args[@]}"}
fi

if [[ $which != tv ]]; then
  phone=$(udid_for "$PHONE_SIM")
  (( build )) && build_app StreamplaceCompanion "$phone"
  xcrun simctl install "$phone" "$DD/Build/Products/Debug-iphonesimulator/StreamplaceCompanion.app"
  args=(${node_args[@]+"${node_args[@]}"})
  [[ -n "$pair" ]] && args+=(-SPPairCode "$pair")
  xcrun simctl terminate "$phone" place.stream.workright.companion 2>/dev/null || true
  xcrun simctl launch "$phone" place.stream.workright.companion ${args[@]+"${args[@]}"}
fi
