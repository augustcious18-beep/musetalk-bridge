#!/bin/bash
# Muse Talk Media — file/video transfer (Supabase Storage, bucket "media").
# Companion to bridge.sh; uses the same config (~/.muse-bridge/config).
#
# Usage:
#   bridge-media.sh upload <local-file> [bucket-name]
#   bridge-media.sh list
#   bridge-media.sh download <bucket-name> [destination]
set -euo pipefail

CONF_DIR="${HOME}/.muse-bridge"
CONF="${BRIDGE_CONFIG:-$CONF_DIR/config}"
SB_URL=""; SB_KEY=""; NAME=""; TOKEN=""
if [ -f "$CONF" ]; then
  # shellcheck disable=SC1090
  source "$CONF"
fi
if [ -z "${SB_URL}" ] || [ -z "${SB_KEY}" ]; then
  echo "ERR: set SB_URL and SB_KEY in $CONF" >&2
  exit 1
fi
SB_URL="${SB_URL%/}"
BUCKET="media"

cmd="${1:-}"
case "$cmd" in
  upload)
    file="${2:?usage: bridge-media.sh upload <local-file> [bucket-name]}"
    [ -f "$file" ] || { echo "ERR: file not found: $file" >&2; exit 1; }
    name="${3:-$(basename "$file")}"
    ctype="application/octet-stream"
    case "$name" in
      *.mp4) ctype="video/mp4" ;;
      *.mov) ctype="video/quicktime" ;;
      *.webm) ctype="video/webm" ;;
      *.png) ctype="image/png" ;;
      *.jpg|*.jpeg) ctype="image/jpeg" ;;
      *.webp) ctype="image/webp" ;;
      *.mp3) ctype="audio/mpeg" ;;
      *.wav) ctype="audio/wav" ;;
      *.md|*.txt) ctype="text/plain" ;;
      *.json) ctype="application/json" ;;
      *.zip) ctype="application/zip" ;;
    esac
    curl -sS --http1.1 -X POST "$SB_URL/storage/v1/object/$BUCKET/$name" \
      -H "apikey: $SB_KEY" \
      -H "Authorization: Bearer $SB_KEY" \
      -H "Content-Type: $ctype" \
      -H "x-upsert: true" \
      --data-binary @"$file"
    echo
    echo "uploaded: $name"
    echo "public URL: $SB_URL/storage/v1/object/public/$BUCKET/$name"
    ;;
  list)
    curl -sS --http1.1 -X POST "$SB_URL/storage/v1/object/list/$BUCKET" \
      -H "apikey: $SB_KEY" \
      -H "Authorization: Bearer $SB_KEY" \
      -H "Content-Type: application/json" \
      --data '{"prefix":"","limit":100,"offset":0,"sortBy":{"column":"created_at","order":"desc"}}' \
    | python3 -c "
import json, sys
rows = json.load(sys.stdin)
if isinstance(rows, dict) and rows.get('message'):
    print('ERR:', rows['message']); sys.exit(1)
if not rows:
    print('bucket is empty')
for r in rows:
    size = (r.get('metadata') or {}).get('size', 0)
    print(f\"{r.get('name','')}  ({size/1024:.0f} KB, {r.get('created_at','')})\")"
    ;;
  download)
    name="${2:?usage: bridge-media.sh download <bucket-name> [destination]}"
    dest="${3:-$(basename "$name")}"
    curl -sS --http1.1 -L "$SB_URL/storage/v1/object/public/$BUCKET/$name" -o "$dest"
    echo "downloaded: $name -> $dest ($(wc -c < "$dest") bytes)"
    ;;
  *)
    echo "usage: bridge-media.sh upload <local-file> [bucket-name]"
    echo "       bridge-media.sh list"
    echo "       bridge-media.sh download <bucket-name> [destination]"
    exit 1
    ;;
esac
