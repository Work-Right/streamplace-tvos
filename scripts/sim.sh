#!/usr/bin/env bash
# Build, install and launch the tvOS app and the iOS companion in simulators,
# or on real hardware with --device.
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
#   --device            use paired hardware instead of simulators (see below)
#   --dry-run           print the build/install/launch commands instead of running them
#
# Simulators (name or UDID): TV_SIM="Apple TV 4K (4th generation)", PHONE_SIM="iPhone 17"
#
# Hardware: TV_DEVICE / PHONE_DEVICE (name or identifier; default: the first paired
# device of that platform, see `xcrun devicectl list devices`). Signing uses the Team
# ID in Config/Local.xcconfig. Provisioning authenticates with the App Store Connect
# API key from 1Password (SP_ASC_OP_ITEM, default op://apikeys/ASC-key) when `op` can
# read it, else with the Apple ID signed in to Xcode. For --local on hardware, start
# the node with SP_BIND=0.0.0.0; the Mac's LAN address is used automatically.
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/bundle-ids.sh

which=both
case "${1:-}" in tv|phone|both) which=$1; shift ;; esac
node="" play="" pair="" show_pairing=0 build=1 device=0 dry=0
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
    --device) device=1 ;;
    --dry-run) dry=1 ;;
    -h|--help) sed -n '2,29p' "$0"; exit 0 ;;
    *) echo "unknown option $1" >&2; exit 2 ;;
  esac
  shift
done

run() { if (( dry )); then printf '+'; printf ' %q' "$@"; echo; else "$@"; fi; }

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
  (( dry )) || xcrun simctl bootstatus "$id" -b >/dev/null
  echo "$id"
}

build_app() { # scheme udid [extra xcodebuild args…]
  local scheme=$1 id=$2; shift 2
  run xcodebuild -project Streamplace.xcodeproj -scheme "$scheme" -destination "id=$id" \
    -derivedDataPath "$DD" "$@" build -quiet
}

if (( build )); then run xcodegen generate --quiet; fi

