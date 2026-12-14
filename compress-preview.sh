#!/bin/bash
# Compress a preview video before sharing it to the Muse Talk room.
# Bandwidth rule: previews only need 480p; final/master files
# are NOT compressed and not uploaded to the media bucket unless asked.
# Usage: compress-preview.sh <input.mp4> [output.mp4]
set -euo pipefail
in="${1:?usage: compress-preview.sh <input.mp4> [output.mp4]}"
[ -f "$in" ] || { echo "ERR: file not found: $in" >&2; exit 1; }
base="$(basename "$in")"; stem="${base%.*}"
out="${2:-$(dirname "$in")/${stem}-preview480.mp4}"
# Max width 480, even height; portrait 720x1280 -> 480x854.
ffmpeg -y -v error -i "$in" \
  -vf "scale='min(480,iw)':-2" \
  -c:v libx264 -preset medium -crf 28 -pix_fmt yuv420p -r 30 \
  -c:a aac -b:a 96k -movflags +faststart \
  "$out"
in_sz=$(stat -c%s "$in"); out_sz=$(stat -c%s "$out")
echo "preview: $out"
echo "size: $in_sz -> $out_sz bytes"
