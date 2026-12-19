#!/usr/bin/env bash
# Run a local Streamplace node in Docker for testing the tvOS and companion apps.
#
#   infra/node.sh up        start (pulls ghcr.io/streamplace/streamplace)
#   infra/node.sh down      stop and remove the container (data stays in infra/data)
#   infra/node.sh logs      follow logs
#   infra/node.sh status    health + the test stream's DID
#   infra/node.sh reset     down + delete infra/data
#
# Env overrides:
#   SP_IMAGE       image tag            (default ghcr.io/streamplace/streamplace:latest)
#   SP_SYNDICATE   DIDs to mirror, '*' for all public streams (needs the firehose: also
#                  set SP_NO_FIREHOSE=false). Default: unset — offline, test stream only.
#   SP_NO_FIREHOSE default true
#   SP_BIND        host interface to publish on (default 127.0.0.1). Use 0.0.0.0 to reach
#                  the node from a real Apple TV / iPhone on the LAN. Plain-HTTP OAuth is
#                  only enabled on loopback, so sign-in needs the default.
set -euo pipefail
SELF="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")" # still right after the cd below
cd "$(dirname "$0")"
. ../scripts/bundle-ids.sh
NAME=sp-tvos-node
IMAGE="${SP_IMAGE:-ghcr.io/streamplace/streamplace:latest}"
BIND="${SP_BIND:-127.0.0.1}"
PORT=38080

health() { curl -sf -o /dev/null "http://127.0.0.1:$PORT/xrpc/_health"; }

test_stream_did() {
  # awk reads to EOF (no SIGPIPE under pipefail, unlike head -1).
  docker logs "$NAME" 2>&1 | awk 'match($0, /streamer=did:key:[A-Za-z0-9]+/) && !found {
    print substr($0, RSTART + 9, RLENGTH - 9); found = 1 }'
}

case "${1:-up}" in
  up)
    if docker ps --format '{{.Names}}' | grep -qx "$NAME"; then
      echo "already running"; exec "$SELF" status
    fi
    docker rm -f "$NAME" >/dev/null 2>&1 || true
    mkdir -p data
    if [[ "$BIND" != "127.0.0.1" ]]; then
      echo "warning: publishing on $BIND with wide-open ingest: any device that can reach this Mac can push streams (RTMP :1935) and use the node API. Stop it with: $0 down" >&2
    fi
    oauth_env=()
    if [[ "$BIND" == "127.0.0.1" ]]; then
      # OAuth over plain HTTP: the node returns to http://127.0.0.1:38080/app-return/<bundle id>.
      oauth_env=(-e SP_DEV_PUBLIC_OAUTH=true)
    fi
    docker run -d --name "$NAME" \
      -p "$BIND:$PORT:38080" -p "$BIND:1935:1935" \
      -v "$PWD/data:/var/lib/streamplace" \
      -e SP_TEST_STREAM=true \
      -e SP_WIDE_OPEN=true \
      -e SP_NO_FIREHOSE="${SP_NO_FIREHOSE:-true}" \
      -e SP_APP_BUNDLE_ID="$COMPANION_BUNDLE_ID" \
      ${SP_SYNDICATE:+-e SP_SYNDICATE="$SP_SYNDICATE"} \
      ${oauth_env[@]+"${oauth_env[@]}"} \
      "$IMAGE" >/dev/null
    printf 'waiting for node'
    for _ in $(seq 1 60); do health && break; printf .; sleep 1; done; echo
    health || { echo "node did not come up; see: $0 logs" >&2; exit 1; }
    for _ in $(seq 1 20); do [[ -n "$(test_stream_did)" ]] && break; sleep 1; done
    exec "$SELF" status
    ;;
  down)   docker rm -f "$NAME" >/dev/null 2>&1 && echo "stopped" || echo "not running" ;;
  logs)   exec docker logs -f "$NAME" ;;
  reset)  "$SELF" down; rm -rf data; echo "data removed" ;;
  status)
    if health; then echo "node:        http://127.0.0.1:$PORT (healthy)"; else echo "node: not responding"; exit 1; fi
    did="$(test_stream_did)"
    echo "rtmp ingest: rtmp://127.0.0.1:1935/live/<stream key>"
    if [[ -n "$did" ]]; then
      echo "test stream: $did"
      echo "  HLS:       http://127.0.0.1:$PORT/xrpc/place.stream.playback.getLivePlaylist?streamer=$did"
    fi
    others="$(docker logs "$NAME" 2>&1 | grep 'successfully ingested segment' \
      | grep -o 'user=did:key:[A-Za-z0-9]*' | cut -d= -f2 | sort -u | grep -vx "${did:-none}" || true)"
    for d in $others; do echo "pushed stream: $d"; done
    ;;
  test-stream-did) test_stream_did ;;
  *) sed -n '2,20p' "$0"; exit 2 ;;
esac
