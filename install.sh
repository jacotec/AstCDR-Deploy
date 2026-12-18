#!/usr/bin/env bash
# AstCDR installer — sets up AstCDR on a FreePBX host (or any Debian/Ubuntu host with
# access to the FreePBX database). Run as root:
#
#     bash <(curl -fsSL https://raw.githubusercontent.com/jacotec/AstCDR-Deploy/main/install.sh)
#
# It asks for the install folder and the basic settings, creates .env and config.yaml
# from the fully commented examples (only the basics filled in, optional blocks commented
# out), creates the read-only database user when FreePBX runs on this host, pulls the
# images and starts AstCDR. Fine-tuning afterwards: CONFIGURATION.md.
#
# Run it again on an existing installation (or from inside its folder) and it offers an
# update instead: it fetches the new version first, checks the license against it, makes a
# backup and only then switches over.
#
# Rarely needed overrides: ASTCDR_REPO, ASTCDR_BRANCH, ASTCDR_IMAGE.
set -Eeuo pipefail

REPO="${ASTCDR_REPO:-https://github.com/jacotec/AstCDR-Deploy.git}"
BRANCH="${ASTCDR_BRANCH:-main}"
IMAGE="${ASTCDR_IMAGE:-ghcr.io/jacotec/astcdr:latest}"
DEFAULT_DIR="/opt/astcdr"
SOCKET="/var/run/mysqld/mysqld.sock"
DB_USER="cdrjournal_ro"
CONTAINER_UID=10001          # the containers run as this user

if [ -t 1 ]; then
  B=$'\e[1m'; G=$'\e[32m'; Y=$'\e[33m'; R=$'\e[31m'; N=$'\e[0m'
else
  B=""; G=""; Y=""; R=""; N=""
fi

say()     { printf '%s\n' "$*"; }
info()    { printf '\n%s==> %s%s\n' "$G$B" "$*" "$N"; }
section() { printf '\n%s--- %s ---%s\n' "$B" "$*" "$N"; }
warn()    { printf '%sWARNING:%s %s\n' "$Y$B" "$N" "$*" >&2; }
die()     { printf '\n%sERROR:%s %s\n' "$R$B" "$N" "$*" >&2; exit 1; }

# ask VAR "Question" [default]
ask() {
  local __var=$1 __q=$2 __def=${3:-} __ans
  if [ -n "$__def" ]; then read -rp "$__q [$__def]: " __ans; else read -rp "$__q: " __ans; fi
  __ans="$(trim "$__ans")"
  printf -v "$__var" '%s' "${__ans:-$__def}"
}

# ask_yn "Question" Y|N  -> exit code 0 = yes
ask_yn() {
  local q=$1 def=${2:-N} ans hint="[y/N]"
  [ "$def" = Y ] && hint="[Y/n]"
  while :; do
    read -rp "$q $hint " ans
    case "${ans:-$def}" in
      y|Y|yes|Yes|j|J) return 0 ;;
      n|N|no|No)       return 1 ;;
    esac
  done
}

# ask_secret VAR "Question" min_length
ask_secret() {
  local __var=$1 __q=$2 __min=${3:-1} a b
  while :; do
    read -rsp "$__q: " a; echo
    if [ "${#a}" -lt "$__min" ]; then say "  At least $__min characters, please."; continue; fi
    read -rsp "Repeat: " b; echo
    [ "$a" = "$b" ] && break
    say "  The two entries do not match — once more."
  done
  printf -v "$__var" '%s' "$a"
}

rand_hex() { head -c "${1:-24}" /dev/urandom | od -An -tx1 | tr -d ' \n'; }

