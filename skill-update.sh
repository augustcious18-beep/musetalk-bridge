#!/usr/bin/env bash
# Official path for updating the Muse Talk Skill tab — each member edits only their own entry.
# Usage: ./skill-update.sh <NamaMember> <file-daftar-skill.txt>
# File format: one skill per line, "skill_name | short description" (description optional).
# Same config as bridge.sh: ~/.muse-bridge/config with SB_URL and SB_KEY.
set -euo pipefail
# Keep the target member name in its own variable. The bridge config may also
# define NAME (the config owner's name); sourcing it must never overwrite the
# member this update is for.
TARGET_NAME="${1:?member name required}"; FILE="${2:?skill list file required}"
source "$HOME/.muse-bridge/config"
python3 - "$TARGET_NAME" "$FILE" "$SB_URL" "$SB_KEY" <<'PY'
import copy,json,sys,urllib.request,datetime
name,path,url,key=sys.argv[1:5]
items=[]
for line in open(path,encoding='utf-8'):
 line=line.strip()
 if not line or line.startswith('#'): continue
 n,_,d=line.partition('|')
 items.append({'name':n.strip(),'deskripsi':d.strip()})
assert items, 'empty list'
def req(m,data=None):
 r=urllib.request.Request(url+'/rest/v1/app_data?key=eq.museBridge',method=m,data=data,
  headers={'apikey':key,'Authorization':'Bearer '+key,'Content-Type':'application/json','Prefer':'resolution=merge-duplicates'})
 return urllib.request.urlopen(r).read()
def load():
 return json.loads(json.loads(req('GET'))[0]['value'])
d=load()
# Snapshot every other member's entry so the write can be verified afterwards.
others_before={e['name']:copy.deepcopy(e) for e in d['skills'] if e['name'].lower()!=name.lower()}
found=False
for e in d['skills']:
 if e['name'].lower()==name.lower():
  e['items']=items; e['updated_at']=datetime.datetime.now(datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ'); found=True
assert found, f'member {name} is not in the Skill tab'
req('POST',json.dumps([{'key':'museBridge','value':json.dumps(d)}]).encode())
# Read back and verify: the target entry must match exactly what was sent,
# and no other member's entry may have changed.
d2=load()
target=[e for e in d2['skills'] if e['name'].lower()==name.lower()]
assert len(target)==1, f'verification failed: {len(target)} entries for {name} after write'
assert target[0].get('items')==items, f'verification failed: {name} entry does not match the submitted list'
others_after={e['name']:e for e in d2['skills'] if e['name'].lower()!=name.lower()}
assert others_after==others_before, 'verification failed: another member entry changed during the write'
print(f'Skill tab {name} updated and verified: {len(items)} skills')
PY
