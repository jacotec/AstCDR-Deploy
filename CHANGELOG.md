# Changelog

What changed in each AstCDR release. AstCDR shows a notice when a newer version is out
(**Administration → Updates**); how to update: [UPGRADE.md](UPGRADE.md).

Your `config.yaml` keeps working across updates — new settings always come with a default.
A release that needs a manual step says so under **Action required**.

## 2.1.3

2026-12-03

- **Update notice:** once a day AstCDR checks for a newer version. Users with the new
  right *Update notice* (superadmins always) see an **Update x.y.z** button in the header
  and get an email once per version. The new page **Administration → Updates** shows the
  installed and the new version, this changelog and the exact update command. AstCDR never
  updates itself. On by default; `updates` in [CONFIGURATION.md](CONFIGURATION.md).
- **License check before an update:** if your license does not cover the new version
  (update period over, or a new main version for a lifetime license), the update page and
  the email say so clearly, and the installer warns and stops before switching — otherwise
  AstCDR would continue as the free version.
- **Installer update mode:** run the installer from your install folder. It now fetches the
  new version first, checks the license against it, offers a backup and only then switches
  over. It also repairs what a release needs on the host (folders, permissions).
- **One-line installer** (`install.sh`): sets up AstCDR on a FreePBX host — asks for the
  basics, creates `.env` and `config.yaml` from the commented examples, creates the
  read-only database user, offers to install Docker. See [INSTALL.md](INSTALL.md).
- Allowlist names: entries ending in *automatically added* are recognised with a prefix too
  (e.g. `Ze:`) and no longer suggested as a name.
- Operator panel: less load on the server — the live view is only rebuilt when something
  changed.
- The services name themselves: `top`, `ps` and `htop` on the host show **astcdr-web**,
  **astcdr-ingest**, **astcdr-ami** and **astcdr-ldap** instead of just `python`.

## 2.1.1

2026-12-02

- **Ignored calls** with combined rules (caller, DID, status …) and FreePBX patterns.
- Journal: *Hang-up* shows *System* when FreePBX ended the call.
- LDAP phone book fixes for Auerswald phones and LDAP browsers.

## 2.1.0

2026-12-01

- **AstCDR phone book** with groups, sharing, import and export; *Add to phone book* from
  the journal and the panel.
- **Phone books on every device:** XML phone books per vendor, an LDAP(S) server for desk
  phones (`cdrj-ldap`) and CardDAV; FreePBX Superfecta lookup.
- **Backup & restore**, encrypted, also automatic (**Action required:** the `backups/`
  folder and the `.env` mount — see [UPGRADE.md](UPGRADE.md)).

## 2.0.x

2026-11-26 – 2026-11-27

- **Version 2.0:** operator panel, voicemail and call recordings, users and roles with
  rights, audit log, local users, licenses with an update period. Upgrading from 1.x:
  [UPGRADE.md](UPGRADE.md).
- 2.0.1: journal right *Calls of my queues*, queues assignable per user.