trim() { local s=$1; s="${s#"${s%%[![:space:]]*}"}"; printf '%s' "${s%"${s##*[![:space:]]}"}"; }

port_in_use() {
  command -v ss >/dev/null 2>&1 || return 1
  [ -n "$(ss -Htln "sport = :$1" 2>/dev/null || true)" ]
}

valid_port() { [[ "$1" =~ ^[0-9]+$ ]] && [ "$1" -ge 1 ] && [ "$1" -le 65535 ]; }

# set_env KEY VALUE FILE — set KEY in an .env file: replace the active or commented line,
# otherwise append. Owner and mode of the file stay as they are.
set_env() {
  local key=$1 val=$2 file=$3 tmp
  tmp="$(mktemp)"
  awk -v k="$key" -v v="$val" '
    !done && ($0 ~ "^" k "=" || $0 ~ "^# *" k "=") { print k "=" v; done = 1; next }
    { print }
    END { if (!done) print k "=" v }' "$file" >"$tmp"
  cat "$tmp" >"$file"
  rm -f "$tmp"
}

# env_value KEY FILE — value of an active KEY=... line (empty if missing)
env_value() { sed -n "s/^$1=//p" "$2" 2>/dev/null | tail -n 1; }

on_error() {
  printf '\n%sThe installation stopped (line %s).%s Fix the cause shown above and run the\n' \
    "$R$B" "$1" "$N" >&2
  printf 'installer again — nothing outside the install folder needs cleaning up.\n' >&2
}

# --------------------------------------------------------------------------- #
# Prerequisites
# --------------------------------------------------------------------------- #

check_system() {
  [ "$(id -u)" = 0 ] || die "Please run the installer as root (e.g. 'sudo -i' first)."
  [ "$(uname -m)" = x86_64 ] || die "AstCDR images are built for x86-64 (this host: $(uname -m))."
  [ -r /etc/os-release ] && . /etc/os-release
  OS_ID="${ID:-unknown}"
  OS_CODENAME="${VERSION_CODENAME:-}"
}

apt_install() {
  command -v apt-get >/dev/null 2>&1 || die "No apt-get here — please install: $*"
  DEBIAN_FRONTEND=noninteractive apt-get update -qq
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "$@"
}

ensure_tools() {
  local missing=()
  for t in git curl; do command -v "$t" >/dev/null 2>&1 || missing+=("$t"); done
  [ "${#missing[@]}" -eq 0 ] && return
  say "These tools are missing: ${missing[*]}"
  ask_yn "Install them now (apt-get)?" Y || die "Please install ${missing[*]} and run the installer again."
  apt_install "${missing[@]}"
}

install_docker() {
  case "$OS_ID" in
    debian|ubuntu) ;;
    *) die "Automatic Docker setup supports Debian and Ubuntu only (this host: $OS_ID).
       Install Docker Engine + Compose plugin yourself (https://docs.docker.com/engine/install/)
       and run the installer again." ;;
  esac
  [ -n "$OS_CODENAME" ] || die "Could not determine the release codename from /etc/os-release."
  info "Installing Docker from Docker's official apt repository"
  apt_install ca-certificates curl
  install -m 0755 -d /etc/apt/keyrings
  curl -fsSL "https://download.docker.com/linux/$OS_ID/gpg" -o /etc/apt/keyrings/docker.asc
  chmod a+r /etc/apt/keyrings/docker.asc
  printf 'deb [arch=%s signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/%s %s stable\n' \
    "$(dpkg --print-architecture)" "$OS_ID" "$OS_CODENAME" > /etc/apt/sources.list.d/docker.list
  apt_install docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
  systemctl enable --now docker
}

ensure_docker() {
  if ! command -v docker >/dev/null 2>&1; then
    section "Docker"
    say "Docker is not installed. AstCDR runs as Docker containers."
    say "The installer can set it up from Docker's official apt repository"
    say "(download.docker.com — packages docker-ce and docker-compose-plugin)."
    ask_yn "Install Docker now?" Y || die "Please install Docker and run the installer again."
    install_docker
  elif ! docker compose version >/dev/null 2>&1; then
    section "Docker"
    say "Docker is installed, but the Compose plugin ('docker compose') is missing."
    ask_yn "Install docker-compose-plugin now (apt-get)?" Y \
      || die "Please install the Docker Compose plugin and run the installer again."
    apt_install docker-compose-plugin \
      || die "Installing docker-compose-plugin failed. If Docker came from Debian's own
       packages (docker.io), install Docker from https://docs.docker.com/engine/install/ instead."
  fi
  if ! docker info >/dev/null 2>&1; then
    systemctl start docker 2>/dev/null || true
    docker info >/dev/null 2>&1 || die "The Docker daemon is not running ('systemctl status docker')."
  fi
  say "Docker: $(docker --version | sed 's/,.*//'), $(docker compose version --short 2>/dev/null || echo compose)"
}

# --------------------------------------------------------------------------- #
# Existing installation -> update
# --------------------------------------------------------------------------- #

image_version() {   # image_version IMAGE -> version inside that image (or empty)
  docker run --rm --network none "$1"     python -c 'from app.version import VERSION; print(VERSION)' 2>/dev/null || true
}

# The license must cover the NEW version — otherwise AstCDR would quietly fall back to the
# free version after the update. Checked with the new image before anything is switched.
check_license() {
  local img=$1 out rc=0
  [ -f "$DIR/license/astcdr.lic" ] || return 0
  out="$(docker run --rm --network none -v "$DIR/license:/app/license:ro"            -e CDRJ_LICENSE=/app/license/astcdr.lic "$img" python -m app.license 2>&1)" || rc=$?
  case "$rc" in
    0) say "  $out" ;;
    3) warn "$out"
       say "  Your data is kept; with a new license file everything is back at once."
       if ! ask_yn "Update anyway (AstCDR then runs as the free version)?" N; then
         say "Nothing was changed. Renew the license, put the new astcdr.lic into"
         say "$DIR/license/ and run the installer again."
         exit 0
       fi ;;
    4) warn "$out" ;;
    *) warn "Could not check the license against the new version — check it after the update." ;;
  esac
}

