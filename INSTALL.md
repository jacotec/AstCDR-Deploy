# Installation

Step-by-step setup of AstCDR from the prebuilt images. Plan for ~15 minutes.

> This bundle contains **no sources**, only the deploy files. The container images
> are pulled from the public registry on start.

> **Have a backup** of an existing AstCDR (moving to a new host, or after a total loss)?
> Follow [Install from a backup](#install-from-a-backup) instead.

## Quick install (installer script)

On the FreePBX host, as root:

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/jacotec/AstCDR-Deploy/main/install.sh)
```

_(Want to read it first? `curl -fsSLO https://raw.githubusercontent.com/jacotec/AstCDR-Deploy/main/install.sh`,
look at it, then `bash install.sh`.)_

The installer does steps 1–6 below for you:

- checks the host (x86-64, `git`, `curl`) and offers to install **Docker** from Docker's
  official apt repository if it is missing (Debian/Ubuntu; it asks first),
- asks for the install folder (default `/opt/astcdr`), web port, public URL, timezone,
  country, the trunks (read from FreePBX when it runs on the same host) and the emergency
  administrator,
- creates `.env` and `config.yaml` from the complete examples: only the basics are filled
  in, generated secrets go into `.env`, and the optional blocks (OIDC, e-mail, codec
  capture, operator panel) stay in the file **commented out** as a reference,
- creates the read-only database user (same host) or shows the SQL for a remote PBX,
- pulls the images, starts AstCDR and waits for the web interface.

