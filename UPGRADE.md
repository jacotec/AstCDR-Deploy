# Updating & operations

## Update to a new version

AstCDR tells you when there is one: users with the right *Update notice* see an **Update
x.y.z** button in the header, and get an email once per version (see `updates` in
[CONFIGURATION.md](CONFIGURATION.md)). What changed is listed in [CHANGELOG.md](CHANGELOG.md).

**Recommended: the installer.** As root, from your install folder:

```bash
cd /opt/astcdr && bash <(curl -fsSL https://raw.githubusercontent.com/jacotec/AstCDR-Deploy/main/install.sh)
```

It recognises the installation and, before switching anything:

1. fetches the new version and shows installed → new;
2. **checks your license against the new version** — if it would not cover it (update
   period over, or a new main version), it warns and stops unless you insist; AstCDR would
   otherwise continue as the free version;
3. offers a **backup** (database, `config.yaml`, `.env`, license) into `backups/` — with
   the password of the automatic backup if one is set, otherwise it asks for one;

then pulls the new startup files, fixes what a release needs on the host (folders,
permissions), refreshes the database grants (without asking: it keeps the password, so
`.env` stays valid, and only adds what is missing) and restarts. Use the one-liner rather than an
old `./install.sh` in the folder — it always brings the newest update steps.

**By hand** (the same without the checks — make a backup first under Administration →
Backup):

```bash
cd /opt/astcdr
git pull                   # fetch the new startup files (compose, scripts, docs)
ASTCDR_DB_KEEP=1 ./setup-db-user.sh   # add new database grants (FreePBX host, as root)
docker compose pull        # fetch the newest image
docker compose up -d       # recreate containers with it
```

`git pull` updates the files next to the compose file — `docker-compose.yml`,
`setup-db-user.sh`, `reset-cache.sh`, the examples and the docs. Your own `config.yaml`,
`costs.yaml`, `.env` and `license/` are not touched. **Don't skip it:** a new release can
need a new compose file or new database grants, and the image alone doesn't bring them.
(Installed from the tarball instead of `git clone`? Unpack the new tarball and copy those
files over yours.)

The compose file uses the `:latest` tag by default, so `pull` fetches the newest
release. Your data (cache, users, settings) is preserved across updates. Your
`config.yaml` keeps working: new settings always come with a default, so a release never
requires new entries — new features stay off until you switch them on. If a release ever
needs a manual step, its CHANGELOG entry says so under **Action required**.

## Upgrading from 1.x to 2.0

Version 2.0 brings roles and rights, the **operator panel**, voicemail, call recordings and
phone books. The journal keeps working as before; the update itself is the usual `pull` and
`up -d`. A few one-time steps unlock the new parts:

1. **Take the new `docker-compose.yml`** — `git pull`, or from the bundle (it replaces
   yours). It mounts the FreePBX voicemail and recordings directories read-only into
   `cdrj-web` and contains the `cdrj-ami` container for the panel. If you changed your
   compose file, carry those changes over. Then `docker compose up -d --force-recreate`.
2. **Re-run `sudo ./setup-db-user.sh`** on the PBX and answer **Y** to keep the existing
   password — it only adds the new column grants (names of queues, conference rooms and
   parking lots, PIN flags of conference rooms, Contact Manager) and leaves `.env` alone.