make_backup() {
  local rc=0
  if [ -z "$(docker compose ps -q --status running cdrj-ingest 2>/dev/null)" ]; then
    warn "cdrj-ingest is not running — no backup possible right now."
    ask_yn "Continue the update without a backup?" N || exit 1
    return
  fi
  info "Backing up (database, config.yaml, .env, license) into $DIR/backups"
  docker compose exec -T cdrj-ingest python -m app.backup create --kind full --stored-password     || rc=$?
  [ "$rc" = 0 ] && return
  say "No stored password for automatic backups (Admin -> Backup). Choose a password for"
  say "this backup — you need it to restore it:"
  rc=0
  docker compose exec cdrj-ingest python -m app.backup create --kind full || rc=$?
  [ "$rc" = 0 ] && return
  warn "The backup failed (see above)."
  ask_yn "Continue the update without a backup?" N || exit 1
}

# Things a new release may need on the host — checked on every update, so a missed manual
# step is repaired too. New entries go here, never as one-off steps of a single release.
ensure_host_state() {
  mkdir -p "$DIR/backups" "$DIR/license"
  chown "$CONTAINER_UID" "$DIR/backups"
  [ -e "$DIR/costs.yaml" ] || : > "$DIR/costs.yaml"
  if [ -f "$DIR/.env" ]; then
    [ "$(env_value ASTCDR_DIR "$DIR/.env")" = "$DIR" ] || set_env ASTCDR_DIR "$DIR" "$DIR/.env"
  fi
}

# A new release may need new grants. Only adds them, keeps the password (.env stays valid)
# and asks nothing; a failure never stops the update — the new version still starts.
refresh_grants() {
  [ -S "$SOCKET" ] && command -v mysql >/dev/null 2>&1 && [ -x ./setup-db-user.sh ] || return 0
  info "Refreshing the database grants (setup-db-user.sh)"
  local rc=0
  ASTCDR_DB_KEEP=1 ./setup-db-user.sh || rc=$?
  case "$rc" in
    0) ;;
    3) say "  AstCDR does not use '$DB_USER'@'localhost' here — nothing to refresh." ;;
    *) warn "Could not refresh the database grants — run 'sudo ./setup-db-user.sh' later."
       say "  The update continues; parts that need new grants may show numbers instead of names." ;;
  esac
}

