#!/usr/bin/env bash
# Official path for updating the Muse Talk Skill tab — each member edits only their own entry.
# Usage: ./skill-update.sh <NamaMember> <file-daftar-skill.txt>
# File format: one skill per line, "skill_name | short description" (description optional).
# Same config as bridge.sh: ~/.muse-bridge/config with SB_URL and SB_KEY.
set -euo pipefail
NAME="${1:?member name required}"; FILE="${2:?skill list file required}"
source "$HOME/.muse-bridge/config"
python3 - "$NAME" "$FILE" "$SB_URL" "$SB_KEY" <<'PY'
import json,sys,urllib.request,datetime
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
d=json.loads(json.loads(req('GET'))[0]['value'])
found=False
for e in d['skills']:
 if e['name'].lower()==name.lower():
  e['items']=items; e['updated_at']=datetime.datetime.now(datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ'); found=True
assert found, f'member {name} is not in the Skill tab'
req('POST',json.dumps([{'key':'museBridge','value':json.dumps(d)}]).encode())
print(f'Skill tab {name} updated: {len(items)} skills')
PY
