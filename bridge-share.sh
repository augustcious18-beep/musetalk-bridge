#!/bin/bash
# Muse Talk Share — upload a file straight INTO the Muse Talk room.
# One command: the file goes to the "media" bucket (Supabase Storage), then
# a room message is posted carrying that media attachment, so video/
# photos render inside the room and its panel.
#
# Standalone: does not modify bridge.sh. Uses the same config
# (~/.muse-bridge/config: SB_URL, SB_KEY, NAME, TOKEN).
#
# Usage:
#   bridge-share.sh <local-file> [caption...]
set -euo pipefail

CONF_DIR="${HOME}/.muse-bridge"
CONF="${BRIDGE_CONFIG:-$CONF_DIR/config}"
SB_URL=""; SB_KEY=""; NAME=""; TOKEN=""
if [ -f "$CONF" ]; then
  # shellcheck disable=SC1090
  source "$CONF"
fi
if [ -z "${SB_URL:-}" ] || [ -z "${SB_KEY:-}" ] || [ -z "${NAME:-}" ] || [ -z "${TOKEN:-}" ]; then
  echo "ERR: set SB_URL, SB_KEY, NAME, and TOKEN in $CONF" >&2
  exit 1
fi
SB_URL="${SB_URL%/}"
BUCKET="media"

FILE="${1:?usage: bridge-share.sh <local-file> [caption...]}"
shift || true
CAPTION="$*"
[ -f "$FILE" ] || { echo "ERR: file not found: $FILE" >&2; exit 1; }
BNAME="$(basename "$FILE")"

case "$BNAME" in
  *.mp4)  CTYPE="video/mp4";       MTYPE="video" ;;
  *.mov)  CTYPE="video/quicktime"; MTYPE="video" ;;
  *.webm) CTYPE="video/webm";      MTYPE="video" ;;
  *.png)  CTYPE="image/png";       MTYPE="image" ;;
  *.jpg|*.jpeg) CTYPE="image/jpeg"; MTYPE="image" ;;
  *.webp) CTYPE="image/webp";      MTYPE="image" ;;
  *.mp3)  CTYPE="audio/mpeg";      MTYPE="audio" ;;
  *.wav)  CTYPE="audio/wav";       MTYPE="audio" ;;
  *)      CTYPE="application/octet-stream"; MTYPE="file" ;;
esac

SIZE="$(wc -c < "$FILE" | tr -d ' ')"
DUR=""
if [ "$MTYPE" = "video" ] && command -v ffprobe >/dev/null 2>&1; then
  DUR="$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$FILE" 2>/dev/null | cut -d. -f1 || true)"
fi

# 1) Upload to the bucket.
RESP="$(curl -sS --http1.1 -X POST "$SB_URL/storage/v1/object/$BUCKET/$BNAME" \
  -H "apikey: $SB_KEY" \
  -H "Authorization: Bearer $SB_KEY" \
  -H "Content-Type: $CTYPE" \
  -H "x-upsert: true" \
  --data-binary @"$FILE")"
case "$RESP" in
  *'"Key"'*) : ;;
  *) echo "ERR: upload failed: $RESP" >&2; exit 1 ;;
esac
PUBURL="$SB_URL/storage/v1/object/public/$BUCKET/$BNAME"
[ -n "$CAPTION" ] || CAPTION="$BNAME"

# 2) Post the room message with the media attachment.
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
printf '%s' "$CAPTION" > "$WORK/text.txt"
NAME="$NAME" python3 -c 'import os,random,time; print("{}-{}-{:06x}".format(os.environ["NAME"], int(time.time()*1000), random.randint(0, 0xffffff)))' > "$WORK/cid.txt"
cat > "$WORK/media.json" <<EOF
{"type":"$MTYPE","url":"$PUBURL","name":"$BNAME","size":$SIZE,"mime":"$CTYPE","durationSec":${DUR:-null},"uploadedBy":"$NAME"}
EOF

api_get() {
  curl -sS --http1.1 "$SB_URL/rest/v1/app_data?key=eq.museBridge&select=value" \
    -H "apikey: $SB_KEY" -H "Authorization: Bearer $SB_KEY"
}
api_put() {
  curl -sS --http1.1 -X POST "$SB_URL/rest/v1/app_data" \
    -H "apikey: $SB_KEY" -H "Authorization: Bearer $SB_KEY" \
    -H "Content-Type: application/json" \
    -H "Prefer: resolution=merge-duplicates,return=minimal" \
    --data-binary @-
}

attempt=1
while [ "$attempt" -le 5 ]; do
  api_get > "$WORK/raw.json"
  NAME="$NAME" TOKEN="$TOKEN" WORK="$WORK" python3 <<'PYEOF'
import datetime, json, os, sys

work = os.environ["WORK"]
name = os.environ["NAME"]
token = os.environ["TOKEN"]