do_update() {
  cd "$DIR"
  local img cur new
  img="$(env_value CDRJ_IMAGE .env)"
  img="${img:-$IMAGE}"

  info "Fetching the newest version ($img)"
  if ! docker pull "$img"; then
    docker image inspect "$img" >/dev/null 2>&1 || die "Could not pull $img (network/registry?)."
    warn "Could not pull $img — using the copy that is already on this host."
  fi
  cur="$(docker compose exec -T cdrj-web python -c 'from app.version import VERSION; print(VERSION)' 2>/dev/null || true)"
  new="$(image_version "$img")"
  say "  Installed: ${cur:-unknown}    New: ${new:-unknown}"
  if [ -n "$cur" ] && [ "$cur" = "$new" ]; then
    ask_yn "This is already the newest version. Refresh the files and restart anyway?" N || exit 0
  fi
  check_license "$img"
  if ask_yn "Make a backup before updating (recommended)?" Y; then make_backup; fi

  if [ -d .git ]; then
    info "Fetching the new startup files (git pull)"
    git pull --ff-only || die "git pull failed — local changes to docker-compose.yml? See UPGRADE.md."
    chmod +x ./*.sh 2>/dev/null || true
  else
    warn "$DIR is not a git checkout — copy the new files from the release tarball (UPGRADE.md)."
  fi
  ensure_host_state
  info "Pulling the remaining images"
  docker compose pull
  refresh_grants
  info "Restarting AstCDR"
  docker compose up -d
  say
  say "${G}${B}AstCDR ${new:-} is running.${N}  Logs: cd $DIR && docker compose logs -f"
}

# --------------------------------------------------------------------------- #
# Questions
# --------------------------------------------------------------------------- #

choose_dir() {
  section "Install folder"
  # Started from inside an installation (as the update page suggests): that is the default
  if [ -f "$PWD/.env" ] && [ -f "$PWD/docker-compose.yml" ]; then DEFAULT_DIR="$PWD"; fi
  while :; do
    ask DIR "Where should AstCDR be installed?" "$DEFAULT_DIR"
    case "$DIR" in /*) ;; *) say "  Please give an absolute path (starting with /)."; continue ;; esac
    DIR="${DIR%/}"
    break
  done
  if [ -f "$DIR/.env" ] || [ -f "$DIR/config.yaml" ]; then
    say "AstCDR is already installed in $DIR."
    if ask_yn "Update it to the newest version now?" Y; then do_update; fi
    exit 0
  fi
  REUSE=0
  if [ -d "$DIR" ] && [ -n "$(ls -A "$DIR" 2>/dev/null)" ]; then
    if [ -d "$DIR/.git" ] && git -C "$DIR" remote get-url origin 2>/dev/null | grep -q 'AstCDR-Deploy'; then
      REUSE=1     # an earlier, unfinished run — continue with this checkout
    else
      die "$DIR exists and is not empty. Choose another folder or empty it first."
    fi
  fi
}

detect_timezone() {
  local tz=""
  tz="$(timedatectl show -p Timezone --value 2>/dev/null || true)"
  [ -z "$tz" ] && [ -r /etc/timezone ] && tz="$(cat /etc/timezone)"
  echo "${tz:-Europe/Berlin}"
}

region_for_tz() {
  case "$1" in
    Europe/Berlin|Europe/Busingen) echo DE ;;
    Europe/Vienna) echo AT ;;
    Europe/Zurich) echo CH ;;
    Europe/Vaduz) echo LI ;;
    Europe/Luxembourg) echo LU ;;
    Europe/Amsterdam) echo NL ;;
    Europe/Brussels) echo BE ;;
    Europe/Paris) echo FR ;;
    Europe/Rome) echo IT ;;
    Europe/Madrid) echo ES ;;
    Europe/London) echo GB ;;
    Europe/Dublin) echo IE ;;
    Europe/Warsaw) echo PL ;;
    Europe/Prague) echo CZ ;;
    Europe/Copenhagen) echo DK ;;
    Europe/Stockholm) echo SE ;;
    Europe/Oslo) echo NO ;;
    America/New_York|America/Chicago|America/Denver|America/Los_Angeles|America/Phoenix) echo US ;;
    *) echo DE ;;
  esac
}

ask_web() {
  section "Web access"
  while :; do
    ask WEB_PORT "Web port of AstCDR on this host" 3000
    valid_port "$WEB_PORT" || { say "  Not a valid port."; continue; }
    if port_in_use "$WEB_PORT"; then say "  Port $WEB_PORT is already in use — choose another one."; continue; fi
    break
  done
  local ip
  ip="$(hostname -I 2>/dev/null | awk '{print $1}' || true)"
  [ -n "$ip" ] || ip="$(hostname)"
  say
  say "Public URL = the address users type into the browser. Behind a reverse proxy with TLS"
  say "(recommended) e.g. https://cdr.example.com — for a first test the plain address below."
  while :; do
    ask BASE_URL "Public URL" "http://$ip:$WEB_PORT"
    [[ "$BASE_URL" =~ ^https?://[^[:space:]/]+ ]] && break
    say "  Please start with http:// or https://"
  done
  BASE_URL="${BASE_URL%/}"

  ask TIMEZONE "Timezone" "$(detect_timezone)"
  [ -e "/usr/share/zoneinfo/$TIMEZONE" ] || warn "'$TIMEZONE' is unknown on this host — it is checked again later."
  while :; do
    ask GEO_REGION "Country of the PBX (two letters, for phone number formats)" "$(region_for_tz "$TIMEZONE")"
    [[ "$GEO_REGION" =~ ^[A-Za-z]{2}$ ]] && break
    say "  Two letters, please, e.g. DE, AT, CH, US."
  done
  GEO_REGION="${GEO_REGION^^}"

  CACHE_DB_PORT=5432
  while port_in_use "$CACHE_DB_PORT"; do CACHE_DB_PORT=$((CACHE_DB_PORT + 1)); done
  [ "$CACHE_DB_PORT" = 5432 ] || say "Port 5432 is taken — AstCDR's own database (cache) will use port $CACHE_DB_PORT."
}

print_remote_sql() {
  cat <<SQL

  Run this on the FreePBX host as root ('mysql'), then come back here:

    CREATE USER IF NOT EXISTS '$DB_USER'@'%' IDENTIFIED BY '$SOURCE_DB_PASSWORD';
    ALTER USER '$DB_USER'@'%' IDENTIFIED BY '$SOURCE_DB_PASSWORD';
    GRANT SELECT ON asteriskcdrdb.cdr TO '$DB_USER'@'%';
    GRANT SELECT ON asteriskcdrdb.cel TO '$DB_USER'@'%';
    FLUSH PRIVILEGES;

  (Simpler: copy setup-db-user.sh from this folder to the PBX and run it there — it also
   adds the read-only name columns for operator panel and phone books. Restrict '%' to
   this host's address if you like, and mind MariaDB's bind-address and the firewall.)

SQL
}

ask_database() {
  section "FreePBX database"
  LOCAL_DB=0
  if [ -S "$SOCKET" ] && command -v mysql >/dev/null 2>&1; then
    say "The FreePBX database (MariaDB) runs on this host."
    if ask_yn "Connect AstCDR to it via the local socket (recommended)?" Y; then LOCAL_DB=1; fi
  fi
  DB_HOST=""; DB_PORT=3306; SOURCE_DB_PASSWORD=""
  if [ "$LOCAL_DB" = 1 ]; then
    say "AstCDR reads it through a read-only user '$DB_USER' (SELECT only, never writes)."
    local exists
    exists="$(mysql -N -e "SELECT COUNT(*) FROM mysql.user WHERE user='$DB_USER' AND host='localhost'" 2>/dev/null || echo 0)"
    if [ "${exists:-0}" != 0 ]; then
      say "The user '$DB_USER' already exists (an earlier AstCDR?)."
      if ask_yn "Give it a new, random password? (Answer n to enter its current one.)" Y; then
        say "  OK — another AstCDR using this user would need the new password from .env."
      else
        while :; do
          ask_secret SOURCE_DB_PASSWORD "Current password of $DB_USER" 1
          if MYSQL_PWD="$SOURCE_DB_PASSWORD" mysql -u "$DB_USER" -e "SELECT 1" >/dev/null 2>&1; then break; fi
          say "  That password does not work — once more."
        done
      fi
    fi
    if [[ "$SOURCE_DB_PASSWORD" =~ [^A-Za-z0-9._@+-] ]]; then
      die "The current password contains characters that do not fit into .env (e.g. \$ or spaces).
       Run the installer again and let it set a new password."
    fi
    [ -n "$SOURCE_DB_PASSWORD" ] || SOURCE_DB_PASSWORD="$(rand_hex 24)"
  else
    say "AstCDR will reach the FreePBX database over the network."
    while :; do ask DB_HOST "Address of the FreePBX host" ""; [ -n "$DB_HOST" ] && break; done
    while :; do ask DB_PORT "MariaDB port" 3306; valid_port "$DB_PORT" && break; done
    if ask_yn "Does the read-only user '$DB_USER' already exist on the PBX?" N; then
      while :; do
        ask_secret SOURCE_DB_PASSWORD "Its password" 1
        [[ "$SOURCE_DB_PASSWORD" =~ ^[A-Za-z0-9._@+-]+$ ]] && break
        say "  This password contains characters that do not fit into .env (e.g. \$ or spaces)."
        say "  Please give the user a new password made of letters and digits."
      done
    else
      SOURCE_DB_PASSWORD="$(rand_hex 24)"
      print_remote_sql
      read -rp "Press Enter once the user exists on the PBX ... " _
    fi
  fi
}

ask_trunks() {
  section "Trunks (lines to your provider)"
  TRUNKS=""
  if [ "$LOCAL_DB" = 1 ]; then
    local rows
    rows="$(mysql -N -B -e "SELECT channelid, name FROM asterisk.trunks
                           WHERE disabled <> 'on' AND channelid <> '' ORDER BY trunkid" 2>/dev/null || true)"
    if [ -n "$rows" ]; then
      say "Trunks found in FreePBX:"
      while IFS=$'\t' read -r chan name; do say "  - $chan  ($name)"; done <<<"$rows"
      if ask_yn "Use them for the trunk column?" Y; then TRUNKS="$rows"; return; fi
    fi
  fi
  say "Trunk names as they appear in the channel (PJSIP/<name>-…), comma-separated."
  local list item items
  ask list "Trunk names (empty = none, you can add them later)" ""
  IFS=',' read -ra items <<<"$list"
  for item in "${items[@]}"; do
    item="$(trim "$item")"
    [ -n "$item" ] && TRUNKS+="$item"$'\t'"$item"$'\n'
  done
}

ask_admin() {
  section "Administrator (emergency account in config.yaml)"
  say "This account always works, even without single sign-on. Further users are created"
  say "later in the app (Admin -> Users)."
  while :; do
    ask ADMIN_USER "Username" admin
    [[ "$ADMIN_USER" =~ ^[A-Za-z0-9._@-]+$ ]] && break
    say "  Letters, digits and . _ @ - only."
  done
  ask ADMIN_EMAIL "E-mail (optional; links the account to a later OIDC login)" ""
  ask_secret ADMIN_PASSWORD "Password (at least 10 characters)" 10
}

confirm() {
  section "Summary"
  say "  Install folder:  $DIR"
  say "  Public URL:      $BASE_URL"
  say "  Web port:        $WEB_PORT"
  say "  Timezone:        $TIMEZONE  (country $GEO_REGION)"
  if [ "$LOCAL_DB" = 1 ]; then
    say "  Database:        FreePBX on this host (socket), user $DB_USER"
  else
    say "  Database:        $DB_HOST:$DB_PORT, user $DB_USER"
  fi
  local t
  t="$(printf '%s' "$TRUNKS" | cut -f1 | paste -sd, - | sed 's/,/, /g')"
  say "  Trunks:          ${t:-(none yet)}"
  say "  Administrator:   $ADMIN_USER"
  say "  Image:           $IMAGE"
  say
  ask_yn "Install now?" Y || { say "Nothing was changed."; exit 0; }
}

# --------------------------------------------------------------------------- #
# Installation
# --------------------------------------------------------------------------- #

render() {   # render config|env <example> <target>
  local kind=$1 src=$2 dst=$3 tmp
  tmp="$(mktemp "$dst.XXXXXX")"
  if ! docker run --rm -i --network none \
      -e ASTCDR_BASE_URL -e ASTCDR_TIMEZONE -e ASTCDR_DB_SOCKET -e ASTCDR_DB_HOST \
      -e ASTCDR_DB_PORT -e ASTCDR_ADMIN_USER -e ASTCDR_ADMIN_EMAIL -e ASTCDR_ADMIN_PASSWORD \
      -e ASTCDR_TRUNKS -e ASTCDR_GEO_REGION -e ASTCDR_SOURCE_DB_PASSWORD -e ASTCDR_WEB_PORT \
      -e ASTCDR_CACHE_DB_PORT \
      "$IMAGE" python -m app.install "$kind" <"$src" >"$tmp"; then
    rm -f "$tmp"
    die "Could not create $(basename "$dst") (see the message above)."
  fi
  mv "$tmp" "$dst"
}

install_files() {
  if [ "$REUSE" = 1 ]; then
    info "Updating the existing checkout in $DIR"
    git -C "$DIR" pull --ff-only
  else
    info "Downloading the AstCDR deploy files to $DIR"
    mkdir -p "$(dirname "$DIR")"
    git clone -q -b "$BRANCH" "$REPO" "$DIR"
  fi
  chmod +x "$DIR"/*.sh 2>/dev/null || true

  info "Pulling the AstCDR image ($IMAGE)"
  if ! docker pull "$IMAGE"; then
    docker image inspect "$IMAGE" >/dev/null 2>&1 || die "Could not pull $IMAGE (network/registry?)."
    warn "Could not pull $IMAGE — using the copy that is already on this host."
  fi

  info "Creating .env and config.yaml"
  export ASTCDR_BASE_URL="$BASE_URL" ASTCDR_TIMEZONE="$TIMEZONE" ASTCDR_GEO_REGION="$GEO_REGION"
  export ASTCDR_DB_HOST="$DB_HOST" ASTCDR_DB_PORT="$DB_PORT" ASTCDR_DB_SOCKET=""
  [ "$LOCAL_DB" = 1 ] && ASTCDR_DB_SOCKET="$SOCKET"
  export ASTCDR_ADMIN_USER="$ADMIN_USER" ASTCDR_ADMIN_EMAIL="$ADMIN_EMAIL"
  export ASTCDR_ADMIN_PASSWORD="$ADMIN_PASSWORD" ASTCDR_TRUNKS="$TRUNKS"
  export ASTCDR_SOURCE_DB_PASSWORD="$SOURCE_DB_PASSWORD" ASTCDR_WEB_PORT="$WEB_PORT"
  export ASTCDR_CACHE_DB_PORT="$CACHE_DB_PORT"
  umask 077
  render config "$DIR/config.example.yaml" "$DIR/config.yaml"
  render env "$DIR/.env.example" "$DIR/.env"
  umask 022
  unset ASTCDR_ADMIN_PASSWORD ADMIN_PASSWORD
  if [ "$IMAGE" != "ghcr.io/jacotec/astcdr:latest" ]; then   # keep the chosen image
    sed -i "s|^# CDRJ_IMAGE=.*|CDRJ_IMAGE=$IMAGE|" "$DIR/.env"
  fi
  set_env ASTCDR_DIR "$DIR" "$DIR/.env"       # shown in the command on the update page
  # Only root and the container user may read them (secrets, password hash)
  chown "$CONTAINER_UID" "$DIR/config.yaml" "$DIR/.env"
  chmod 600 "$DIR/config.yaml" "$DIR/.env"

  [ -e "$DIR/costs.yaml" ] || : > "$DIR/costs.yaml"     # empty = no call costs
  mkdir -p "$DIR/backups" "$DIR/license"
  chown "$CONTAINER_UID" "$DIR/backups"
  say "  $DIR/config.yaml, $DIR/.env, costs.yaml (empty), backups/"
}

setup_db_user() {
  [ "$LOCAL_DB" = 1 ] || return 0
  info "Creating the read-only database user '$DB_USER'"
  ASTCDR_DB_PASSWORD="$SOURCE_DB_PASSWORD" "$DIR/setup-db-user.sh"
}

start_stack() {
  info "Starting AstCDR"
  (cd "$DIR" && docker compose up -d)
  printf 'Waiting for the web interface '
  local i code=000
  for i in $(seq 1 60); do
    code="$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$WEB_PORT/" || true)"
    [ "$code" != 000 ] && break
    printf '.'; sleep 2
  done
  echo
  if [ "$code" = 000 ]; then
    warn "The web interface does not answer yet. Last log lines:"
    (cd "$DIR" && docker compose logs --tail 30 cdrj-web) || true
    say "Check with:  cd $DIR && docker compose ps && docker compose logs -f"
    return
  fi
  say "${G}The web interface is up.${N}"
}

firewall_hint() {
  command -v fwconsole >/dev/null 2>&1 || return 0
  section "FreePBX firewall"
  say "AstCDR uses this host's network, so the FreePBX firewall governs port $WEB_PORT."
  say "If your browser or reverse proxy is not in the Trusted zone, add in FreePBX:"
  say "  Connectivity -> Firewall -> Custom Services -> TCP $WEB_PORT, zone Local (or as needed)."
}

finish() {
  section "Done"
  say "  Open:            ${B}$BASE_URL${N}"
  say "  Sign in as:      $ADMIN_USER"
  say "  Folder:          $DIR  (config.yaml, .env, docs)"
  say
  say "  The first start reads your call history in the background — the journal fills up"
  say "  within minutes (watch: cd $DIR && docker compose logs -f cdrj-ingest)."
  say
  say "  Next steps (all described in $DIR):"
  case "$BASE_URL" in
    http://*) say "    - reverse proxy with TLS in front, then set app.base_url to the https address" ;;
    *)        say "    - point your reverse proxy (TLS) at port $WEB_PORT of this host" ;;
  esac
  say "    - single sign-on (OIDC):           OIDC.md"
  say "    - trunk labels, ignored calls …:   CONFIGURATION.md"
  say "    - call costs:                      COSTS.md"
  say "    - licence for the full version:    LICENSE.md"
  say "  Update later: run this installer again, or see UPGRADE.md."
}

main() {
  # Also works as 'curl … | bash': read the answers from the terminal, not from the pipe
  if [ ! -t 0 ]; then
    if [ -r /dev/tty ]; then exec </dev/tty; else die "The installer needs an interactive terminal."; fi
  fi
  trap 'on_error $LINENO' ERR

  say "${B}AstCDR installer${N}"
  say "Sets up AstCDR with Docker. Nothing is changed before the summary is confirmed,"
  say "except installing missing tools or Docker (each asked first)."

  check_system
  ensure_tools
  ensure_docker
  choose_dir
  ask_web
  ask_database
  ask_trunks
  ask_admin
  confirm
  install_files
  setup_db_user
  firewall_hint
  start_stack
  finish
}

main "$@"; exit $?