3. **Operator panel** (licensed version, optional): set up the AMI user and add
   `panel: enabled: true` to `config.yaml` — see
   [CONFIGURATION.md → `panel`](CONFIGURATION.md#panel--operator-panel-optional-licensed-version).
   Then give the right *Open panel* (and the operating rights you want) to the roles that
   should use it, and assign users their extensions under *Admin → Users*.
4. **Recordings:** AstCDR now keeps **all** recordings of a call. Run
   `./reset-cache.sh` once so older calls get them too.
5. **Phone books and phone control** are set up in the app: *Admin → Phone books* and the
   phone button under *Admin → Extensions* (see CONFIGURATION.md).
6. **Local login in `config.yaml`** — required, otherwise the start stops with a hint.
   Under `auth.local`, rename `users:` to `superadmin:`, delete each `role:` line and
   delete `enabled:`. Entries in `superadmin` are emergency accounts and always
   superadmins; other local users are now created in the app (*Admin → Users → + New
   user*). Whether local login is offered is set by `auth.mode` alone. Optionally add
   `auth.password_policy` (see
   [CONFIGURATION.md](CONFIGURATION.md#authpassword_policy--passwords-of-local-users)).
   ```yaml
   auth:
     local:
       superadmin:
         - username: "admin"
           email: "admin@example.com"
           password_hash: "$2b$12$…"
   ```

### Users & roles

Version 2.0 replaces the fixed *admin/user* split with roles and rights (see
[USER-GUIDE.md → Users & roles](USER-GUIDE.md#users--roles)). Nothing has to be done for
the update, and nobody gains or loses access:

- The role **Benutzer** is created automatically with exactly the rights a normal user
  had before, and applies to everyone signed in.
- Former admins (`auth.oidc.admin_groups`, local `role: admin` — now
  `auth.local.superadmin`) are **superadmins** and may still do everything.
- Two things that were tied to the admin role are now rights of their own: **Technical
  details** in the call details (cause number, context, SIP call ID, addresses) and
  **admin warning emails** (right *Settings*). Superadmins have both; give them to others
  through a role if needed.
- New tables (roles, extensions, audit log, phone books) are created on start. Like users,
  they survive a cache rebuild.
- All rights for the new functions (panel, voicemail, recordings, phone books) start
  **unticked** in every role — nobody sees them until you grant them.

### What else changes

- **Start page:** users with the panel right now land on the panel. The journal moved to
  `/journal` (the *List* tab); bookmarks of the bare address open the panel for them,
  links with filters (`/?…`) still open the journal.
- **Deleting recordings** from AstCDR is off by default (read-only mount); enable it with
  `RECORDINGS_MOUNT=rw` in `.env` (see CONFIGURATION.md).
- **AMI write rights:** the codec capture still only needs write `reporting`. The panel
  needs more to operate calls — exactly which, and what `system` is needed for, is listed in
  [CONFIGURATION.md → `panel`](CONFIGURATION.md#panel--operator-panel-optional-licensed-version).
  Without them the panel only shows, and tells admins what is missing.

## Older one-time changes (1.x)

Only relevant if you update an installation older than these changes; a fresh 2.0 install already has them.

### ⚠️ One-time: the containers now use host networking

**Breaking change.** AstCDR used to run in Docker's own bridge network and publish the
web port. It now uses **`network_mode: host`** — the containers use the PBX's network
stack directly. Why: a `fwconsole restart` used to wipe Docker's iptables rules and cut
the containers off (see [TROUBLESHOOTING.md](TROUBLESHOOTING.md)), and the published
port bypassed the FreePBX firewall entirely. Host mode fixes both.

**What you must do when updating an existing installation:**

1. **Take the new `docker-compose.yml`** from this bundle/repo (it replaces yours).
2. **Fix `cache_db.host` in your `config.yaml`.** The service name `cdrj-postgres` no
   longer exists — there is no compose network anymore:
   ```yaml
   cache_db:
     host: "${CACHE_DB_HOST:-127.0.0.1}"   # was: "cdrj-postgres"
     port: ${CACHE_DB_PORT:-5432}
   ```
   (Plain `host: "127.0.0.1"` works too. If you leave `cdrj-postgres`, web and ingest
   can't find the cache and won't start.)
3. **Check the firewall.** The web port is now a normal host port and is therefore —
   correctly — governed by the FreePBX firewall (a published Docker port used to bypass
   it). If your reverse proxy's network sits in the **Trusted** zone, it already has
   full access and there is **nothing to do**. From any other zone, add it:
   *Firewall → Custom Services → Create new Service*, protocol **TCP**, single port
   **3000** (or your `WEB_PORT`), zone **Local**.
4. `docker compose up -d`

Nothing else changes: same image, same `.env`, same data. Your cache, users and
settings are untouched.

> **Port 5432 already in use** on this host (another Postgres)? Set `CACHE_DB_PORT` in
> `.env` — compose and `config.yaml` both follow it.
>
> **Don't want host mode**, or running AstCDR on a *different* host than the PBX? Use
> `docker-compose.isolated.yml` — see [CONFIGURATION.md](CONFIGURATION.md).

### One-time: switch the MariaDB socket mount to the directory

Only relevant if you connect through the **Unix socket** (`source_db.socket` in
`config.yaml`). Older bundles mounted the socket **file**:

```yaml
- /var/run/mysqld/mysqld.sock:/var/run/mysqld/mysqld.sock   # old
```

A file mount binds the inode, so after a MariaDB restart or upgrade the container keeps
pointing at the deleted socket and the ingest never reconnects (Sync stays *offline*,
"Connection refused" forever). Change it in your `docker-compose.yml` to the
**directory**:

```yaml
- /var/run/mysqld:/var/run/mysqld                            # new
```

then `docker compose up -d`. From then on a MariaDB restart heals by itself. Don't add
`:ro` — connecting to a Unix socket needs write permission. Not relevant for TCP
connections.

### Optional: the codec capture container (`cdrj-ami`)

Newer bundles contain a fourth service, `cdrj-ami`, for the optional codec & media
capture. Your existing `docker-compose.yml` keeps working without it. To use the
feature, take the new `docker-compose.yml` from the bundle (or copy the `cdrj-ami`
service into yours), then follow
[CONFIGURATION.md → `ami`](CONFIGURATION.md#ami--codec--media-capture-optional). Without a
configured `ami` block the container just idles.

**Codec capture became a licensed feature.** `cdrj-ami` now checks the license itself and
therefore needs the `license` folder, like `cdrj-web` and `cdrj-ingest`. If you already
run `cdrj-ami` with an older compose file, add this line to its `volumes:` (or take the
new `docker-compose.yml` from the bundle), then `docker compose up -d`:

```yaml
      - ./license:/app/license:ro
```

Without it the listener never sees your license and the capture stays off (log:
*Codec capture requires a valid license*).

### The LDAP server container (`cdrj-ldap`)

From 2.0.1 the compose file contains a fifth service, `cdrj-ldap` — the LDAP server for
desk phones (see [CONFIGURATION.md → Phone books](CONFIGURATION.md#phone-books-licensed-version)).
The normal update (`git pull`, `docker compose pull`, `docker compose up -d`) brings it
along; it idles until you switch the LDAP server on. If you maintain your own compose
file, copy the `cdrj-ldap` service from the bundle into it.

### Backups: new folder and `.env` mount

From 2.1 AstCDR can back itself up (*Admin → Backup*). The compose file mounts two more
things into `cdrj-web` and `cdrj-ingest`: your `.env` (read-only — backups include it,
encrypted) and the folder `backups/` (backups are written there). After the usual update,
create the folder once and give it to the container user:

```bash
cd /opt/astcdr
mkdir -p backups && sudo chown 10001 backups
docker compose up -d
```

Without it the backup page says the folder is missing or not writable. If you maintain your
own compose file, copy the two mounts (`./.env:/app/.env:ro`, `./backups:/app/backups`) of
`cdrj-web` and `cdrj-ingest` from the bundle.

### Ignored calls: FreePBX patterns

From 2.1.1 the number rules under *Settings → Ignored calls* use the FreePBX pattern syntax:
`X` is a **digit** 0-9 (before: any character), and `.` means **one or more** characters
(before: also none — `*8.` hid `*8` itself, now it doesn't; add a line `*8` if you need
that). New are `Z` (1-9), `N` (2-9), `[1237-9]` and rules combining several conditions,
e.g. `did=… from=… status=missed` — see the user guide. Rebuild the cache to apply changed
rules to existing calls.

## Pin a fixed version instead of `:latest`

To stay on a specific version (and update only deliberately), set in `.env`:

```bash
CDRJ_IMAGE=ghcr.io/jacotec/astcdr:2.0.0
```

Then `docker compose up -d`. Bump the number when you want to move up.

The same line brings you back to an older release — for example when your license covers
updates only until a certain date and a newer release says so in the footer (see
[LICENSE.md](LICENSE.md#scope-of-a-license)). Going back is safe: updates only ever add
tables and columns, an older release ignores them.

## When to rebuild the cache

The **cache** holds the reconstructed journal derived from your PBX data. It is
rebuildable at any time — **users, preferences and settings are kept**.

Rebuild it when:
- an update changed the **reconstruction logic** (release notes will say so), or
- you just switched from the **free to the licensed** version and want the full
  history (the free version only keeps 30 days).

Two ways:
- **In the app:** as an admin, gear icon → **Rebuild cache**.
- **On the host:**
  ```bash
  ./reset-cache.sh
  ```

> ⚠️ **Never** use `docker compose down -v`. The `-v` deletes the volumes,
> including **users and settings**. Use `reset-cache.sh` (or the in-app button),
> which clears only the call data.

## Backups

AstCDR backs itself up: *Admin → Backup* (superadmins only). A backup is **one encrypted
file** containing the database and the files `config.yaml`, `costs.yaml`, `.env` and
`license/` — everything needed to bring the instance back 1:1, including the
`APP_SECRET_KEY` that the stored phone-book passwords depend on. The file (`.astcdr`) is a
**ZIP with AES-256 encryption**: in an emergency 7-Zip, WinZip or Keka open it with the
password too (in 7-Zip: right-click → *7-Zip → Open archive*); the configuration files are
under `files/`, the tables as JSON lines under `db/`. The Windows Explorer cannot open
AES-encrypted ZIPs.

- **Two types:** *Complete* (with all call data) or *Configuration only* (without call data —
  after a restore AstCDR rebuilds the calls from FreePBX, as long as FreePBX still has them).
  If your PBX purges old CDRs, AstCDR is your only call archive: back up *Complete*.
- **Password:** required, at least 12 characters (the ZIP standard derives the key with
  only a modest effort, so length is what protects it). **Without it the backup is
  worthless** — keep it in a password manager, separate from the files.
- **Folder:** backups are written to `backups/` next to the compose file. *Back up now*
  creates one there; the page lists them for download, restore and delete. Copying them
  elsewhere (NAS, off-site) is up to you — e.g. rsync or your backup software on that folder.
- **Automatic:** switch on *Back up automatically*, choose the type, daily or weekly (with
  the weekday), the time and how many to keep. The ingest writes the backup at that time and
  deletes older automatic ones (manual backups stay). The password is stored encrypted and
  can be shown again by superadmins. If a run fails, admins with admin warnings switched on
  get an email (when email is set up).
- **Command line** (inside the running stack):
  `docker compose exec cdrj-web python -m app.backup create --kind full` (asks for the
  password; `--kind config` for configuration only).

### Restore

- **On the same host:** *Admin → Backup*, click *Restore* next to the file (or upload it),
  enter the password, confirm. The files on the host (`config.yaml`, `.env` …) stay as they
  are; if you need an old one back, take it out of the backup with 7-Zip or `extract`
  ([INSTALL.md → Install from a backup](INSTALL.md#install-from-a-backup), step 2) into
  another folder and copy what you need.
- **On a new host, or after a total loss:** follow
  [INSTALL.md → Install from a backup](INSTALL.md#install-from-a-backup).

The restore first decrypts and checks the whole file — a wrong password or a damaged file
changes nothing. Then it replaces the database in one transaction (if anything fails, the
old state stays); the ingest pauses meanwhile. Afterwards **everybody is signed out** (user
IDs may now belong to someone else) — sign in again. A *Configuration only* backup leaves
the call data that is already there; on a new host the ingest rebuilds it from FreePBX.

A backup from a **newer** AstCDR version is refused — update first. Older backups can be
restored into newer versions.

## Restart / logs / status

```bash
docker compose ps                       # container status
docker compose logs -f cdrj-ingest      # ingest / backfill progress
docker compose logs -f cdrj-web         # web app
docker compose restart cdrj-web         # restart a single service
docker stats                            # CPU / memory per container
```

In `top`, `ps` or `htop` on the host the services show up as **astcdr-web**,
**astcdr-ingest**, **astcdr-ami** and **astcdr-ldap** (the database as `postgres`). Docker's
own processes are `dockerd`, `containerd` and `containerd-shim-runc-v2`.

More: [TROUBLESHOOTING.md](TROUBLESHOOTING.md).