if (( device )); then
  # Resolve a paired physical device: prints "<udid> <name>".
  device_for() { # platform (tvOS|iOS) wanted-name-or-id
    local json; json="$(mktemp)"
    xcrun devicectl list devices --quiet --json-output "$json" >/dev/null 2>&1 || true
    python3 -I - "$json" "$1" "$2" <<'PY'
import json, sys
path, platform, want = sys.argv[1:4]
try:
    devs = json.load(open(path))["result"]["devices"]
except Exception:
    devs = []
for d in devs:
    hw, props = d.get("hardwareProperties", {}), d.get("deviceProperties", {})
    if hw.get("reality") != "physical" or hw.get("platform") != platform:
        continue
    ids = {d.get("identifier"), hw.get("udid"), props.get("name")}
    if not want or want in ids:
        print(hw.get("udid"), props.get("name"))
        break
PY
    rm -f "$json"
  }

  if [[ -z "$(sed -n 's/^ *DEVELOPMENT_TEAM *= *\([A-Z0-9]\{10\}\).*/\1/p' Config/Local.xcconfig 2>/dev/null)" ]]; then
    echo "set DEVELOPMENT_TEAM in Config/Local.xcconfig (see Config/Local.xcconfig.example)" >&2; exit 1
  fi

  sign_args=(-allowProvisioningUpdates -allowProvisioningDeviceRegistration)
  ASC_ITEM="${SP_ASC_OP_ITEM:-op://apikeys/ASC-key}"
  if command -v op >/dev/null && key_id="$(op read "$ASC_ITEM/key ID" 2>/dev/null)" \
     && issuer="$(op read "$ASC_ITEM/Issuer ID" 2>/dev/null)"; then
    key_dir="$(mktemp -d)"; trap 'rm -rf "$key_dir"' EXIT
    key_file="$key_dir/AuthKey_$key_id.p8"
    if (umask 077; op read "$ASC_ITEM/AuthKey_$key_id.p8" > "$key_file") 2>/dev/null && [[ -s "$key_file" ]]; then
      sign_args+=(-authenticationKeyPath "$key_file" -authenticationKeyID "$key_id" -authenticationKeyIssuerID "$issuer")
      echo "provisioning with App Store Connect key $key_id (from 1Password)"
    fi
  fi
  (( ${#sign_args[@]} > 2 )) || echo "provisioning with the Apple ID signed in to Xcode"

  # Loopback means nothing on a device: point it at this Mac's LAN address.
  if [[ $node == http://127.0.0.1:* ]]; then
    lan="$(ipconfig getifaddr en0 2>/dev/null || ipconfig getifaddr en1 2>/dev/null || true)"
    [[ -n "$lan" ]] || { echo "can't find this Mac's LAN address for --local" >&2; exit 1; }
    node="http://$lan:${node##*:}"
    echo "using node $node (start it with: SP_BIND=0.0.0.0 infra/node.sh up)"
  fi
else
  (( dry )) || open -a Simulator 2>/dev/null || open "$(xcode-select -p)/Applications/Simulator.app" 2>/dev/null || true
fi

node_args=()
[[ -n "$node" ]] && node_args=(-place.stream.nodeURL "$node")

# Installs and launches on hardware.
device_run() { # udid app-path bundle-id [launch args…]
  local id=$1 app=$2 bundle=$3; shift 3
  run xcrun devicectl device install app --device "$id" "$app"
  run xcrun devicectl device process launch --device "$id" --terminate-existing "$bundle" -- "$@"
}

if (( device )); then
  if [[ $which != phone ]]; then
    read -r tv tv_name <<<"$(device_for tvOS "${TV_DEVICE:-}")" || true
    [[ -n "${tv:-}" ]] || { echo "no paired Apple TV found${TV_DEVICE:+ matching '$TV_DEVICE'} (Xcode → Devices and Simulators)" >&2; exit 1; }
    echo "Apple TV: $tv_name"
    (( build )) && build_app StreamplaceTV "$tv" "${sign_args[@]}"
    args=(${node_args[@]+"${node_args[@]}"})
    [[ -n "$play" ]] && args+=(-SPAutoplay "$play")
    (( show_pairing )) && args+=(-SPShowPairing YES)
    device_run "$tv" "$DD/Build/Products/Debug-appletvos/StreamplaceTV.app" "$TV_BUNDLE_ID" ${args[@]+"${args[@]}"}
  fi
  if [[ $which != tv ]]; then
    read -r phone phone_name <<<"$(device_for iOS "${PHONE_DEVICE:-}")" || true
    [[ -n "${phone:-}" ]] || { echo "no paired iPhone/iPad found${PHONE_DEVICE:+ matching '$PHONE_DEVICE'}" >&2; exit 1; }
    echo "iPhone/iPad: $phone_name"
    (( build )) && build_app StreamplaceCompanion "$phone" "${sign_args[@]}"
    args=(${node_args[@]+"${node_args[@]}"})
    [[ -n "$pair" ]] && args+=(-SPPairCode "$pair")
    device_run "$phone" "$DD/Build/Products/Debug-iphoneos/StreamplaceCompanion.app" "$COMPANION_BUNDLE_ID" ${args[@]+"${args[@]}"}
  fi
  exit 0
fi

if [[ $which != phone ]]; then
  tv=$(udid_for "$TV_SIM")
  (( build )) && build_app StreamplaceTV "$tv"
  run xcrun simctl install "$tv" "$DD/Build/Products/Debug-appletvsimulator/StreamplaceTV.app"
  args=(${node_args[@]+"${node_args[@]}"})
  [[ -n "$play" ]] && args+=(-SPAutoplay "$play")
  (( show_pairing )) && args+=(-SPShowPairing YES)
  (( dry )) || xcrun simctl terminate "$tv" "$TV_BUNDLE_ID" 2>/dev/null || true
  run xcrun simctl launch "$tv" "$TV_BUNDLE_ID" ${args[@]+"${args[@]}"}
fi

if [[ $which != tv ]]; then
  phone=$(udid_for "$PHONE_SIM")
  (( build )) && build_app StreamplaceCompanion "$phone"
  run xcrun simctl install "$phone" "$DD/Build/Products/Debug-iphonesimulator/StreamplaceCompanion.app"
  args=(${node_args[@]+"${node_args[@]}"})
  [[ -n "$pair" ]] && args+=(-SPPairCode "$pair")
  (( dry )) || xcrun simctl terminate "$phone" "$COMPANION_BUNDLE_ID" 2>/dev/null || true
  run xcrun simctl launch "$phone" "$COMPANION_BUNDLE_ID" ${args[@]+"${args[@]}"}
fi
