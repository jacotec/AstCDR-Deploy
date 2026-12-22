# Changelog

What changed in each AstCDR release. AstCDR shows a notice when a newer version is out
(**Administration → Updates**); how to update: [UPGRADE.md](UPGRADE.md).

Your `config.yaml` keeps working across updates — new settings always come with a default.
A release that needs a manual step says so under **Action required**.

## 2.2.2

2026-12-22

- **SIP trace: easier to read columns:** each trunk or phone now stands next to the
  Asterisk address it talks to. In calls started by Asterisk (click-to-dial, callback) with
  several Asterisk ports, both Asterisk columns were on the left and all arrows crossed.

## 2.2.1

2026-12-20

- **Full window width on wide screens:** the pages no longer stop at 1800 pixels. The
  journal, costs, statistics and phone book use the width up to 2560 pixels, so more
  columns fit side by side; the panel header and the SIP pages use the full width.
- **Phone book: entries per page:** below a long phone book you choose 50, 100, 250 or
  500 entries per page (default 100), like on the SIP page; AstCDR remembers the choice
  for you. The page navigator now shows page numbers.
- **App no longer asks before leaving when you follow a link inside AstCDR:** e.g.
  **Details** on the costs page, or changing *per page* in the journal, asked "Leave app?"
  although you only moved to another page. Closing the app still asks.
- **SIP search: registrations follow the searched period:** a phone keeps one Call-ID for
  its registration for hours, so a search for the last hour listed it with its start time
  from the afternoon and opened all of its messages. Now registrations, subscriptions and
  keepalives show their last message within the period (with *since …*), and the ladder and
  exports show only that period, with **Show all** for the rest. Calls stay complete.

## 2.2.0

2026-12-18

- **SIP trace — replaces Homer (licensed version):** Asterisk sends its SIP signalling to
  AstCDR via HEP (new container `cdrj-hep`). In the journal, every call gets a **Show SIP
  flow** button in its details: a ladder diagram of all legs (trunk, Asterisk, phones),
  click an arrow to read the SIP message as raw text. **Export** a call as text (ready to
  hand over for analysis, credentials masked), as a PDF with the coloured ladder diagram and
  every message, or as `.pcap` for Wireshark. A new **SIP**
  view searches all SIP traffic by time, number/extension, trunk, IP, device, method,
  response and Call-ID — no Grafana. Retention is set separately for calls and for
  keepalives/registrations; AstCDR can forward everything unchanged to an existing Homer.
  The RTCP voice-quality reports are stored too and can be shown with one click (hidden by default); reports
  a provider sends from a separate media server appear in that provider's column.
  Set up under **Administration → SIP trace**; visible to roles with the new right
  **SIP trace**. See [CONFIGURATION.md](CONFIGURATION.md#sip-trace-licensed-version).
  **Action required:** run the installer (or `docker compose up -d`) so the new
  container starts, then create `/etc/asterisk/hep.conf` as shown on the admin page.
- **Fewer questions when updating with the installer:** the update refreshes the
  database grants without asking. It keeps the password of the read-only database user
  (so `.env` stays valid) and only adds missing grants. If that fails, the update goes on
  with a warning instead of stopping before the restart. Run by hand,
  `setup-db-user.sh` asks as before; `ASTCDR_DB_KEEP=1 ./setup-db-user.sh` refreshes
  without questions.

## 2.1.6

2026-12-17

- **Maximum pause duration for queue agents:** a forgotten queue pause no longer blocks
  calls for hours. Set a maximum per **role** (the longest of a user's roles applies),
  override it per **user** (*As roles*, *No limit* or an own duration) and give single
  **pause reasons** a duration, e.g. `Lunch = 1:00` under Admin → Extensions (the
  shorter limit counts). 5 minutes to 24 hours. When the time is up, AstCDR ends the pause
  automatically, records it in the audit log and emails the owner of the extension; the
  panel shows when a pause ends. Works with the operator panel, however the pause was set.
- **Call-IDs for calls that were not established:** a call that failed (busy,
  rejected, unreachable, nobody answered) now shows **SIP Call-ID** with a **Details**
  button in the call details, listing the Call-ID and signaling address of each
  channel, ready to paste into Homer. Answered calls additionally list the channels
  that only rang (e.g. the other phones of a ring group). Needs codec capture and the
  right *Technical details*; applies to calls made after the update.
- **Panel: locked conference rooms:** after **Lock room** the room now shows a padlock
  next to the participant count, and its menu offers **Unlock room**. Before, the panel
  did not notice the lock (Asterisk reports it to no one), so the room could not be
  unlocked from the panel. A room a leader locked with the phone keys shows the padlock
  within five minutes.

## 2.1.5

2026-12-07

- **App asks before closing on every page:** the prompt before the app window closes now
  comes on every page of the installed app (journal, costs, statistics, phonebook,
  administration …), not only in the panel. The setting is now called **App: ask before
  closing** (**Account → This device**). The browser only shows the prompt once you have
  clicked or typed something on the page that is open — a browser safeguard no page can
  get around.
- **Allowlist names:** the CID prefix of the inbound route (`Zen:` …) is no longer copied
  into the allowlist with a caller's name. With a name it piled up on every call
  (`Zen:Zen:Bakery Smith`); a caller name that was nothing but the prefix could have been
  written as the whole "name" — CallerID Superfecta would then return just that, and the
  phone would show the prefix without the number. Names with a prefix now lose it
  (`Zen:Bakery Smith` → `Bakery Smith`); such entries written by AstCDR earlier are
  corrected on the next run (a bare prefix goes back to `automatically added`). The name
  suggested when you save a journal number as a speed dial or phonebook entry drops the
  prefix as well.

## 2.1.4

2026-12-04

- **Phone links:** click a `tel:` or `sip:` link (CRM, web page, web mailer) and your desk
  dials it — no browser extension needed. Needs the panel and the right *Dial*.
  - **In the browser:** switch it on per browser under **Account → Phone links**;
    **Stop dialling here** undoes it (Edge has no settings page for that any more).
  - **Installed as an app:** nothing to switch on — the app takes phone links by itself,
    from browser tabs as well as from Outlook, Teams or PDFs, and dials in the app window
    that is already open instead of opening a second one. An app installed before this
    update learns phone links after a restart — if not, reinstall it.
  - [USER-GUIDE.md](USER-GUIDE.md) → *Phone links*.
- **Panel app asks before closing:** the app window's close button cannot be hidden, so the
  panel in the installed app now asks before its window closes (the browser's *Leave
  site?* dialog). Moving to another page via the menu does not ask. Off per device under
  **Account → This device**.
- Buttons that should be hidden really are now: *Install as app*, *Delete* in the dialog
  for a new phonebook entry and *Allow notifications* in the panel no longer show when they
  do not apply.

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
