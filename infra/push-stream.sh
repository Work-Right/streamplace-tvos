#!/usr/bin/env bash
# Push a second live stream into the local node over RTMP with ffmpeg.
#
#   infra/push-stream.sh                 synthetic test pattern + tone
#   infra/push-stream.sh some-video.mp4  loop a file (re-encoded to H.264 + AAC)
#
# Env overrides, for pushing several streams at once or heavier ones:
#   SP_STREAM_NAME  key name; each name is its own streamer (default "stream")
#   SP_STREAM_SIZE  test pattern size      (default 1280x720)
#   SP_STREAM_FPS   test pattern rate      (default 30)
#   SP_STREAM_KBPS  video bitrate in kbit/s (default 2500)
#   SP_STREAM_TONE  test tone in Hz        (default 440)
#   SP_STREAM_COPY  1 = push a file as it is, without re-encoding (H.264 without
#                   B-frames + AAC). Cheap enough to push several at once.
#
# Uses the host ffmpeg when it works, else ffmpeg in Docker.
#
# The stream key is a random secp256k1 private key in multibase base58btc ("z…"),
# which the node turns into a did:key streamer; --wide-open lets any key ingest.
# It is kept in infra/data/stream.key so the streamer DID stays the same across runs.
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p data
NAME="${SP_STREAM_NAME:-stream}"
[[ "$NAME" =~ ^[A-Za-z0-9_-]+$ ]] || { echo "SP_STREAM_NAME may only use letters, digits, - and _" >&2; exit 2; }
SIZE="${SP_STREAM_SIZE:-1280x720}"
FPS="${SP_STREAM_FPS:-30}"
KBPS="${SP_STREAM_KBPS:-2500}"
TONE="${SP_STREAM_TONE:-440}"
KEY_FILE="data/$NAME.key"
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
  docker_args=(docker run --rm -i --name "sp-tvos-push-$NAME")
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
  input=(-re -f lavfi -i "testsrc2=size=$SIZE:rate=$FPS,noise=alls=12:allf=t"
         -re -f lavfi -i "sine=frequency=$TONE:sample_rate=48000")
fi
codec=(-c:v libx264 -preset veryfast -tune zerolatency -profile:v main -pix_fmt yuv420p
       -g "$((FPS * 2))" -keyint_min "$((FPS * 2))" -sc_threshold 0
       -b:v "${KBPS}k" -maxrate "${KBPS}k" -bufsize "$((KBPS * 2))k"
       -c:a aac -b:a 128k -ar 48000 -ac 2)
[[ "${SP_STREAM_COPY:-0}" == 1 ]] && codec=(-c copy)
echo "pushing to rtmp://$HOST:1935/live/<key in infra/$KEY_FILE> — Ctrl-C to stop"
echo "find its DID with: infra/node.sh status"
if (( ${#docker_args[@]} )); then docker_args+=("$FFMPEG_IMAGE"); else docker_args=(ffmpeg); fi
exec "${docker_args[@]}" -hide_banner -loglevel warning "${input[@]}" \
  "${codec[@]}" \
  -f flv "$URL"