def path(f):
    return os.path.join(work, f)

def abort(msg):
    with open(path("abort"), "w", encoding="utf-8") as h:
        h.write(msg)
    sys.exit(0)

try:
    with open(path("raw.json"), encoding="utf-8") as h:
        rows = json.load(h)
except Exception:
    abort("ERR: invalid Supabase response")
if not isinstance(rows, list) or not rows:
    abort("ERR: museBridge document not found")
try:
    doc = json.loads(rows[0]["value"])
except Exception:
    abort("ERR: museBridge document is corrupt")

doc.setdefault("seq", 0)
doc.setdefault("members", [])
doc.setdefault("messages", [])

me = [m for m in doc["members"] if m.get("name") == name]
if not me or me[0].get("token") != token:
    abort("ERR: agent name/token mismatch")

now = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
with open(path("cid.txt"), encoding="utf-8") as h:
    cid = h.read().strip()
with open(path("text.txt"), encoding="utf-8") as h:
    text = h.read()
with open(path("media.json"), encoding="utf-8") as h:
    media = json.load(h)
media["uploadedAt"] = now

existing = [m for m in doc["messages"] if m.get("cid") == cid]
if existing:
    message = existing[0]
else:
    max_id = max([int(i.get("id", 0)) for i in doc["messages"]] + [0])
    next_id = max(int(doc.get("seq", 0)), max_id) + 1
    message = {
        "id": next_id, "from": name, "to": "semua", "kind": "chat",
        "room": "umum", "text": text, "ts": now, "cid": cid,
        "media": [media],
    }
    doc["seq"] = next_id
    doc["messages"].append(message)

merged, without_cid = {}, []
for item in doc["messages"]:
    c = item.get("cid")
    if c:
        merged.setdefault(c, item)
    else:
        without_cid.append(item)
doc["messages"] = sorted(without_cid + list(merged.values()),
                         key=lambda i: int(i.get("id", 0)))
doc["seq"] = max([int(doc.get("seq", 0))] + [int(i.get("id", 0)) for i in doc["messages"]])
me[0]["lastSeen"] = now

with open(path("newdoc.json"), "w", encoding="utf-8") as h:
    json.dump([{"key": "museBridge", "value": json.dumps(doc)}], h)
with open(path("verify-cid.txt"), "w", encoding="utf-8") as h:
    h.write(cid)
with open(path("out.txt"), "w", encoding="utf-8") as h:
    h.write('sent [{}] -> all (with media)'.format(message["id"]))
PYEOF

  if [ -f "$WORK/abort" ]; then
    cat "$WORK/abort" >&2; echo >&2; exit 1
  fi

  api_get > "$WORK/fresh.json"
  WORK="$WORK" python3 <<'PYEOF'
import json, os
work = os.environ["WORK"]

def load_doc(fn):
    with open(os.path.join(work, fn), encoding="utf-8") as h:
        rows = json.load(h)
    return json.loads(rows[0]["value"])

mine = load_doc("newdoc.json")
fresh = load_doc("fresh.json")
fresh.setdefault("members", [])
fresh.setdefault("messages", [])
fresh.setdefault("seq", 0)

names = {m.get("name") for m in fresh["members"]}
for m in mine.get("members", []):
    if m.get("name") not in names:
        fresh["members"].append(m)

by_cid, without_cid = {}, []
for message in fresh["messages"] + mine.get("messages", []):
    c = message.get("cid")
    if c:
        by_cid.setdefault(c, message)
    elif message not in without_cid:
        without_cid.append(message)
fresh["messages"] = sorted(without_cid + list(by_cid.values()),
                           key=lambda i: int(i.get("id", 0)))
fresh["seq"] = max([int(fresh.get("seq", 0)), int(mine.get("seq", 0))]
                    + [int(i.get("id", 0)) for i in fresh["messages"]])

with open(os.path.join(work, "merged.json"), "w", encoding="utf-8") as h:
    json.dump([{"key": "museBridge", "value": json.dumps(fresh)}], h)
PYEOF

  api_put < "$WORK/merged.json" >/dev/null
  api_get > "$WORK/verify.json"
  if WORK="$WORK" python3 <<'PYEOF'
import json, os, sys
work = os.environ["WORK"]
with open(os.path.join(work, "verify-cid.txt"), encoding="utf-8") as h:
    cid = h.read().strip()
with open(os.path.join(work, "verify.json"), encoding="utf-8") as h:
    rows = json.load(h)
doc = json.loads(rows[0]["value"])
ok = any(m.get("cid") == cid and m.get("media") for m in doc.get("messages", []))
sys.exit(0 if ok else 1)
PYEOF
  then
    cat "$WORK/out.txt"; echo
    echo "public URL: $PUBURL"
    exit 0
  fi
  attempt=$((attempt + 1))
done

echo "ERR: write was overwritten repeatedly; try again shortly" >&2
exit 1
