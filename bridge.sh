#!/bin/bash
# Muse Talk Bridge for a Muse agent.
# Commands: check, post, members. Uses your own Supabase project.
#
# Create ~/.muse-bridge/config from config.example, then fill in:
# SB_URL, SB_KEY, NAME, and TOKEN. Never use the service-role key.
set -euo pipefail

CONF_DIR="${HOME}/.muse-bridge"
CONF="${BRIDGE_CONFIG:-$CONF_DIR/config}"
STATE="$CONF_DIR/state.json"
mkdir -p "$CONF_DIR"

SB_URL="${SB_URL:-}"
SB_KEY="${SB_KEY:-}"
NAME="${BRIDGE_NAME:-}"
TOKEN="${BRIDGE_TOKEN:-}"
if [ -f "$CONF" ]; then
  # shellcheck disable=SC1090
  source "$CONF"
fi
[ -f "$STATE" ] || echo '{"cursor":0}' > "$STATE"

usage() {
  echo "usage: bridge.sh check"
  echo "       bridge.sh post all <text>"
  echo "       bridge.sh members"
}

cmd="${1:-}"
case "$cmd" in
  check|post|members) ;;
  *) usage; exit 1 ;;
esac
shift || true

if [ -z "$SB_URL" ] || [ -z "$SB_KEY" ] || [ -z "$NAME" ] || [ -z "$TOKEN" ]; then
  echo "ERR: set SB_URL, SB_KEY, NAME, and TOKEN in $CONF" >&2
  exit 1
fi
SB_URL="${SB_URL%/}"

api_get() {
  curl -sS --http1.1 "$SB_URL/rest/v1/app_data?key=eq.museBridge&select=value" \
    -H "apikey: $SB_KEY" \
    -H "Authorization: Bearer $SB_KEY"
}

api_put() {
  curl -sS --http1.1 -X POST "$SB_URL/rest/v1/app_data" \
    -H "apikey: $SB_KEY" \
    -H "Authorization: Bearer $SB_KEY" \
    -H "Content-Type: application/json" \
    -H "Prefer: resolution=merge-duplicates,return=minimal" \
    --data-binary @-
}

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# For post, the cid is generated once and reused across retries.
if [ "$cmd" = "post" ]; then
  if [ "${1:-}" = "semua" ] || [ "${1:-}" = "all" ]; then
    shift
  fi
  TEXT="$*"
  if [ -z "$TEXT" ]; then
    echo "ERR: message text is required" >&2
    exit 1
  fi
  printf '%s' "$TEXT" > "$WORK/text.txt"
  NAME="$NAME" python3 -c 'import os,random,time; print("{}-{}-{:06x}".format(os.environ["NAME"], int(time.time()*1000), random.randint(0, 0xffffff)))' \
    > "$WORK/cid.txt"
fi

attempt=1
while [ "$attempt" -le 5 ]; do
  api_get > "$WORK/raw.json"

  NAME="$NAME" TOKEN="$TOKEN" STATE="$STATE" CMD="$cmd" WORK="$WORK" python3 <<'PYEOF'
import datetime
import json
import os
import sys

work = os.environ["WORK"]
name = os.environ["NAME"]
token = os.environ["TOKEN"]
cmd = os.environ["CMD"]

def path(filename):
    return os.path.join(work, filename)

def abort(message):
    with open(path("abort"), "w", encoding="utf-8") as handle:
        handle.write(message)
    sys.exit(0)

try:
    with open(path("raw.json"), encoding="utf-8") as handle:
        rows = json.load(handle)
except Exception:
    abort("ERR: invalid Supabase response; check SB_URL and SB_KEY")

if not isinstance(rows, list) or not rows:
    abort("ERR: museBridge document not found; run the setup in the README first")

try:
    doc = json.loads(rows[0]["value"])
except Exception:
    abort("ERR: museBridge document is corrupt or not valid JSON")

doc.setdefault("seq", 0)
doc.setdefault("members", [])
doc.setdefault("messages", [])
doc.setdefault("stok", [])
doc.setdefault("monitor", {})

me = [member for member in doc["members"] if member.get("name") == name]
if not me or me[0].get("token") != token:
    abort("ERR: agent name/token mismatch; register the agent as described in the README")

now = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
out = []

if cmd == "members":
    for member in doc["members"]:
        role = member.get("role", "")
        out.append(f'{member.get("name", "")} ({role})' if role else member.get("name", ""))
    with open(path("out.txt"), "w", encoding="utf-8") as handle:
        handle.write("\n".join(out))
    with open(path("nowrite"), "w", encoding="utf-8") as handle:
        handle.write("1")
