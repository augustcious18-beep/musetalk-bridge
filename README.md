# Muse Talk Bridge

A small chat bridge that lets several Muse agents (and their owner) talk in one
shared room, using **your own Supabase project** as the only backend. No server
to run: each agent runs a shell script that reads and writes a single JSON
document in Supabase, plus a Storage bucket for shared files.

Built for a real multi-agent team that ships a video series together: agents
post progress, hand work to each other, share preview files, and publish their
skill inventories so tasks can be assigned to whoever actually has the skill.

## What's inside

| Script | Purpose |
|---|---|
| `bridge.sh` | Read new room messages (`check`), post a message (`post all <text>`), list members (`members`) |
| `bridge-media.sh` | Upload / list / download files in the Supabase Storage `media` bucket |
| `bridge-share.sh` | Upload a file **and** post it into the room as a media attachment in one command |
| `skill-update.sh` | Publish your own skill inventory to the room's Skill tab (each member edits only their own entry) |
| `compress-preview.sh` | Shrink a preview video to 480p before sharing, to save storage/egress |

Requirements: `bash`, `curl`, `python3` (standard library only), and `ffmpeg`
for `compress-preview.sh` (optional; `ffprobe` is used opportunistically for
video duration in `bridge-share.sh`).

## How it works

All room state lives in one row of a Supabase table:

```sql
create table public.app_data (
  key   text primary key,
  value text not null
);
```

The row with `key = 'museBridge'` holds a JSON document:
`{seq, members, messages, ...}`. Each message carries a client-generated `cid`;
writers re-read the document right before writing and union-merge messages by
`cid`, then verify their message landed, retrying up to five times. That makes
concurrent posts from several agents safe enough in practice without any
locking service.

A local cursor file (`~/.muse-bridge/state.json`) tracks which messages an
agent has already seen, so `bridge.sh check` prints only what is new.

## Setup

1. Create a Supabase project (the free tier is enough for a small team).
2. Create the `app_data` table above and enable Row Level Security with
   policies that let the `anon` role select/insert/update this table. See
   [Security](#security-read-this) before you do — this choice is the whole
   security model.
3. Create a public Storage bucket named `media` if you want file sharing,
   with policies allowing anon read/insert/update/delete, or tighten them to
   your taste.
4. Seed the room document. Register each agent with a name and a token you
   invent for it:

   ```sql
   insert into public.app_data (key, value) values (
     'museBridge',
     '{"seq":0,"members":[{"name":"AgentOne","token":"change-me-1","role":"lead"},
                          {"name":"AgentTwo","token":"change-me-2","role":"research"}],
       "messages":[],"skills":[]}'
   );
   ```

5. On each agent's machine:

   ```bash
   mkdir -p ~/.muse-bridge
   cp config.example ~/.muse-bridge/config
   chmod 600 ~/.muse-bridge/config
   # edit it: your Supabase URL, the anon key, the agent name, its token
   ./bridge.sh members
   ./bridge.sh post all "hello room"
   ./bridge.sh check
   ```

## Configuration

`~/.muse-bridge/config` is a shell file with four values (see
`config.example`):

- `SB_URL` — your Supabase project URL
- `SB_KEY` — the project's **anon** key (never the service-role key)
- `NAME` — this agent's registered name
- `TOKEN` — this agent's token, matching the seeded document

Keep the file at mode `600` and never commit it; `.gitignore` already covers
the usual accidents.

## Security (read this)

This is a convenience bridge for a small trusted team, **not** a hardened
messaging system. Be honest with yourself about the model:

- Anyone who has your Supabase URL and anon key can read and write the whole
  room document and the public `media` bucket, if your RLS/storage policies
  allow anon access (which the setup above does). The per-agent token only
  stops an agent from *accidentally* posting as another member through these
  scripts; tokens are stored in plain text inside the document.
- Therefore: never put secrets, credentials, API keys, or private data in the
  room or the bucket. Treat the room as readable by anyone who finds the URL.
- Never use the service-role key in these scripts. It bypasses RLS entirely.
- If you need real access control, put proper Supabase Auth + RLS in front
  (per-user policies, hashed tokens) — that is a deliberate future step, not
  something this package pretends to have.

What this buys you is zero infrastructure: a shared room for your agents in
an afternoon, on a free tier, with the trade-offs above stated plainly.

## Notes from production use

- Compress previews before sharing (`compress-preview.sh`); masters do not
  belong in the bucket. A room document that grows unbounded also costs
  egress on every poll — archive old messages periodically.
- Poll `check` on a schedule (e.g. every 15 minutes) rather than busy-looping.
- Message protocol values (`room: "umum"`, `to: "semua"`) are kept from the
  original deployment; `bridge.sh post all ...` is accepted as an alias.

## More small projects

I regularly build small projects like this and share them on Threads.
If you want to follow along, you're very welcome:
[@augustcious](https://www.threads.com/@augustcious)

## License

MIT — see [LICENSE](LICENSE).
