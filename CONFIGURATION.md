# Configuration reference

Everything in `config.yaml`, section by section. The shipped `config.example.yaml`
has the same structure with inline comments — this file explains the *why*.

**Secrets** are never written into `config.yaml` directly. Use `${ENV}`
placeholders that are resolved from `.env` at start (e.g.
`password: "${SOURCE_DB_PASSWORD}"`). Both `config.yaml` and `.env` are gitignored.

---

## `app`

```yaml
app:
  base_url: "https://cdr.example.com"
  secret_key: "${APP_SECRET_KEY}"
  timezone: "Europe/Berlin"
  session_lifetime_minutes: 0
  # cookie_secure: false
```

| Key | Meaning |
|-----|---------|
| `base_url` | **Required.** Public URL where users reach AstCDR. Also the base for the OIDC callback (`{base_url}/auth/callback`). Must match what the reverse proxy serves. |
| `secret_key` | Signs session cookies. Generate once: `openssl rand -hex 32`. Changing it logs everyone out. |
| `timezone` | IANA name. Controls how timestamps are displayed, how day boundaries for date filters are interpreted, and the timestamps in the container logs (a container does not inherit the host timezone — without this they would be UTC). |
| `session_lifetime_minutes` | `0` = no timeout (until logout / browser close). `>0` = auto-logout after N minutes of session age. |
| `cookie_secure` | Omit in production: `Secure` cookies are automatic when `base_url` is `https`. Set `false` **only** for a direct HTTP test without a TLS proxy. |

---

## `source_db` — the FreePBX database (READ ONLY)

```yaml
source_db:
  # socket: "/var/run/mysqld/mysqld.sock"
  host: "10.0.0.5"
  port: 3306
  name: "asteriskcdrdb"
  user: "cdrjournal_ro"
  password: "${SOURCE_DB_PASSWORD}"
```

- **Same host as FreePBX?** Uncomment `socket:` and point it at the MariaDB socket.
  This is the most robust option (no network, no `bind-address`/firewall juggling).
  The compose file already mounts the host socket into the ingest container.
- **Different host?** Remove/omit `socket:` and set `host`/`port`. MariaDB must
  listen on that address (`bind-address`) and the firewall must allow it.
- `user` is the read-only account from `setup-db-user.sh`. AstCDR only ever runs
  `SELECT` against `cdr` and `cel`.

---

## `cache_db` — the Postgres cache

```yaml
cache_db:
  host: "${CACHE_DB_HOST:-127.0.0.1}"
  port: ${CACHE_DB_PORT:-5432}
  name: "cdrjournal"
  user: "cdrjournal"
  password: "${CACHE_DB_PASSWORD}"
```

The bundled Postgres container. It runs **locally and listens on `127.0.0.1` only** —
it is never reachable from your network, and it needs no firewall rule. **Leave these
values as they are** and only set `CACHE_DB_PASSWORD` in `.env`. The cache is
rebuildable (see [UPGRADE.md](UPGRADE.md)); it holds the reconstructed journal plus
users and their preferences.

| Key | Meaning |
|-----|---------|
| `host` / `port` | Written as `${ENV}` on purpose, so the **same `config.yaml` works for both compose variants** (see below). Don't hardcode a host here. |
| `CACHE_DB_PORT` | Set it in `.env` **only if port 5432 is already taken** on this host (e.g. you already run a Postgres). The compose file and this config both follow that value. |

---

## Where AstCDR runs: host mode (default) vs. isolated

The default `docker-compose.yml` uses **`network_mode: host`**: the containers use the
machine's network stack directly — no Docker bridge, no NAT, no iptables rules. That is
the right choice when AstCDR runs **on the FreePBX itself**, which is the normal case:

- A **`fwconsole restart` can't cut AstCDR off the network.** It rewrites the firewall
  and wipes Docker's iptables chains; with host mode there are none to wipe.
- **The web port is governed by the FreePBX firewall.** A *published* Docker port is
  DNAT'd and bypasses the firewall completely — it stays reachable no matter what your
  zones say. In host mode it's an ordinary port and the firewall applies.

Which means the firewall now decides who reaches the UI. Clients whose network is in the
**Trusted** zone already have full access to every port — nothing to do. From any other
zone, assign the port:

> **Firewall → Custom Services → Create new Service**
> Name `AstCDR`, protocol **TCP**, single port **3000** (your `WEB_PORT`), zone **Local**

Only **one** inbound port is ever needed: the web UI. Postgres is loopback-only, and the
ingest worker listens on nothing at all.

### The isolated variant (optional)

`docker-compose.isolated.yml` keeps the classic Docker bridge network and publishes the
web port. **You don't need it for the normal setup** — it exists for two cases:

- AstCDR runs on a **different host** than the PBX (then reach the PBX database over
  TCP: use `source_db.host`/`port` instead of `source_db.socket`), or
- you deliberately don't want host mode (e.g. port 3000 or 5432 is already taken).

Use it by replacing the normal file:

```bash
mv docker-compose.yml docker-compose.host.yml
mv docker-compose.isolated.yml docker-compose.yml
docker compose up -d
```

Your `config.yaml` stays **unchanged** — the isolated compose points the cache at the
container network itself. Be aware of the trade-offs: the published port **bypasses**
the FreePBX firewall (put something in front of it), and if it runs on the PBX, a
firewall reload will cut the containers off until `systemctl restart docker` (see
[TROUBLESHOOTING.md](TROUBLESHOOTING.md)).

---

## `ingest` — how calls are read in

```yaml
ingest:
  interval_seconds: 15
  lookback_minutes: 10
  batch_size: 5000
  initial_backfill_days: 365
  backfill_chunk_days: 7
  max_open_call_minutes: 240
  heartbeat_stale_seconds: 120
```

| Key | Meaning |
|-----|---------|
| `interval_seconds` | How often the worker polls the PBX for new calls. |
| `lookback_minutes` | Overlap window re-read each cycle so late-arriving call legs are still merged. |
| `batch_size` | Rows fetched per query. |
| `initial_backfill_days` | On the **first** run, how far back to import the whole history. |
| `backfill_chunk_days` | The backfill is done in chunks of this size so it never blocks live ingest and the UI is usable quickly. |
| `max_open_call_minutes` | Longest call guaranteed to be captured in full. While a call is in progress the ingest holds its read window open at the call's start, so a call longer than `lookback_minutes` isn't lost when it ends. The cap stops a never-ending (leaked) channel from holding the window forever. Default 4 h covers normal calls; raise for very long conferences. |
| `heartbeat_stale_seconds` | After this long without an ingest run, the **Sync** badge in the web header switches to *offline* (data may be stale). Kept generous against the poll interval so a longer backfill chunk doesn't trigger a false *offline*. |