Nothing is written before you confirm the summary (except installing missing tools or
Docker, each asked first). Fine-tuning afterwards: [CONFIGURATION.md](CONFIGURATION.md);
after a change run `docker compose up -d --force-recreate`. Still to do yourself: the
[FreePBX firewall](#5-make-the-web-port-reachable-freepbx-firewall) if your client is not
in the Trusted zone, and a reverse proxy with TLS for production.

**Run it again** on an existing installation (best from inside its folder) and it offers an
**update** instead: it checks the license against the new version, offers a backup, then
pulls the new files and images, refreshes the database grants and restarts — see
[UPGRADE.md](UPGRADE.md). AstCDR itself tells admins when a new version is out.

The manual way follows.

## Prerequisites

- **Docker + Docker Compose**, Linux x86-64.
- Access to the FreePBX **MariaDB** — either on the **same host** (local socket,
  simplest) or over the LAN (host/port; mind `bind-address` and firewall).
- A **reverse proxy with TLS** (HAProxy / nginx / Traefik) in front — recommended
  for production. For a first local test you can run plain HTTP (see step 4).

## 1. Get the files

```bash
git clone https://github.com/jacotec/AstCDR-Deploy.git /opt/astcdr
cd /opt/astcdr
cp .env.example .env                 # secrets & ports
cp config.example.yaml config.yaml   # adapt to your own PBX
: > costs.yaml                       # required by the compose mount; empty = no call costs
mkdir -p backups && sudo chown 10001 backups   # backups (the containers run as uid 10001)
```

_(Alternative: download the release tarball from the Releases page and extract it.)_

> **Call costs (optional):** the compose mounts `costs.yaml`, so the file must
> exist — an **empty** one keeps the feature off. To use it, `cp costs.example.yaml
> costs.yaml` and edit it. See [COSTS.md](COSTS.md).

## 2. Create the read-only database user

AstCDR reads the PBX database **only** — it never writes to it. Create a dedicated
read-only user. On the **FreePBX host**:

```bash
sudo ./setup-db-user.sh
```

The script prompts for a password (or generates a safe one), creates the
`cdrjournal_ro` user **idempotently** (safe to re-run, survives FreePBX updates),
grants `SELECT` on the `cdr` and `cel` tables — plus single columns for the names of
extensions, queues, conference rooms and parking lots and for the Contact Manager, never
password columns — and offers to write `SOURCE_DB_PASSWORD` into your `.env`.

<details><summary>Manual alternative (SQL)</summary>

Local socket (same host):
```sql
CREATE USER 'cdrjournal_ro'@'localhost' IDENTIFIED BY 'A-PASSWORD';
GRANT SELECT ON asteriskcdrdb.cdr TO 'cdrjournal_ro'@'localhost';
GRANT SELECT ON asteriskcdrdb.cel TO 'cdrjournal_ro'@'localhost';
FLUSH PRIVILEGES;
```
For network access replace `'localhost'` with `'%'` (and make sure MariaDB's
`bind-address` and your firewall allow it).
</details>

## 3. Fill in secrets — `.env`

Edit `.env`:

| Variable | Meaning |
|----------|---------|
| `WEB_PORT` | Host port for the web UI (default `3000`). Your reverse proxy talks to this. |
| `FORWARDED_ALLOW_IPS` | Optional: IP (or network) of your reverse proxy, e.g. `10.32.0.1`. Then logs and the audit log show the real client address (`X-Forwarded-For`) instead of the proxy's. Default `127.0.0.1`. List only your proxy — whoever is trusted here can claim any address. |
| `APP_SECRET_KEY` | Session signature. Generate: `openssl rand -hex 32`. |
| `CACHE_DB_PASSWORD` | Password for the bundled Postgres cache (choose any). |
| `SOURCE_DB_PASSWORD` | Password of `cdrjournal_ro` (already set if the script wrote it). |
| `OIDC_CLIENT_SECRET` | Only if you use OIDC login — see [OIDC.md](OIDC.md). |

> **Never** put the emergency account's bcrypt hash into `.env` — bcrypt hashes
> contain `$`, which Docker Compose interprets as variables and corrupts. It goes
> **raw into `config.yaml`** (next step).

## 4. Configure the instance — `config.yaml`

The minimum you must set (full reference: **[CONFIGURATION.md](CONFIGURATION.md)**):

- **`app.base_url`** — the public URL where users reach AstCDR (also the OIDC
  callback base). For a first HTTP-only test, also set `app.cookie_secure: false`.
- **`source_db`** — how to reach the FreePBX DB: either uncomment `socket:` (same
  host) or set `host:`/`port:`.
- **`auth`** — at least one login method. The simplest start is a local
  emergency account (a superadmin):
  ```bash
  docker compose run --rm cdrj-web python -m app.auth.local "MY-PASSWORD"
  ```
  Put the printed bcrypt hash **raw** into `config.yaml` under
  `auth.local.superadmin[].password_hash`. Further local users are created later in the
  app (*Admin → Users*).
- **`trunks.known` / `trunks.labels`** — your trunk names, so the trunk column
  shows friendly labels.

## 5. Make the web port reachable (FreePBX firewall)

AstCDR runs with **host networking**, so `WEB_PORT` is an ordinary port on the PBX and
the FreePBX firewall governs it — unlike a *published* Docker port, which bypasses the
firewall completely.

**It depends on where your client comes from** (your reverse proxy, or your browser):

- Its network is in the **Trusted** zone (*Firewall → Networks*)? → **Nothing to do.**
  Trusted has full access to every port.
- Any other zone? → add a rule:
  > *Firewall → Custom Services → Create new Service*
  > Name `AstCDR`, protocol **TCP**, single port **3000** (your `WEB_PORT`), zone
  > **Local** (for a reverse proxy in your LAN)

This is the **only** inbound port AstCDR ever needs — the Postgres cache listens on
`127.0.0.1` only, and the ingest worker listens on nothing at all.

> Not relevant if you use `docker-compose.isolated.yml`: a published port is DNAT'd and
> reachable regardless of the firewall — put something in front of it yourself. See
> [CONFIGURATION.md](CONFIGURATION.md).

## 6. Start

```bash
docker compose up -d
docker compose logs -f cdrj-ingest    # watch the initial backfill
```

The ingest worker fills the cache from your PBX history (chunked, so the UI is
usable quickly and the rest streams in). Open your `base_url` and log in.

## 7. First login

- **Local admin:** the username/password from step 4.
- **OIDC:** click the login button — see [OIDC.md](OIDC.md) for the IdP setup.

## Optional: operator panel, phone books, codec capture (licensed version)

- **Operator panel:** create an AMI user, enable the `ami` and `panel` blocks — see
  **[CONFIGURATION.md → `panel`](CONFIGURATION.md#panel--operator-panel-optional-licensed-version)**.
  Then give the right *Open panel* (and the operating rights) to the roles that should use
  it, and assign users their extensions under *Admin → Users*.
- **Phone books:** set up under *Admin → Phone books* — see
  [CONFIGURATION.md → Phone books](CONFIGURATION.md#phone-books-licensed-version).

### Codec & media capture

Want to see which codec each call used, whether Asterisk transcoded, and whether media
and signaling were encrypted? Create an AMI user in FreePBX, put its password into
`AMI_PASSWORD` in `.env`, enable the `ami` block in `config.yaml`, and run
`docker compose up -d --force-recreate`. Step by step:
**[CONFIGURATION.md → `ami`](CONFIGURATION.md#ami--codec--media-capture-optional)**.
This feature needs a license ([LICENSE.md](LICENSE.md)); without one the `ami` block is
ignored.

## Install from a backup

Moving AstCDR to a new host, or bringing it back after a total loss? With a backup from
*Admin → Backup* (see [UPGRADE.md → Backups](UPGRADE.md#backups)) you don't fill in `.env`
and `config.yaml` again (steps 3 and 4) — the backup brings them back, together with
`costs.yaml`, the licence and the whole database, users and settings included.

1. **Get the files** as for a new installation (`git clone` or tarball,
   [step 1](#1-get-the-files)), create the backup folder and put your backup file into it:
   ```bash
   cd /opt/astcdr
   mkdir -p backups && sudo chown 10001 backups
   cp /path/to/astcdr-full-….astcdr backups/
   ```
2. **Take `config.yaml`, `costs.yaml`, `.env` and `license/` out of the backup** — before
   the stack runs (it needs the `.env`). This asks for the password:
   ```bash
   docker run --rm -it -v "$PWD:/work" -w /work --user "$(id -u):$(id -g)" \
     ghcr.io/jacotec/astcdr:latest python -m app.backup extract backups/astcdr-full-….astcdr
   ```
   Use the same AstCDR version as the backup or a newer one. Existing files are not
   overwritten (`--force` does). Alternatively open the backup with 7-Zip on any computer
   and copy the files from `files/` over. `python -m app.backup info <file>` shows type,
   date and version without the password.
3. **New PBX?** Create the read-only database user again (`setup-db-user.sh`,
   [step 2](#2-create-the-read-only-database-user)) — its password is in the restored
   `.env`. Also open the web port again if needed ([step 5](#5-make-the-web-port-reachable-freepbx-firewall)).
4. **Start:** `docker compose up -d`.
5. **Restore the database:** sign in with the emergency account from `config.yaml`, open
   *Admin → Backup*, click *Restore* next to the file (or upload it), enter the password,
   confirm. Or on the command line:
   `docker compose exec cdrj-web python -m app.backup restore /app/backups/<file>`.

The restore first decrypts and checks the whole file — a wrong password or a damaged file
changes nothing. Then it replaces the database in one transaction (if anything fails, the
old state stays); the ingest pauses meanwhile. Afterwards **everybody is signed out** (user
IDs may now belong to someone else) — sign in again. A *Configuration only* backup leaves
the call data that is already there; on a new host the ingest rebuilds it from FreePBX.

A backup from a **newer** AstCDR version is refused — update first. Older backups can be
restored into newer versions.

## Next steps

- **[USER-GUIDE.md](USER-GUIDE.md)** — how to use AstCDR (German:
  [USER-GUIDE.de.md](USER-GUIDE.de.md)).
- **[LICENSE.md](LICENSE.md)** — remove the free-version limits.
- **[UPGRADE.md](UPGRADE.md)** — keeping AstCDR up to date.
- Problems? **[TROUBLESHOOTING.md](TROUBLESHOOTING.md)**.
- Questions? The **[AstCDR forum](https://awsf.de/c/astcdr/astcdr-english/)**.