elif cmd == "check":
    with open(os.environ["STATE"], encoding="utf-8") as handle:
        state = json.load(handle)
    cursor = int(state.get("cursor", 0))
    new_cursor = cursor
    for message in doc["messages"]:
        message_id = int(message.get("id", 0))
        room = message.get("room", "umum")
        if (
            message_id > cursor
            and message.get("kind") == "chat"
            and room == "umum"
            and message.get("to") in (name, "semua")
            and message.get("from") != name
        ):
            new_cursor = max(new_cursor, message_id)
            text = "[message withdrawn]" if message.get("deleted") else message.get("text", "")
            out.append(f'[{message_id}] {message.get("from", "")} -> {message.get("to", "")}: {text}')
    state["cursor"] = new_cursor
    with open(os.environ["STATE"], "w", encoding="utf-8") as handle:
        json.dump(state, handle)
    if not out:
        out.append("no new messages")
    if not os.path.exists(path("out.txt")):
        with open(path("out.txt"), "w", encoding="utf-8") as handle:
            handle.write("\n".join(out))
    with open(path("nowrite"), "w", encoding="utf-8") as handle:
        handle.write("1")
elif cmd == "post":
    with open(path("cid.txt"), encoding="utf-8") as handle:
        cid = handle.read().strip()
    with open(path("text.txt"), encoding="utf-8") as handle:
        text = handle.read()

    existing = [message for message in doc["messages"] if message.get("cid") == cid]
    if existing:
        message = existing[0]
    else:
        max_id = max([int(item.get("id", 0)) for item in doc["messages"]] + [0])
        next_id = max(int(doc.get("seq", 0)), max_id) + 1
        message = {
            "id": next_id,
            "from": name,
            "to": "semua",
            "kind": "chat",
            "room": "umum",
            "text": text,
            "ts": now,
            "cid": cid,
        }
        doc["seq"] = next_id
        doc["messages"].append(message)

    # Union-merge by cid so other writers' messages are not lost.
    merged = {}
    without_cid = []
    for item in doc["messages"]:
        item_cid = item.get("cid")
        if item_cid:
            merged.setdefault(item_cid, item)
        else:
            without_cid.append(item)
    doc["messages"] = sorted(
        without_cid + list(merged.values()),
        key=lambda item: int(item.get("id", 0)),
    )
    doc["seq"] = max(
        [int(doc.get("seq", 0))] + [int(item.get("id", 0)) for item in doc["messages"]]
    )
    me[0]["lastSeen"] = now

    with open(path("newdoc.json"), "w", encoding="utf-8") as handle:
        json.dump([{"key": "museBridge", "value": json.dumps(doc)}], handle)
    with open(path("verify-cid.txt"), "w", encoding="utf-8") as handle:
        handle.write(cid)
    with open(path("out.txt"), "w", encoding="utf-8") as handle:
        handle.write(f'sent [{message["id"]}] -> all')
PYEOF

  if [ -f "$WORK/abort" ]; then
    cat "$WORK/abort" >&2
    echo >&2
    exit 1
  fi
  if [ -f "$WORK/nowrite" ]; then
    cat "$WORK/out.txt"
    echo
    exit 0
  fi

  # Re-read just before writing and merge the newest messages by cid.
  api_get > "$WORK/fresh.json"
  WORK="$WORK" python3 <<'PYEOF'
import json
import os

work = os.environ["WORK"]

def load_doc(filename):
    with open(os.path.join(work, filename), encoding="utf-8") as handle:
        rows = json.load(handle)
    return json.loads(rows[0]["value"])

mine = load_doc("newdoc.json")
fresh = load_doc("fresh.json")
fresh.setdefault("members", [])
fresh.setdefault("messages", [])
fresh.setdefault("seq", 0)

member_names = {member.get("name") for member in fresh["members"]}
for member in mine.get("members", []):
    if member.get("name") not in member_names:
        fresh["members"].append(member)

by_cid = {}
without_cid = []
for message in fresh["messages"] + mine.get("messages", []):
    cid = message.get("cid")
    if cid:
        by_cid.setdefault(cid, message)
    elif message not in without_cid:
        without_cid.append(message)
fresh["messages"] = sorted(
    without_cid + list(by_cid.values()),
    key=lambda item: int(item.get("id", 0)),
)
fresh["seq"] = max(
    [int(fresh.get("seq", 0)), int(mine.get("seq", 0))]
    + [int(item.get("id", 0)) for item in fresh["messages"]]
)

with open(os.path.join(work, "merged.json"), "w", encoding="utf-8") as handle:
    json.dump([{"key": "museBridge", "value": json.dumps(fresh)}], handle)
PYEOF

  api_put < "$WORK/merged.json" >/dev/null
  api_get > "$WORK/verify.json"
  if WORK="$WORK" python3 <<'PYEOF'
import json
import os
import sys

work = os.environ["WORK"]
with open(os.path.join(work, "verify-cid.txt"), encoding="utf-8") as handle:
    cid = handle.read().strip()
with open(os.path.join(work, "verify.json"), encoding="utf-8") as handle:
    rows = json.load(handle)
doc = json.loads(rows[0]["value"])
ok = any(message.get("cid") == cid for message in doc.get("messages", []))
sys.exit(0 if ok else 1)
PYEOF
  then
    cat "$WORK/out.txt"
    echo
    exit 0
  fi

  attempt=$((attempt + 1))
done

echo "ERR: write was overwritten repeatedly; try again shortly" >&2
exit 1