---

## `auth` — login

```yaml
auth:
  mode: "both"          # oidc | local | both
  oidc: { ... }
  local: { ... }
  password_policy: { ... }
```

`mode` picks which methods are offered: `local` (local accounts only), `oidc` (SSO
only), or `both`. OIDC also needs its own configuration. With `mode: "oidc"` the
username/password form is gone and local logins are refused — for emergency accounts and
for local users alike. The emergency account is not lost: if your IdP is down, set `mode:
"both"` on the server and run `docker compose up -d --force-recreate cdrj-web` — the
username/password form is back. This needs shell access to the server; if you want the
fallback without that step, keep `both`. Full OIDC walkthrough for Nextcloud/Authentik/Keycloak:
**[OIDC.md](OIDC.md)**.

### `auth.local` — emergency accounts

```yaml
  local:
    superadmin:
      - username: "admin"
        email: "admin@example.com"
        display_name: "Administrator"
        password_hash: "$2b$12$…"
```

- Entries here are **emergency accounts**: every one is a **superadmin** (may do
  everything). They cannot be changed in the app.
- **All other local users** are created in the app — *Admin → Users → + New user*, with
  roles to tick, see [USER-GUIDE.md → Users & roles](USER-GUIDE.md#users--roles). They
  live in the database, change their own password under *Account* and can use *Forgot
  password?* if a role grants it.
- Generate the hash: `docker compose run --rm cdrj-web python -m app.auth.local "MY-PASSWORD"`.
- Enter it **raw**, in quotes — **not** via `.env` (bcrypt hashes contain `$`).
- Login works by **username or email**. The `email` links this account to the same
  person's OIDC login (same email → same identity and preferences).
- Keep at least one emergency account even when using OIDC.
- The former keys `users` (with `role`) and `enabled` stop the start with a hint: rename
  `users` to `superadmin`, drop `role` and `enabled` (see
  [UPGRADE.md](UPGRADE.md#upgrading-from-1x-to-20)).

### `auth.password_policy` — passwords of local users

```yaml
  password_policy:
    min_length: 10      # at least this many characters
    min_upper: 1        # of them uppercase letters (0 = no requirement)
    min_digits: 1       # digits (0 = no requirement)
    min_special: 0      # special characters (0 = no requirement)
```

Applies whenever an admin sets a password and when users change or reset their own. The
forms show the rules. Passwords longer than 72 bytes are refused (bcrypt limit). After
**5 failed sign-ins** within 15 minutes (per login name and per address) each further
attempt has to wait, doubling from 2 seconds up to 5 minutes — there is no hard lockout.

**Forgot password** needs email (`email:` section) and `app.base_url` (the link in the
mail points there). The link on the sign-in page only appears once at least one role has
the right *Forgot password*. The link is valid for one hour and works once; at most one mail per
account every five minutes. Only local users whose roles have the right *Forgot password*
get one — never the emergency accounts.

---

## `trunks` — the trunk (Amt) column

```yaml
trunks:
  known: ["easybell", "telekom", "sipgate"]
  labels:
    telekom: "Telekom"
    easybell: "easybell"
  fallback_nonnumeric_is_trunk: true
```

| Key | Meaning |
|-----|---------|
| `known` | Your trunk names as they appear in the channel data. Used to detect which leg is the external trunk. |
| `labels` | Pretty display names per trunk (channel `Easybell` → shown as configured). |
| `fallback_nonnumeric_is_trunk` | If `true`, a non-numeric peer that isn't a known extension is treated as a trunk. Helps surface trunks you didn't list explicitly. |

---

## `geo` — country/city for external numbers

```yaml
geo:
  region: "DE"
  lang: "de"
```

Offline lookup via libphonenumber (no external calls). `region` is the default
country used to interpret nationally-formatted numbers (e.g. `0221…`); `lang`
sets the language of the location description (landline → city name). Drives the
optional "· Location" columns.

---

## `journal` — hide non-telephony events

```yaml
journal:
  hide:
    contexts: ["door-alle"]
    dst_values: []
```

Some dialplan events aren't real phone calls (door stations, paging, placeholder
destinations). List their `contexts` and/or destination `dst_values` here to hide
them. This is only the **starting value**: once an admin saves the rules under
*Settings → Ignored calls*, those (stored in the database) apply instead — including
combined rules such as `did=… from=… status=missed` (see the user guide). Rules take
effect during ingest: new calls immediately, existing ones after a cache rebuild. Hidden
calls stay findable with *Show hidden* in the journal.

---

## `stats` — statistics page

```yaml
stats:
  top_n: 10
```

| Key | Meaning |
|-----|---------|
| `top_n` | Number of rows in the **Top callers** and **Top destinations** lists on the Statistics page — one value for **both** lists, and it also applies to the statistics **PDF/CSV export**. Range **10–100**; values outside are clamped. Default `10`. |

---

## `email` — SMTP for warning notifications (optional)

Lets the app send cost, quota and admin warnings by email. Optional — omit the
block (or set `enabled: false`) to keep email off. Each recipient gets messages in
their own language.

```yaml
email:
  enabled: true
  host: "smtp.example.com"
  port: 587
  security: "tls"            # tls (STARTTLS) | ssl (implicit) | none
  username: "${SMTP_USER}"   # optional (relays without auth)
  password: "${SMTP_PASS}"   # via ${ENV}; keep secrets out of config.yaml
  from_email: "cdr@example.com"
  from_name: "Call Journal"
  timeout: 10
  admin_alert_to: []         # extra recipients for ADMIN error mails only
```

| Key | Meaning |
|-----|---------|
| `enabled` | Master switch. Email is active only when this is `true` **and** `host` and `from_email` are set. |
| `host` / `port` | Your SMTP server and port (typically 587 for STARTTLS, 465 for implicit SSL, 25 for none). |
| `security` | `tls` = STARTTLS, `ssl` = implicit TLS, `none` = unencrypted. Certificate validation is on for `tls`/`ssl`. |
| `username` / `password` | SMTP credentials. Optional — leave empty for relays that don't authenticate. Use `${ENV}` for the password. |
| `from_email` / `from_name` | Envelope sender and display name. |
| `timeout` | Connection timeout in seconds. A slow/dead server never stalls call ingest. |
| `admin_alert_to` | Extra static recipients that always get **admin error** mails, independent of the per-user checkboxes. Cost/quota mails are per-user only. |

**Admin error mails** fire on a state change (and a short "resolved" mail when it
clears): the data ingest going **offline**, the **source database** becoming
unreachable, **`costs.yaml`** having errors, or an **invalid/expired license**. They go
to admins who ticked *Errors and warnings* on their Account page, plus `admin_alert_to`.

**Recipients.** Each user's address comes from their account: OIDC users bring it
from the login, local users from `auth.local.users[].email`. Users choose which
warnings they want on the **Account** page (envelope icon in the header), which
also has a **Send test email** button to verify the setup. Warning thresholds
themselves are configured per trunk/zone in **[COSTS.md](COSTS.md)**
(`cost_warnings`, `contingent_warnings`).

---

## `ami` — codec & media capture (optional)

Asterisk does not store codecs anywhere in CDR or CEL — they only exist on the live
channel. With this block, the `cdrj-ami` container listens on the **Asterisk Manager
Interface** while calls run and records, per channel: the **codec**, whether Asterisk
**transcodes**, whether media (**SRTP**) and signaling (**TLS**) are encrypted, the
**media path**, the **voice quality** from the RTCP reports (data rate, packet loss,
jitter, round-trip time), and (admins only) the SIP Call-ID and addresses. The capture never
changes anything on the PBX — it only reads (`Getvar`). (The operator panel below uses the
same connection to operate calls — only with the extra write rights you grant it.) Omit the block (or set `enabled: false`)
and AstCDR behaves exactly as without the feature: no column, no detail block, the
container just idles.

> **Licensed version only.** Without a valid license the `ami` block is ignored — AstCDR
> behaves exactly as if it weren't configured, and the `cdrj-ami` log says *Codec capture
> requires a valid license*. Drop a license into `license/` and the capture starts on its
> own within a minute, no restart. See [LICENSE.md](LICENSE.md).

```yaml
ami:
  enabled: true
  host: "127.0.0.1"          # the FreePBX itself (host-mode compose)
  port: 5038
  username: "astcdr"
  password: "${AMI_PASSWORD}"   # via ${ENV}; keep secrets out of config.yaml
  # resample_delay_s: 2
  # late_resample_s: 10
  # ping_interval_s: 30
  # qos: true
```

| Key | Meaning |
|-----|---------|
| `enabled` | Master switch. Capture is active only when this is `true` **and** `host`, `username` and `password` are set. A missing `AMI_PASSWORD` in `.env` leaves it off. |
| `host` / `port` | Where the AMI listens. Host-mode compose (AstCDR on the PBX): `127.0.0.1`. Isolated compose: the PBX address, or `host.docker.internal` if the PBX is the Docker host. |
| `username` / `password` | The AMI user from FreePBX (below). Use `${ENV}` for the password. |
| `resample_delay_s` | Seconds until a channel is sampled a second time after joining a bridge — the transcoding path can settle a moment later. Default `2` (0.5–10). |
| `late_resample_s` | One more, later sample after joining a bridge. It catches a codec the provider renegotiates after the call is answered (e.g. answers with G.722, switches to PCMA a few seconds later); it is stored only if something changed. Default `10` (5–120), `0` turns it off. |
| `ping_interval_s` | Keepalive interval; an unanswered ping triggers a reconnect. Default `30` (5–300). |
| `qos` | Collect the voice quality from the RTCP reports. Default `true`; `false` records codecs only. |

**Create the AMI user in FreePBX** — *Settings → Asterisk Manager Users → Add Manager*:
- **Name** `astcdr`, a strong **secret** (that goes into `AMI_PASSWORD`).
- **Deny** `0.0.0.0/0.0.0.0`, **Permit** `127.0.0.1/255.255.255.255` (host mode). For the
  isolated compose, permit the Docker network instead (e.g. `172.16.0.0/255.240.0.0`).
- **Read:** `call` and `reporting` (`reporting` carries the RTCP reports for the voice
  quality). **Write:** only `reporting` — that is all `Getvar` needs. Do **not** grant
  `call` for write unless you use the operator panel ([below](#panel--operator-panel-optional-licensed-version)):
  it allows hanging up or redirecting calls.
- *Submit* and *Apply Config*.

Then apply it with `docker compose up -d --force-recreate`. The admin settings page
shows whether the listener is connected (see [USER-GUIDE.md](USER-GUIDE.md#settings)).

**What to expect:**
- Codecs exist only **while** a call runs, so there is **no history** — capture starts the
  moment the listener connects. Older calls simply show no codecs.
- No cache rebuild is needed. A rebuild does **not** delete codec data either (it can't
  be re-read from anywhere); data of calls that leave the journal is cleaned up
  automatically.
- Voice quality comes from the RTCP reports both sides exchange about every 5 seconds.
  Very short calls (no report yet) show none, the last seconds before hang-up are not
  covered, and an endpoint that sends no RTCP of its own leaves its side empty — AstCDR
  never fills gaps with zeros. Implausible round-trip times (some phones report broken
  timestamps) are discarded.
- If the listener is disconnected for a while, calls from that period show
  *Codec data not captured* instead of nothing. A rejected login is retried only every
  5 minutes, to keep failed attempts out of the PBX's security log (fail2ban).

## `panel` — operator panel (optional, licensed version)

A live view of the PBX: every extension with its state and current calls (partner,
duration, trunk), queues with waiting callers and members, trunks with their calls,
parking slots and conference rooms. It runs inside the `cdrj-ami` container on the **same
AMI connection and user** as the codec capture, so it needs the `ami` block above. See
[USER-GUIDE.md → Operator panel](USER-GUIDE.md#operator-panel).

```yaml
panel:
  enabled: true
  # meta_refresh_s: 300
  # voicemail_path: /var/spool/asterisk/voicemail
```

| Key | Meaning |
|-----|---------|
| `enabled` | Turns the panel on. Active only with a configured `ami` block and a valid license. |
| `meta_refresh_s` | How often the names of extensions, queues, conference rooms and parking lots are read from the FreePBX database. Default `300` (60–86400). |
| `voicemail_path` | Where the voicemail directory is found **inside the `cdrj-web` container**. Default `/var/spool/asterisk/voicemail` — matches the mount in `docker-compose.yml`, so normally leave it alone. |
| `recordings_path` | Where the call recordings are found inside `cdrj-web` (journal and panel). Default `/var/spool/asterisk/monitor` — matches the mount in `docker-compose.yml`. |

**Voicemail.** `docker-compose.yml` mounts the FreePBX voicemail directory
(`/var/spool/asterisk/voicemail`, or `VOICEMAIL_DIR` from `.env`) **read-only** into
`cdrj-web`: the panel lists and plays messages from there. Marking as heard, deleting and
forwarding go through AMI (`VoicemailMove` / `VoicemailRemove` / `VoicemailForward`, write
right `user`, Asterisk 20.5 or newer) — AstCDR never writes to the directory. FreePBX
keeps it readable for everyone (directories `775`, files `664`), so no extra permissions are
needed. With the isolated compose (AstCDR on another host) there is no voicemail directory
— the panel then shows a note instead of the messages.

**Call recordings.** `docker-compose.yml` mounts FreePBX's recordings
(`/var/spool/asterisk/monitor`, or `RECORDINGS_DIR`) into `cdrj-web` — **read-only** by
default, so recordings can be played and downloaded but not deleted. To allow deleting
from AstCDR set `RECORDINGS_MOUNT=rw` in `.env` and check `ASTERISK_GID` (the group id of
`asterisk`, `getent group asterisk`; FreePBX usually uses 995): the container joins that
group and may remove recordings — it never runs as root. Asterisk creates new day folders
with mode `755` (group may not write), so also set a default ACL once — see
TROUBLESHOOTING.md ("The folder of this recording is not writable"). Who may play, download, delete
or start recordings is set per role (see USER-GUIDE.md). AstCDR lists **all** recordings of
a call (one per file in the CDR); calls ingested by an older version show only the first —
run `./reset-cache.sh` once to rebuild them.

**Extend the AMI user** — *Settings → Asterisk Manager Users → astcdr*:
- **Read:** add `agent` (queue events) and `system` (registration events) — so: `call`,
  `reporting`, `agent`, `system`. Read rights only deliver events; they change nothing.
- **Write:** to **operate** calls from the panel (dial from your desk, hang up, transfer,
  park and unpark), add `originate`, `call`, `agent` and `user` — so: `reporting`,
  `originate`, `call`, `agent`, `user`. Without them the panel still shows everything, but
  every action is refused by Asterisk (the panel then says so). **Starting a recording**,
  switching **do-not-disturb / follow-me** (AstDB `DBPut`/`DBDel`) and **phone control for
  Yealink** (`PJSIPNotify`) from the panel additionally need write `system` — Asterisk files
  its `MixMonitor` action there. `system` is powerful (it also allows reloading or stopping Asterisk), so
  only add it if you want to start recordings from the panel; everything else works
  without it. The AMI user never needs `command` or `config`.
- **Check:** on every connection the panel asks Asterisk (`ListCommands`) which actions
  the AMI user may run. If something is missing, users with the right *Settings* see a
  yellow note at the top of the panel naming the missing write class and the panel
  functions it affects (e.g. *write right "system" — start / stop recording, toggle
  do-not-disturb / follow-me*); the `cdrj-ami` log has a warning too. Missing **read**
  classes cannot be queried this way — if queue or registration states don't update, check
  `agent` and `system` under Read.
- Who may operate what is still decided by AstCDR: the rights *Dial*, *Operate own
  extensions*, *Pickup*, *Operate other extensions* and *Listen in* / *Whisper* /
  *Barge in*, *Operate queues* and *Operate conferences* per role — own extensions for the
  first two (agents pause and log themselves in/out with just the panel right), otherwise
  only what the role may see. Logging in dynamic queue agents reads FreePBX's list of
  allowed dynamic agents from the Asterisk database (`DBGetTree`, covered by `reporting`);
  speed-dial numbers are looked up in the dialplan the same way (`ShowDialPlan`, also
  covered by `reporting`). Extensions can be protected from listening in under *Admin → Extensions*. Every action is recorded in
  the audit log.
- *Submit* and *Apply Config*, then `docker compose up -d --force-recreate`.

**Names (optional, recommended).** Queue, conference-room and parking-lot names, and the
names of extensions without a phone (e.g. a voicemail box), come from the FreePBX database.
Re-run `sudo ./setup-db-user.sh` (answer **Y** to keep the existing password — then it
only adds the missing grants and leaves `.env` alone) — it grants read access to exactly these columns
(never to password columns). For conference rooms this includes `userpin` and `adminpin`:
AstCDR only asks **whether** a room has a PIN (to decide who joins as leader and whether a
caller may be put into the room without the PIN prompt) — the PIN itself is never read or
stored. Without that grant every room counts as PIN-protected. Manually:
`GRANT SELECT (exten, description, userpin, adminpin) ON asterisk.meetme TO 'cdrjournal_ro'@'localhost';` Without it the panel shows
numbers instead of those names; extensions with a phone still get their name from Asterisk.
The same applies to **fax reception**: FreePBX names the fax recipient by its user ID, and
the panel looks up that user's default extension (column grant on `userman_users`: only
`id` and `default_extension`). Without that grant it falls back to an extension whose name
equals the fax recipient's name, if exactly one does.

**Who sees what** is set per role (right *Open panel* and the visibility fields), see
[USER-GUIDE.md → Users & roles](USER-GUIDE.md#users--roles).

**Auto-answer** (your own phone picks up by itself when you dial from the panel) is set up
under *Admin → Extensions*: header templates for the common phone vendors and a setting per
extension. No `config.yaml` key is needed. Actions travel from `cdrj-web` to `cdrj-ami`
through a small table in the AstCDR database (woken up instantly via PostgreSQL `NOTIFY`),
so no extra port or token is involved.

**Acrobits apps (Groundwire, Cloud Softphone).** In the background the Acrobits push
service holds the registration (user agent `Acrobits SPIPS`); in the foreground the app
registers itself as well. AstCDR treats both as **one** phone: the device list hides the
push entry while the app is registered, and dialing goes straight to the app. For
auto-answer pick *Call-Info* for the extension and switch on *Allow answer-after* in
Groundwire. When the app is only reachable through the push service (background), whether
it answers by itself is up to Acrobits and iOS.

---

## Phone control: answer and hold from the panel (licensed version)

Set up per extension under **Admin → Extensions** — the phone button in the table (grey =
nothing set up, green = set up). The dialog lists the devices currently registered on the
extension with their address and a suggested type; **Use** fills in the entry, you add the
token or password. One entry per phone; with several devices the panel controls the one
chosen next to *I'm at*. Users also need the right *Remote-control own phone* — only for
their **own** extensions.

| Phone | How | What you enter / set on the phone |
|---|---|---|
| **Yealink** (T4x/T5x …) | SIP NOTIFY sent **by Asterisk** (`Event: ACTION-URI`) — works behind NAT too | nothing; *Action URI* must be enabled on the phone (`features.action_uri.enable = 1`, the default). On first use the phone may ask *Allow remote control?* — confirm once on the phone, or set `features.show_action_uri_option = 0`. AMI write `system` needed (`PJSIPNotify`). Tested with T57W, T87W, AX83H and AX86R. **If the phone acknowledges the commands but does nothing** (seen on an AX86R with firmware 180.87.0.15): set `features.show_action_uri_option = 0`. The setting is not in the phone's web interface — import a configuration file with it (*Settings → Configuration → Import CFG Configuration File*) or add it to your provisioning template. |
| **Auerswald COMfortel D series** (firmware 1.4A+) | HTTPS action URL from `cdrj-ami` | IP/DNS name + token. On the phone: *Settings → Access*: enable *Allow Action URLs* and generate a token. |
| **Auerswald COMfortel 1400/2600/3600 IP** | HTTP action URL from `cdrj-ami` | IP/DNS name + the phone's web login (Digest). *Receive Action URLs* must be on (factory default). **Answer only** — these phones have no hold, so the panel shows no hold button for them. |
| **SIP NOTIFY talk/hold** (e.g. Acrobits Groundwire, Poly — also any phone AstCDR does not recognise) | SIP NOTIFY sent **by Asterisk into the running call** (`Event: talk` = answer / resume, `Event: hold` = hold; AMI `PJSIPNotify` with `Channel`) | *Recognise the device by*: part of its user agent (pre-filled by **Use**, e.g. `Acrobits SPIPS`; empty = any device of the extension). The phone must accept these NOTIFY messages — in Groundwire switch on processing of incoming NOTIFY messages with Event:talk/Event:hold. Needs no registration at the moment of the command (push apps). If several devices of the extension ring at once, all get the command; only those that understand it act. AMI write `system` needed. **Groundwire (tested):** answer works only while the app is in the foreground (in the background the call runs through Acrobits' push server, which does not pass the command on); hold and resume work only **once per call** — a second hold is ignored by the app (bug on Acrobits' side). |

- **Network:** for the two Auerswald types the `cdrj-ami` container connects **to the
  phone** — it must reach the phone's address (LAN or VPN). Yealink needs no direct
  connection, nor does *SIP NOTIFY talk/hold*.
- **Credentials** are stored encrypted (key derived from `app.secret_key`) and shown in the
  dialog (eye button) — only admins with the right *Settings* can open it.
- Answer only works while the call rings, hold only during a call, resume only while it is
  held — so the panel never takes an idle phone off the hook.

## Phone books (licensed version)

Set up under **Admin → Phone books** — no `config.yaml` keys. AstCDR reads contacts
(read-only) from up to three global sources and keeps a copy in its own database:

| Source | What you enter |
|---|---|
| **LDAP** (Active Directory, OpenLDAP) | server URL (`ldaps://…` recommended), bind DN + password of a read-only service account (empty = anonymous), base DN, filter (default `(\|(objectClass=person)(objectClass=contact))`), optionally which attributes hold name, company and the work / mobile / home numbers |
| **CardDAV** (e.g. a shared Nextcloud address book) | the URL of the address book itself (Nextcloud: `https://<cloud>/remote.php/dav/addressbooks/users/<user>/<book>/`), user, password / app password |
| **FreePBX Contact Manager** | nothing — only switch it on. Only groups of type *external* are read. Needs the column grants of `setup-db-user.sh` (re-run it after updating). |

- **AstCDR phone book:** besides these sources, AstCDR has its own phone book, maintained
  in the web interface (menu *Phone book*, right *Edit AstCDR phone book*; see the
  [user guide](USER-GUIDE.md#phone-book)). It is stored in AstCDR's database (not a cache
  — back it up with the database, or export it as CSV) and needs no sync. The card
  *AstCDR phone book* on this page sets what is **shared for everyone**: all groups
  (default), a selection of groups — optionally with the entries without a group — or
  nothing. What is shared appears in every contacts sidebar (right *See global phone
  books*) and goes to the phones with the global credentials. On a user's page
  (*Admin → Users*) the card *AstCDR phone book* sets what that user sees: *As for
  everyone* (default), *As for everyone, plus* a selection, *Only* a selection — this
  **replaces** what is shared for everyone, for this one user (e.g. a user who should see
  just one group while everybody else sees all) — or *Nothing*. A user's phones get this
  view with the tick *Provide AstCDR phone book* under *Phone book credentials*; *Provide
  global phone books* there means the external sources only (LDAP, CardDAV, Contact
  Manager).
- **Private groups:** names of an entry whose groups are *all* private are resolved only
  for users who may see one of those groups — never for CallerID Superfecta or the
  allowlist. If another source knows the same number, its name is used as usual. Entries
  without a group or in a group that is not private are resolved for everyone, whether
  they are shared or not.
- **Precedence** when several phone books know a number: a user's own address book, then
  the AstCDR phone book, then LDAP, CardDAV and Contact Manager.
- **Test connection** checks a source right away with the values in the form.
- Contacts are synced in the background (default every 15 minutes, *Sync interval* under
  *General*) by `cdrj-ingest` — all sources and every user's own address book together.
  *Sync now* requests that right away (within a few seconds). A single user's own address
  book can also be synced on its own with *Sync now* on the user's page or on the user's
  account page — immediately, with the result shown right there. Each source shows its
  contact count or last error.
- **Country and area code** make numbers comparable (`0171 …`, `+49 171 …`, a local number
  without area code). They are pre-filled from `geo.region` and the cost file.
- **Any notation works:** spaces, `/`, `-`, `.` and brackets are ignored (`0221/123-45`,
  `(0221) 12345`), and so is the `(0)` after a country code (`+49 (0) 221 12345`) — other
  brackets stay digits, since in the USA or Russia they hold the area code
  (`+1 (212) …`). Words such as *private* are ignored. Short numbers (up to 5 digits,
  extensions) stay as they are; there is no length limit, so extensions dialed after a
  full number (`+49 2203 123456-1234`) work.
- **Two numbers in one field** (`0221 12345 / 0171 9876543`, `… or …`) are split into two
  numbers of the same type — but only when each part is a complete number on its own
  (starting with `0` or `+`, at least 7 digits). `0221/12345` or a number with an
  extension stays one number. The sync log notes how many fields were split.
- **Passwords** are stored encrypted in AstCDR's database (key derived from
  `app.secret_key`); the page never shows them again. Changing `secret_key` means
  re-entering them.
- **Own address book:** users with the right *Add/see own phone book* can connect **one**
  CardDAV address book of their own under *Account* — only they see those contacts, and
  they take precedence over the global books. An admin (right *Users & roles*) can set it
  up on the user's page too (*Admin → Users*), also for users without that right — handy
  when IT runs the groupware. The password is never shown there. Without the right the
  book is still synced and can go to the user's phones, but does not appear in their
  panel and journal. Only there the admin can also untick **Private**: names from that
  book are then resolved system-wide — for every user (with *See global phone books*),
  for CallerID Superfecta and for the allowlist — but after all global phone books, so a
  maintained company entry always wins. The book still does not appear in other users'
  contacts sidebars or on their phones. Private is the default.
- **Precedence** for a number found more than once: own book, then the AstCDR phone book,
  LDAP, CardDAV, Contact Manager, then other users' own books that are not private;
  alphabetical on a tie. A phone-book name is shown instead of the transmitted
  caller name, which stays visible in the call details and the panel tooltip.

**Names on the phones (CallerID Superfecta).** Switch on *CallerID Superfecta* on the same
page and save: the card then shows the values to enter, each with a copy button. In
FreePBX:

1. *Admin → CallerID Superfecta*, edit the scheme (e.g. *Default*). In the list of data
   sources set **Regular Expressions 2** to *Yes* and click its wrench.
2. Fill in **URL** = the address shown on the card (it contains a secret token;
   `$thenumber` is replaced by Superfecta), leave **POST Data** empty, **Regular
   Expressions** = `/(.+)/` (with the slashes), leave **Enable SPAM Match** off, and save.
3. Move *Regular Expressions 2* to the top of the data source order: Superfecta takes the
   first hit. If AstCDR does not know a number, the next source is asked.

Use **version 2**, not *Regular Expressions 1*: under PHP 8 version 1 aborts the whole
scheme as soon as an answer is empty or an error occurs (e.g. AstCDR briefly unreachable
during an update) — the remaining sources are then not asked. Version 2 simply moves on.

On an incoming call the phones then show the name from the global phone books. The
address only answers with the token and from the **allowed addresses** (default: the PBX
itself). If the request goes through your reverse proxy, AstCDR sees the proxy's address —
add it to the list (a network such as `172.16.0.0/12` works too); the card shows the last
rejected address and why (address not allowed or wrong token, e.g. an outdated URL). Test with *Debug and
Test* in Superfecta and a number from the phone book. Generating a new token invalidates
the old address.

**Names in the FreePBX allowlist.** If an outbound route has *Allowlist Called Numbers*
switched on (FreePBX module *Allowlist*), every dialed number lands in the allowlist with
the description `automatically added`. Switch on *Write names into the allowlist* on the
same page, and AstCDR replaces that description with a real name as soon as it knows one:

1. from the **global phone books**,
2. otherwise from the **own address book** of a user whose extension called with that
   number (most recent call first),
3. otherwise the **caller name of the last incoming call** from that number (CallerID
   Superfecta or the trunk) — from the whole history in the journal. The CID prefix of the
   inbound route is dropped (`Zen:Bakery Smith` → `Bakery Smith`); a caller name that is
   nothing but a prefix (`SCR:`) or the number is no name at all.

- Only entries whose description **ends** in `automatically added` are touched (FreePBX
  sometimes writes a prefix in front, e.g. `Ze:automatically added` — the CID prefix of the
  inbound route; `automatically added:Test` counts as changed by hand), plus names AstCDR
  wrote itself and nobody changed since — those follow the phone book when a name changes there. A
  description changed by hand in FreePBX is never touched again. The number itself (the
  key the allowlist check uses) is never changed. A name AstCDR wrote earlier that is no
  name by today's rules (e.g. just `SCR:`) goes back to `automatically added`.
- Runs every 15 minutes (so names from older calls arrive too) and right away when you
  switch it on or a phone book changes. The card shows how many entries are named and how
  many still have no name; every run that writes names lands in the audit log.
- Needs the **operator panel** (`panel: enabled: true`) — AstCDR writes into the PBX's
  AstDB through the AMI (actions `DBGetTree` and `DBPut`, write permissions `reporting` and
  `system`, which the panel needs anyway). Off by default.

**Phone book for desk phones.** Phones can download the phone books as a file over HTTPS —
with their own credentials, bypassing the AstCDR login (SSO cannot be used by a phone):

| Phone | Address | Credentials |
|---|---|---|
| Yealink | `https://<user>:<password>@<host>/phonebook/yealink.xml` | in the address |
| Fanvil | `https://<host>/phonebook/fanvil.xml` | own fields |
| Htek | `https://<host>/phonebook/htek.xml` | own fields (or in the address) |
| Grandstream | path `<host>/phonebook/grandstream` (without `https://`, protocol HTTPS; the phone appends `/phonebook.xml`) | own fields |
| Snom (firmware 10.1.178+) | `extdir_url` = `https://<host>/phonebook/snom.xml` | `extdir_user`, `extdir_password` |
| Gigaset N670/N870 (central phone book) | `https://<host>/phonebook/gigaset.xml` | device-wide HTTP authentication |
| **CardDAV** — iPhone/Mac, Android (DAVx⁵), Thunderbird, Auerswald sync | `https://<host>/carddav/<user>/phonebook/` (or just the server `<host>` — discovery via `/.well-known/carddav`) | user + password |

- **What goes in:** tick *Include in the phone book for desk phones* on each global source
  that phones should get. Saving creates the **global access** (user `global`, random
  password). The card *Phone book for desk phones* shows user, password and the ready-made
  address for every manufacturer, each with a copy button.
- **Per user:** on a user's page (*Admin → Users*) under *Phone book credentials* tick
  *Provide global phone books* and/or *Provide the user's own phone book* (their own
  CardDAV address book). Both end up in **one** flat list. The user name for the phone is
  the AstCDR login name, or derived from it if it contains characters that do not belong
  in an address (`marco@example.com` → `marco`). Unticking both removes the access.
- **Passwords** are 12 random characters (letters and digits, without look-alikes such as
  `0`/`O`/`1`/`l`), stored encrypted (key from `app.secret_key`) and shown to admins so the
  address can be copied at any time. *Generate new password* invalidates the old one —
  every phone using it gets no phone book until it is reconfigured. After changing
  `secret_key` the page asks you to generate new passwords.
- **Number format:** *Number format for phones* (under *General*): international
  (`+49 221 …`, default) or national (`0221 …`, foreign numbers `00 …`).
- **Name order:** *Name order for phones* (under *General*): *First name Last name*
  (default, the display name as everywhere in AstCDR, e.g. `Peter Miller (ACME Ltd)`) or
  *Last name, First name* — written as `Miller (ACME Ltd), Peter`, so the company stays
  visible when a small display cuts the name off — for Yealink, Fanvil and Htek, which have
  a single name field (otherwise the phone lists contacts by first name). Grandstream, Snom and Gigaset always get first and last name
  in separate fields. Entries without a person's name (company only) stay as they are.
- **Number order:** *Order of numbers* (under *General*): the order of a contact's
  numbers — any order of *Work*, *Mobile* and *Home* (default *Work → Mobile → Home*;
  *Other* always comes last) or *As in the source*. It decides which number a Yealink dials
  when you pick the entry (the first one) and the order smartphones list them in via
  CardDAV. The LDAP server puts the numbers into named attributes (`telephoneNumber`,
  `mobile`, `homePhone`) — there the phone's own LDAP settings decide which comes first.
- **Contents:** one flat, alphabetical list; fax numbers are left out; numbers always come
  in the chosen number format, however they were written in the source.
- **Duplicates are merged:** entries with the same name — from any sources, global or a
  user's own book — become **one** entry when they share at least one number and do not
  contradict each other. A contradiction is the same type with different numbers (home A
  in one book, home B in the other): then both stay. Without a shared number they stay
  separate too (could be two people with the same name). The merged entry carries all
  numbers; name, company and the type of a shared number come from the source with
  precedence (own book, then LDAP, CardDAV, Contact Manager), anything missing there (such
  as the company) from the other one. The name is compared without the company.
- **Overflow:** where a format only has fixed slots (Yealink 3 numbers,
  Fanvil office/mobile/other, Gigaset 2 each of office/mobile/home), further numbers go into
  a second entry with the same name. Yealink labels the numbers in the language of
  `geo.lang`. The card warns when a list exceeds what a manufacturer documents (Htek and
  Snom 1000 entries, Gigaset 2000, Yealink recommends at most 5000).
- **CardDAV** is read-only: the address book announces itself as such, and changes from a
  client are refused (`403`). Contacts carry an ETag and the book a sync token, so phones
  and computers only reload what changed.
- **Reverse proxy:** if your proxy puts its own login in front of AstCDR (forward auth),
  exempt the paths `/phonebook/`, `/carddav/` and `/.well-known/carddav`. The proxy must
  pass the WebDAV methods `PROPFIND` and `REPORT` (HAProxy, nginx and Traefik do by
  default). Failed logins are throttled per user name and address.
- Only with a valid licence. The formats follow the manufacturers' documentation; please
  check on your phone model.

**LDAP server for desk phones.** Every desk phone can search an LDAP directory — and look
up incoming numbers in it. AstCDR brings its own read-only LDAP server for that, in the
`cdrj-ldap` container (part of the compose file; it idles until switched on). Set it up
under **Admin → Phone books → LDAP server for phones**:

- **Credentials:** the same as for the phone book download above — user `global` with
  the global password, or a user's phone book login and password (*Admin → Users*). The
  phone may send the plain name or `uid=<name>,dc=astcdr`. What a phone finds follows the
  same ticks (global sources and/or the user's own book). Anonymous access only gets the
  root entry.
- **Ports** (default **3389** LDAP, **3636** LDAPS) are ports of the machine (host
  network). **Unencrypted LDAP** is only accepted from the **allowed networks** (default:
  private ranges and the machine itself) — user and password travel in clear text.
- **Encryption — recommended: let your reverse proxy do it.** Proxies terminate LDAPS
  like HTTPS and forward plain LDAP; your valid certificate then applies and LDAPS stays
  off in AstCDR. HAProxy example (TCP mode):

  ```
  frontend ldaps
      bind :636 ssl crt /etc/haproxy/certs/calls.example.com.pem
      mode tcp
      default_backend astcdr_ldap
  backend astcdr_ldap
      mode tcp
      server astcdr 127.0.0.1:3389
  ```

  Traefik (TCP router with TLS) and nginx (`stream` with `ssl`) work the same way. A proxy
  on the same machine connects from `127.0.0.1`, which is in the default allowed networks.
- **Without such a proxy:** switch on **LDAPS** in AstCDR and either **generate a
  certificate** (self-signed, 10 years, for the host name of `app.base_url`) or **upload
  your own** (PEM certificate, chain allowed, plus the unencrypted private key). Phones
  with a setting like *only accept trusted certificates* need it switched off or the
  certificate installed as trusted — **Download certificate** gives you the file. The key
  is stored encrypted (key derived from `app.secret_key`). StartTLS is not offered.
- **On the phone** (the card shows these values with copy buttons — with the global
  credentials; a user's page shows the same block with *their* login and password while
  the LDAP server is on): server = your host,
  port, base DN `dc=astcdr`, user and password as above, name filter
  `(|(cn=%)(sn=%)(givenName=%)(o=%))`, number filter
  `(|(telephoneNumber=%)(mobile=%)(homePhone=%))`, name attribute `cn`, number attributes
  `telephoneNumber mobile homePhone`. Contacts appear with `cn`/`displayName` (following
  the *name order* setting), `sn`, `givenName`, `o`, and the numbers in the chosen number
  format. A contact without a last name carries its full name in `sn` and no `givenName`,
  so phones that show “sn, givenName” don't print the first name twice.
- **Name search finds the start of every word:** phones search “begins with” (`cn=amv*`);
  AstCDR also matches it at the start of any word, so `amv` finds *Rehwinkel (AMV), Arne*
  too. Phones that send the input without `*` (e.g. Auerswald: `cn=re`) get the same
  “begins with” search on names — no need to change the filter on the phone.
- **Numbers are matched in any notation:** a search for `0221 4710123`, `+492214710123` or
  `4710123` (without area code) finds the same contact — also when the phone only asks
  for `telephoneNumber`.
- **Protection:** connection limits overall and per address, idle timeout, at most three
  failed logins per connection and the usual throttling of failed logins. Results are
  capped at 1000 per search (paged searches are supported).
- The card shows whether the service is running and which ports are open. Log:
  `docker compose logs -f cdrj-ldap`. If a phone finds nothing, tick *Log search
  requests*: every search then shows up there with the phone's filter and the number of
  hits (switch it off again afterwards — phones search on every key press). Only with a
  valid licence.

## SIP trace (licensed version)

AstCDR can replace **Homer**: Asterisk sends a copy of every SIP message it sends or
receives via **HEP** (UDP) to the `cdrj-hep` container. AstCDR stores the messages,
assigns them to the calls in the journal and draws each call as a **ladder diagram**. There
is no `config.yaml` block: everything is set under **Administration → SIP trace**. The
container idles until SIP trace is switched on there and a valid license is present.

**1. In AstCDR** (Administration → SIP trace):

| Setting | Default | Meaning |
|---|---|---|
| Switched on | off | Open the HEP port. |
| Listen address | `127.0.0.1` | Keep it when AstCDR runs on the FreePBX itself: nothing is exposed. Use `0.0.0.0` if another machine sends (then open the UDP port in the FreePBX firewall). |
| UDP port | `9060` | The usual HEP port. |
| Allowed senders | empty = all | Addresses/networks (CIDR) that may send. Set this when listening on `0.0.0.0`. |
| HEP password | none | Must match `capture_password` in `hep.conf`. Packets with another password are rejected. |
| Retention: calls | 14 days | INVITE dialogs incl. BYE/CANCEL/ACK/REFER/INFO/UPDATE/PRACK. |
| Retention: rest | 2 days | OPTIONS, REGISTER, SUBSCRIBE/NOTIFY, PUBLISH, MESSAGE — usually most of the traffic. `0` = do not store at all. |
| Store RTCP reports | on | The voice-quality reports Asterisk sends via HEP (`res_hep_rtcp.so`, about one every 5 s per direction), kept as long as calls. They appear as dashed arrows in the ladder and can be hidden there. |
| Forward to Homer | empty | `host:port`. Asterisk only knows ONE HEP target; AstCDR forwards every packet unchanged, so Homer can keep running in parallel. |
| PBX addresses | learned | The ladder highlights the Asterisk column. AstCDR learns the PBX addresses itself (the address involved in almost every message); add more here if needed. |

**2. In Asterisk** — create `/etc/asterisk/hep.conf` (FreePBX does not manage or overwrite
it; the admin page shows it filled in):

```ini
[general]
enabled = yes
capture_address = 127.0.0.1:9060
capture_password =            ; same as in AstCDR, or empty
capture_id = 1
;capture_name = pbx            ; optional: node name for Homer, forwarded unchanged
uuid_type = call-id
```

Then `asterisk -rx "module reload res_hep.so"`. FreePBX 17 loads `res_hep.so`,
`res_hep_pjsip.so` and `res_hep_rtcp.so` by default; check with
`asterisk -rx "module show like hep"`. If Homer
was the target so far, point `capture_address` at AstCDR and enter Homer under *Forward to
Homer*.

**How calls are matched:** with the [codec capture](#ami--codec--media-capture-optional)
(`ami` block) AstCDR knows the SIP Call-ID of every channel of a call and shows exactly the
right legs. Without it, AstCDR falls back to INVITE dialogs in the call's time window whose
number matches; the page labels this *matched by time and number*.

**Who sees it:** the new right **SIP trace** (journal area, starts switched off in every
role). SIP messages contain numbers, IP addresses and authentication headers, so the
right is separate from *Technical details*. Exports are logged in the audit log.

**Storage and backup:** the messages are kept in the database (`sip_messages`) and deleted
hourly after the retention period. SIP trace data is **not** part of the backup. The admin
page shows the number of messages and the space they take.

**Isolated compose** (`docker-compose.isolated.yml`): set the listen address to `0.0.0.0`,
keep port 9060, and choose the host port with `HEP_PORT` in `.env` (default 9060/udp).

Log: `docker compose logs -f cdrj-hep`.

## `updates` — new version notice

```yaml
updates:
  check: true            # once a day ask ghcr.io for a newer version
  notify_mail: true      # email admins once per new version
  # image: ghcr.io/jacotec/astcdr
```

| Key | Meaning |
|-----|---------|
| `check` | On by default. Once a day `cdrj-ingest` asks the registry (`ghcr.io`) for the newest released version. Nothing about your installation is sent; the registry only sees this server's IP address. `false` = no check, no notice. |
| `notify_mail` | Email everybody with the right *Update notice* (and `email.admin_alert_to`) once per new version. Needs the `email` block. |
| `image` | Where to look for new versions — only change it if you run your own copy of the image. |

What you get: users with the right **Update notice** (superadmins always) see an
**Update x.y.z** button in the header as soon as a newer version is released. It leads to
**Administration → Updates** with the installed and the new version, a link to the
[CHANGELOG](CHANGELOG.md) and the exact update command. AstCDR never updates itself — run
the installer on the server ([UPGRADE.md](UPGRADE.md)).

If your license does **not** cover the new version (update period over, or a new main
version for a lifetime license), the button turns yellow and the page says so clearly:
installing it would switch AstCDR to the free version. Renew the license first.

Behind a proxy: the check uses `HTTPS_PROXY`/`NO_PROXY` from the environment of
`cdrj-ingest` (set them in `.env`). Without internet access the check simply stays quiet.

## `ui` — appearance & behavior

```yaml
ui:
  brand_title: "Call Journal"
  page_size: 100
  default_range_days: 7
  live_refresh_seconds: 10
  theme: "auto"         # auto | light | dark
```

| Key | Meaning |
|-----|---------|
| `brand_title` | Title shown in the header and browser tab. |
| `page_size` | Default rows per page (users can change it in the UI). |
| `default_range_days` | Default date range on first load. |
| `live_refresh_seconds` | How often the journal auto-refreshes (client poll). Minimum 3. |
| `theme` | `auto` follows the OS; users can override per session. |

---

## `costs.yaml` — outbound call costs (separate file)

Cost calculation for outbound calls is configured in its **own** file,
`costs.yaml` (next to `config.yaml`), not here. It's optional — without it, cost
calculation is off. Full reference: **[COSTS.md](COSTS.md)**.

---

## Applying changes

`config.yaml` and `costs.yaml` are mounted read-only into the containers. Because
only the file **content** changes (not the container definition), a plain
`docker compose up -d` will **not** restart the containers — they keep the old
config in memory. Force fresh containers:

```bash
docker compose up -d --force-recreate
```

**`costs.yaml` specifically:** the ingest re-reads it automatically (within one poll
cycle), so a tariff change doesn't strictly need a restart — but **existing** calls
keep their old cost until you rebuild the cache (admin: gear → **Rebuild cache**, or
`./reset-cache.sh`). See [COSTS.md](COSTS.md). If you only just **created**
`costs.yaml`, run `docker compose up -d --force-recreate` once so the bind-mount
attaches.

A freshly added **license** file is the exception — it is picked up automatically
without a restart (see [LICENSE.md](LICENSE.md)).
