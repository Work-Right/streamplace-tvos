#!/usr/bin/env bash
# Push a second live stream into the local node over RTMP with ffmpeg.
#
#   infra/push-stream.sh                 synthetic test pattern + tone
#   infra/push-stream.sh some-video.mp4  loop a file (re-encoded to H.264 + AAC)
#
# Uses the host ffmpeg when it works, else ffmpeg in Docker.
#
# The stream key is a random secp256k1 private key in multibase base58btc ("z…"),
# which the node turns into a did:key streamer; --wide-open lets any key ingest.
# It is kept in infra/data/stream.key so the streamer DID stays the same across runs.
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p data
KEY_FILE=data/stream.key
if [[ ! -s "$KEY_FILE" ]]; then
  # Create the key file private from the start (no world-readable window).
  ( umask 077; : > "$KEY_FILE" )
  python3 -I -c '
import secrets
A = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"
# secp256k1 order: a valid private key is in [1, n-1]
n = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141
k = secrets.randbelow(n - 1) + 1
b = k.to_bytes(32, "big"); v = int.from_bytes(b, "big"); s = ""
while v: v, r = divmod(v, 58); s = A[r] + s
s = "1" * (len(b) - len(b.lstrip(b"\0"))) + s
print("z" + s)' > "$KEY_FILE"
  chmod 600 "$KEY_FILE"
fi
KEY="$(cat "$KEY_FILE")"

# Use the host ffmpeg if it runs; otherwise ffmpeg in Docker (reaching the node via
# host.docker.internal). Override with FFMPEG_DOCKER=1 / FFMPEG_DOCKER=0.
docker_args=()
if [[ "${FFMPEG_DOCKER:-}" == 1 ]] || { [[ "${FFMPEG_DOCKER:-}" != 0 ]] && ! bash -c "ffmpeg -version" >/dev/null 2>&1; }; then
  FFMPEG_IMAGE="${FFMPEG_IMAGE:-lscr.io/linuxserver/ffmpeg:latest}"
  docker_args=(docker run --rm -i --name sp-tvos-push)
  HOST=host.docker.internal
  echo "host ffmpeg unavailable; using $FFMPEG_IMAGE"
else
  HOST=127.0.0.1
fi
URL="rtmp://$HOST:1935/live/$KEY"

if [[ $# -ge 1 ]]; then
  src="$1"
  if (( ${#docker_args[@]} )); then
    dir="$(cd "$(dirname "$src")" && pwd)"
    docker_args+=(-v "$dir:/media:ro"); src="/media/$(basename "$src")"
  fi
  input=(-re -stream_loop -1 -i "$src")
else
  input=(-re -f lavfi -i "testsrc2=size=1280x720:rate=30"
         -re -f lavfi -i "sine=frequency=440:sample_rate=48000")
fi
echo "pushing to rtmp://$HOST:1935/live/<key in infra/$KEY_FILE> — Ctrl-C to stop"
echo "find its DID with: infra/node.sh status"
if (( ${#docker_args[@]} )); then docker_args+=("$FFMPEG_IMAGE"); else docker_args=(ffmpeg); fi
exec "${docker_args[@]}" -hide_banner -loglevel warning "${input[@]}" \
  -c:v libx264 -preset veryfast -tune zerolatency -profile:v main -pix_fmt yuv420p \
  -g 60 -keyint_min 60 -sc_threshold 0 -b:v 2500k -maxrate 2500k -bufsize 5000k \
  -c:a aac -b:a 128k -ar 48000 -ac 2 \
  -f flv "$URL"
