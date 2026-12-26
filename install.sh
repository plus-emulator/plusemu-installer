#!/usr/bin/env bash
# PlusEMU hotel installer for Debian 12/13 and Ubuntu 22.04/24.04/26.04.
#
#   curl -fsSL https://raw.githubusercontent.com/plus-emulator/plusemu-installer/main/install.sh | sudo bash
#
# To try the hotel on your own PC only, at http://localhost: sudo bash install.sh --local
# (or PLUSEMU_LOCAL=1). A local install asks no domain and leaves the PC's own settings alone.
#
# Installs and wires together: PlusEMU (emulator) and Volt (client) from their
# latest GitHub releases, Atom CMS (website), MariaDB, PHP, nginx and the hotel
# files. Everything is self-hosted on this server; Cloudflare sits in front.
# Safe to run again: settings are reused and finished steps are kept.
#
# Unattended runs can preset the answers: PLUSEMU_DOMAIN, PLUSEMU_WS_URL,
# PLUSEMU_HOTEL_NAME, PLUSEMU_ADMIN_USER, PLUSEMU_ADMIN_EMAIL, PLUSEMU_YES=1.
# PLUSEMU_GUIDE_MODE=simple|advanced selects the final instructions only.
# PLUSEMU_CLOUDFLARE_TOKEN sets up Cloudflare with that API token; it is never saved.
# PLUSEMU_DISCORD_WEBHOOK sends health alerts to that Discord webhook ("off" turns them off).
# PLUSEMU_CROWDSEC=1 installs CrowdSec with the advanced guide (0 keeps it off).
# --remote-database <addresses> (or PLUSEMU_REMOTE_DATABASE) lets these IPv4 addresses or networks,
# separated by commas, reach the database on port 3306, for example from HeidiSQL. "off" closes it again.
# On an installed hotel, --remote-database changes only the database access and leaves the rest of the hotel alone.
# Choose local or Cloudflare R2 backups on an installed hotel: sudo plusemu-update --setup-backups
# --setup-ssh (or PLUSEMU_SETUP_SSH=1) asks for your SSH public key and then turns SSH password login off.
# PLUSEMU_SSH_KEY gives the public key to an unattended run.
# PLUSEMU_MANAGER=1 adds Plus Manager. On an installed hotel run sudo plusemu-update --install-manager.
# Update Plus Manager to its newest release with: sudo plusemu-update --update-manager
# Atom CMS updates only with: sudo plusemu-update --update-cms
# --with-air (or PLUSEMU_AIR=1) sets up the Habbo AIR client for players who use HabboCustomLauncher. Updates keep it on.
# On an installed hotel, turn it on with: sudo plusemu-update --with-air
# --language <code> (or PLUSEMU_LANGUAGE) shows the client texts, furniture names and website in that language:
# en, de, nl, fr, es, it, fi, tr or br. Updates keep it. On an installed hotel: sudo plusemu-update --language de
# PLUSEMU_CLIENT_THEMES=all|standard,liquid-glass,cyberpunk picks the client looks without the question: "standard" is
# the built-in look, the others are themes. At least one look stays on. Updates keep the choice and turn new themes on.
# Choose again on an installed hotel: sudo plusemu-update --themes
# --rust (or PLUSEMU_BACKEND=rust) makes the website with Atom Nuxt and atom-rust instead of Atom CMS. Atom CMS stays
# for housekeeping only. Switch an installed hotel with: sudo plusemu-update --rust. There is no way back to PHP.
# Change the website theme of an installed hotel: sudo plusemu-update --website-theme atom|dusk|official
set -Eeuo pipefail
shopt -u patsub_replacement 2> /dev/null || true # bash 5.2 would expand "&" in template values

INSTALLER_REPO=${INSTALLER_REPO:-plus-emulator/plusemu-installer}
INSTALLER_REF=${INSTALLER_REF:-main}
# The hotel files pack is rebuilt from the asset bucket and published on the rolling "hotel-files" release.
ASSET_PACK_URL=${ASSET_PACK_URL:-https://github.com/plus-emulator/plusemu-installer/releases/download/hotel-files/hotel-files.tar.gz}
EMULATOR_REPO=plus-emulator/PlusEMU
CLIENT_REPO=plus-emulator/Volt
# Set to install a build from another place instead of the latest release (recorded as version "custom").
EMULATOR_URL=${EMULATOR_URL:-}
CLIENT_URL=${CLIENT_URL:-}
ATOM_REPO=${ATOM_REPO:-https://github.com/atom-projects/atom-cms.git}
# "auto" picks the newest Atom CMS release, or ATOM_CMS_PIN for an older emulator (see atom_cms_ref).
ATOM_REF=${ATOM_REF:-auto}
ATOM_CMS_REPO='atom-projects/atom-cms'
ATOM_CMS_PIN=e9918ed69d4f255511623d69a47e9b2f8e200a28
# The Rust website: ready-built releases, x86_64 only.
ATOM_RUST_REPO='atom-projects/atom-rust'
ATOM_NUXT_REPO='atom-projects/atom-nuxt'

HOTEL_ROOT=/var/www/hotel
STATE_FILE=/etc/plusemu/hotel.env
VERSIONS_FILE=/etc/plusemu/versions.env
LOG=/var/log/plusemu-install.log
UPDATE_LOG=/var/log/plusemu-update.log
UPDATE_COMMAND=/usr/local/sbin/plusemu-update
BACKUP_ROOT=/var/backups/plusemu
KEEP_BACKUPS=3
NIGHTLY_ROOT=$BACKUP_ROOT/nightly
KEEP_NIGHTLY=7
RCLONE=/usr/local/lib/plusemu/rclone
BACKUP_COMMAND=/usr/local/sbin/plusemu-backup
BACKUP_CRON=/etc/cron.d/plusemu-backup
BACKUP_LOG=/var/log/plusemu-backup.log
CMS_CRON=/etc/cron.d/atom-cms
SSL_DIR=/etc/ssl/plusemu
LOCK_FILE=/run/plusemu-update.lock
UNIT_DIR=/etc/systemd/system
SSHD_DROPIN=/etc/ssh/sshd_config.d/10-plusemu.conf
NGINX_DIR=/etc/nginx
REAL_IP_CONF=$NGINX_DIR/conf.d/cloudflare-real-ip.conf
CLOUDFLARE_COMMAND=/usr/local/sbin/plusemu-cloudflare-ips
CPUINFO=/proc/cpuinfo
CLOUDFLARE_CRON=/etc/cron.d/plusemu-cloudflare-ips
CLOUDFLARE_LOG=/var/log/plusemu-cloudflare-ips.log
CLOUDFLARE_TAG=plusemu-cloudflare
UFW_DEFAULTS=/etc/default/ufw
DATABASE_TAG=plusemu-database
MARIADB_REMOTE_CONF=/etc/mysql/mariadb.conf.d/60-plusemu-remote.cnf
CF_API=https://api.cloudflare.com/client/v4
ORIGIN_CA_ROOT_URL=https://developers.cloudflare.com/ssl/static/origin_ca_rsa_root.pem
TTY=/dev/tty
LOGROTATE_CONF=/etc/logrotate.d/plusemu
JOURNALD_DROPIN=/etc/systemd/journald.conf.d/90-plusemu.conf
FAIL2BAN_JAIL=/etc/fail2ban/jail.d/plusemu.local
MANAGER_DIR=/opt/plus-manager
MANAGER_REPO=plus-emulator/plus-manager
MANAGER_CREDENTIALS=/etc/plusemu/manager-login
MANAGER_USER=plus-manager
HAB_CONVERTER=/usr/local/bin/hab-converter
MANAGER_SYSTEM_COMMAND=/usr/local/sbin/plus-manager-system
MANAGER_MAINTENANCE_COMMAND=/usr/local/sbin/plus-manager-maintenance
MANAGER_SUDOERS=/etc/sudoers.d/plus-manager
MANAGER_NGINX_SITES=/etc/nginx/plus-manager/sites.conf
MANAGER_NGINX_INCLUDE=/etc/nginx/conf.d/plus-manager-sites.conf
# The Manager itself needs nginx and MariaDB, so it may restart them but never stop them.
MANAGER_KEEP_RUNNING=nginx,mariadb
UFW=/usr/sbin/ufw
CAMERA_ENV=/etc/plusemu/camera.env
CAMERA_BROWSERS=/opt/plusemu-camera-browsers
CAMERA_APPARMOR=/etc/apparmor.d/plusemu-camera
AVATAR_SECRET_FILE=/etc/plusemu/avatar-imager.secret
AVATAR_CRON=/etc/cron.d/plusemu-avatars
HEALTH_COMMAND=/usr/local/sbin/plusemu-health
HEALTH_CRON=/etc/cron.d/plusemu-health
HEALTH_LOG=/var/log/plusemu-health.log
HEALTH_STATE=/var/lib/plusemu/health.state
CROWDSEC_DIR=/etc/crowdsec
CROWDSEC_REPO=https://packagecloud.io/crowdsec/crowdsec
CROWDSEC_KEYRING=/etc/apt/keyrings/crowdsec_crowdsec-archive-keyring.gpg
CROWDSEC_SOURCES=/etc/apt/sources.list.d/crowdsec_crowdsec.list
CROWDSEC_PIN=/etc/apt/preferences.d/crowdsec
CROWDSEC_WHITELIST=$CROWDSEC_DIR/parsers/s02-enrich/plusemu-whitelist.yaml
CROWDSEC_NGINX_CONF=$NGINX_DIR/conf.d/crowdsec_nginx.conf
# The emulator's API already uses 8080, CrowdSec's default port.
CROWDSEC_LAPI=127.0.0.1:8085
# The patched AIR client and Habbo's AIR texts, published by tools/patch-air-client.py.
AIR_MANIFEST_URL=${AIR_MANIFEST_URL:-https://assets.plusemu.dev/air/latest.json}
# The AIR client's game port: the emulator's Flash listener, open to every address.
AIR_PORT=30000
# The language packs (<code>.json manifests), published by tools/language-pack.py. English is the stock hotel files.
LANGUAGE_MANIFEST_URL=${LANGUAGE_MANIFEST_URL:-https://assets.plusemu.dev/language}
LANGUAGES='en de nl fr es it fi tr br'
MODE=install
PHP=8.5
NODE_MAJOR=22
TOTAL_STEPS=12
STEP=0
# The live status line under the current step. /run is writable by root only.
ACTIVITY_DIR=/run/plusemu-activity.$$

# ---------------------------------------------------------------- output

exec 3>&1
bold=$'\e[1m' green=$'\e[32m' red=$'\e[31m' yellow=$'\e[33m' cyan=$'\e[36m' reset=$'\e[0m'

say() {
    if [ -d "$ACTIVITY_DIR" ]; then printf '\r\e[K' >&3 2> /dev/null || true; fi
    printf '%s\n' "$*" >&3 2> /dev/null || true
    printf '%s\n' "$*" | sed 's/\x1b\[[0-9;]*m//g'
}
step() {
    STEP=$((STEP + 1))
    local filled='####################' empty='--------------------' count=$((20 * STEP / TOTAL_STEPS))
    say ""
    say "${bold}${cyan}[${filled:0:count}${empty:count}] [$STEP/$TOTAL_STEPS]${reset} ${bold}$*${reset}"
    activity_start
}

# While a step runs, a line under it shows a spinner and the time the step takes, so a long step never looks frozen.
# It runs only on a terminal, and pauses for questions and download progress bars.
activity_ticker() {
    local frames="|/-\\" i=0 start now elapsed hint
    while kill -0 "$$" 2> /dev/null && [ -d "$ACTIVITY_DIR" ]; do
        if [ ! -e "$ACTIVITY_DIR/pause" ] && read -r start < "$ACTIVITY_DIR/start" 2> /dev/null; then
            printf -v now '%(%s)T' -1
            elapsed=$((now - start))
            hint=''
            if [ "$elapsed" -ge 60 ]; then hint=' Still working. This step can take a few minutes.'; fi
            printf '\r      %s %dm %02ds%s\e[K' "${frames:i % 4:1}" $((elapsed / 60)) $((elapsed % 60)) "$hint" >&3 2> /dev/null || true
        fi
        i=$((i + 1))
        sleep 0.2
    done
}

activity_start() { # starts the line, or shows it again, counting from now
    [ -t 3 ] || return 0
    if mkdir -m 700 "$ACTIVITY_DIR" 2> /dev/null; then
        (
            trap - ERR EXIT
            set +e
            activity_ticker
        ) 9>&- < /dev/null > /dev/null 2>&1 &
        echo "$!" > "$ACTIVITY_DIR/pid"
    fi
    activity_resume
}

activity_resume() { # shows the line again after a pause, counting from now; questions before the first step stay plain
    [ -O "$ACTIVITY_DIR" ] || return 0
    printf '%(%s)T\n' -1 > "$ACTIVITY_DIR/start"
    rm -f "$ACTIVITY_DIR/pause"
}

activity_pause() { # hides the line, for a question or a progress bar
    [ -O "$ACTIVITY_DIR" ] || return 0
    touch "$ACTIVITY_DIR/pause"
    sleep 0.25
    printf '\r\e[K' >&3 2> /dev/null || true
}

activity_stop() { # removes the line before the installer ends
    local pid
    [ -O "$ACTIVITY_DIR" ] || return 0
    pid=$(< "$ACTIVITY_DIR/pid") || pid=''
    rm -rf "$ACTIVITY_DIR"
    if [ -n "$pid" ]; then kill "$pid" 2> /dev/null || true; fi
    printf '\r\e[K' >&3 2> /dev/null || true
}
ok() { say "      ${green}✓${reset} $*"; }
die() { say ""; say "${red}${bold}✗ $*${reset}"; exit 1; }

on_error() {
    local code=$? line=$1 last
    # A failing ( subshell ) also runs this trap; only the main shell reports.
    [ "$BASHPID" = "$$" ] || exit "$code"
    last=$(tail -n 15 "$LOG")
    say ""
    say "${red}${bold}✗ Something went wrong (line $line, exit code $code).${reset}"
    say "  The last lines of the log:"
    printf '%s\n' "$last" | sed 's/^/    /' >&3 2> /dev/null || true
    say ""
    say "  Full log: ${bold}$LOG${reset}"
    if [ -f "$STATE_FILE" ]; then
        say "  Saved passwords: sudo cat $STATE_FILE (keep this file private)."
    fi
    if [ "$MODE" = update ]; then
        say "  The update stopped. Ask for help on DevBest with the log if you need it."
    else
        say "  Fix the problem (or ask for help on DevBest with the log), then run the installer again."
        say "  It continues where it stopped."
    fi
    exit "$code"
}

ask() { # ask <variable> <question> [default]
    local var=$1 question=$2 default=${3:-} answer
    if [ -n "$default" ]; then question="$question ${bold}[$default]${reset}"; fi
    activity_pause
    printf '  %s: ' "$question" >&3
    if ! read -r answer < "$TTY" 2> /dev/null; then
        # No terminal (an unattended run): only questions with a default can be answered.
        [ -n "$default" ] || die "No answer for \"$2\". Run the installer in a terminal, or preset the PLUSEMU_* answers."
    fi
    printf -v "$var" '%s' "${answer:-$default}"
    activity_resume
}

# ---------------------------------------------------------------- helpers

random_secret() { tr -dc 'A-Za-z0-9' < /dev/urandom | head -c "${1:-32}" || true; }

# Keep database passwords and URL tokens alphanumeric. Atom requires at least
# 12 characters, mixed case, a number and a symbol; retain 16 random characters.
admin_password() {
    local secret
    secret=$(random_secret 16)
    [ "${#secret}" -eq 16 ] || return 1
    printf '%sAa1!' "$secret"
}

repair_admin_password() {
    # Only called while CMS setup is incomplete; never rotate an installed login.
    if [[ ${#ADMIN_PASSWORD} -lt 12 || $ADMIN_PASSWORD != *[A-Z]* ||
        $ADMIN_PASSWORD != *[a-z]* || $ADMIN_PASSWORD != *[0-9]* ||
        $ADMIN_PASSWORD != *[^a-zA-Z0-9[:space:]]* ]]; then
        ADMIN_PASSWORD=$(admin_password)
        save_state
        say "  Replaced the saved admin password to meet Atom's requirements. Saved in $STATE_FILE."
    fi
}

render() { # render <template> <output> [certificate fragment]: replace {{KEY}} with shell variable KEY
    local content key certificate_steps=""
    content=$(< "$1")
    if [ -n "${3-}" ]; then certificate_steps=$(< "$3"); fi
    content=${content//"{{CERTIFICATE_STEPS}}"/"$certificate_steps"}
    # The fragments come first, so the placeholders inside them are filled too.
    for key in CLOUDFLARE_STATUS MANUAL_START MANUAL_END GUIDE_INTRO GAME_ADDRESS_ITEM DOMAIN SITE_URL SOCKET_URL FURNIDATA_URL SERVER_IP WS_HOST HOTEL_NAME ADMIN_USER ADMIN_EMAIL \
        CREDENTIALS_FILE RESTART_COMMAND LOG_COMMAND WS_DNS_ROW GUIDE_MODE_TITLE GUIDE_MODE_DETAILS CERTIFICATE_EXPIRES CLOUDFLARE_ERROR_HTML \
        CREDENTIALS_COMMAND START_COMMAND STOP_COMMAND START_ALL_COMMAND STOP_ALL_COMMAND HEALTH_RUN UPDATE_RUN BACKUP_RUN BACKUP_DIR SERVER_INSTALL LOCAL_FLAG; do
        content=${content//"{{$key}}"/${!key-}}
    done
    printf '%s\n' "$content" > "$2"
}

env_value() { sed -n "s/^$2=\"\{0,1\}\([^\"]*\)\"\{0,1\}\$/\1/p" "$1" | tail -n 1; } # env_value <file> <KEY>: the value of KEY in a .env file

set_env() { # set_env <file> <KEY> <value>: replace or append KEY=value in a .env file
    local file=$1 key=$2 value=$3
    value=${value//\\/\\\\}
    value=${value//\"/\\\"}
    if grep -q "^$key=" "$file"; then
        sed -i "s|^$key=.*|$key=\"${value//|/\\|}\"|" "$file"
    else
        printf '%s="%s"\n' "$key" "$value" >> "$file"
    fi
}

website_setting() { # website_setting <KEY> <value>: in Atom CMS's .env, and in atom-rust's on a Rust hotel; the caller caches Atom CMS's settings
    local rust=$HOTEL_ROOT/atom-rust/.env
    set_env "$HOTEL_ROOT/cms/.env" "$1" "$2"
    if [ -f "$rust" ]; then set_env "$rust" "$1" "$2" && systemctl try-restart atom-rust; fi
}

clone() { # clone <repo> <branch or commit> <dir>: shallow checkout of exactly that ref
    if [ ! -d "$3/.git" ]; then
        rm -rf "$3"
        git init -q "$3"
        git -C "$3" remote add origin "$1"
    fi
    git -C "$3" fetch --depth 1 origin "$2"
    git -C "$3" reset -q --hard FETCH_HEAD
}

sql() { mariadb --protocol=socket -uroot "$@"; }

is_local() { [ "${LOCAL:-no}" = yes ]; }

site_url() { if is_local; then printf 'http://localhost'; else printf 'https://%s' "$DOMAIN"; fi; }

replace_file() { # replace_file <file>: stdin becomes its content, as a whole, so a kill or a full disk leaves the old file
    (umask 077 && cat > "$1.new") && sync "$1.new" && mv -f "$1.new" "$1"
}

save_state() {
    install -d -m 700 "$(dirname "$STATE_FILE")"
    replace_file "$STATE_FILE" <<EOF || return 1
DOMAIN='$DOMAIN'
WS_URL='$WS_URL'
HOTEL_NAME='${HOTEL_NAME//\'/}'
ADMIN_USER='$ADMIN_USER'
ADMIN_EMAIL='$ADMIN_EMAIL'
ADMIN_PASSWORD='$ADMIN_PASSWORD'
DB_PASSWORD='$DB_PASSWORD'
GUIDE_TOKEN='$GUIDE_TOKEN'
GUIDE_MODE='${GUIDE_MODE:-simple}'
CLOUDFLARE_SETUP='${CLOUDFLARE_SETUP:-}'
CLOUDFLARE_CERT_EXPIRES='${CLOUDFLARE_CERT_EXPIRES:-}'
DISCORD_WEBHOOK='${DISCORD_WEBHOOK:-}'
CROWDSEC='${CROWDSEC:-}'
LOCAL='${LOCAL:-no}'
REMOTE_DATABASE='${REMOTE_DATABASE:-}'
AIR='${AIR:-}'
AIR_GAME_HOST='${AIR_GAME_HOST:-}'
HOTEL_LANGUAGE='${HOTEL_LANGUAGE:-en}'
HOTEL_THEME='${HOTEL_THEME:-dusk}'
FURNI_LANGUAGE='${FURNI_LANGUAGE:-en}'
CLIENT_THEMES_OFF='${CLIENT_THEMES_OFF:-}'
BACKEND='${BACKEND:-php}'
INSTALL_MANAGER='${INSTALL_MANAGER:-no}'
EOF
    umask 022
}

save_versions() {
    install -d -m 700 "$(dirname "$VERSIONS_FILE")"
    printf "EMULATOR_VERSION='%s'\nCLIENT_VERSION='%s'\nASSETS_VERSION='%s'\nATOM_RUST='%s'\nATOM_NUXT='%s'\nATOM_CMS='%s'\nATOM_CMS_COMMIT='%s'\n" \
        "$EMULATOR_VERSION" "$CLIENT_VERSION" "$ASSETS_VERSION" "${ATOM_RUST:-}" "${ATOM_NUXT:-}" "${ATOM_CMS:-}" "${ATOM_CMS_COMMIT:-}" | replace_file "$VERSIONS_FILE"
}

read_versions() { # read_versions <file>: what a missing or damaged file does not say is unknown
    EMULATOR_VERSION=unknown CLIENT_VERSION=unknown ASSETS_VERSION=unknown ATOM_RUST='' ATOM_NUXT='' ATOM_CMS='' ATOM_CMS_COMMIT=''
    # shellcheck disable=SC1090
    if [ -f "$1" ] && bash -n "$1"; then . "$1" || true; fi
}

require_free_space() { # require_free_space <GB> [path]
    local free_gb
    free_gb=$(df -BG --output=avail "${2:-/}" | tail -1 | tr -dc 0-9)
    [ "$free_gb" -ge "$1" ] || die "Not enough disk space: ${free_gb} GB free, at least $1 GB needed."
}

release_version() { # release_version <owner/repo> <custom URL>: the tag of the newest release
    if [ -n "$2" ]; then
        printf custom
        return
    fi
    local url
    url=$(curl -fsSI --retry 3 -o /dev/null -w '%{redirect_url}' "https://github.com/$1/releases/latest") || return 1
    [[ $url == */releases/tag/* ]] || return 1
    printf '%s' "${url##*/releases/tag/}"
}

fetch_checked() { # fetch_checked <base URL> <asset> <file> [required]: checked against SHA256SUMS next to it; "required" refuses a release without one
    local base=$1 sums=$3.sums status expected
    if [ -t 3 ]; then
        activity_pause
        if ! curl -fL --retry 3 --progress-bar "$base/$2" -o "$3" 2>&3; then
            activity_resume
            return 1
        fi
        activity_resume
    else
        curl -fsSL --retry 3 "$base/$2" -o "$3" || return 1
    fi
    status=$(curl -sSL --retry 3 -o "$sums" -w '%{http_code}' "$base/SHA256SUMS") || status=000
    case $status in
        200) expected=$(awk -v file="$2" '$2 == file || $2 == "*" file {print $1}' "$sums") ;;
        404) rm -f "$sums"; [ "${4:-}" != required ] || die "$2 has no published checksum. Nothing was changed. Try again later."; return 0 ;; # older releases publish no checksums
        *) rm -f "$sums"; die "Could not download the checksums for $2. Nothing was changed. Try again later." ;;
    esac
    rm -f "$sums"
    if [ -z "$expected" ] || [ "$(sha256sum "$3" | cut -d' ' -f1)" != "$expected" ]; then
        die "The download of $2 does not match its published checksum. Nothing was changed. Try again later."
    fi
}

fetch_release() { # fetch_release <owner/repo> <tag> <asset> <file>
    fetch_checked "https://github.com/$1/releases/download/$2" "$3" "$4"
}

pack_version() { # the start of the hotel files pack's published checksum, or "custom" when it has none
    local sums status version
    sums=$(mktemp)
    status=$(curl -sSL --retry 3 -o "$sums" -w '%{http_code}' "${ASSET_PACK_URL%/*}/SHA256SUMS") || status=000
    case $status in
        200) version=$(awk -v file="${ASSET_PACK_URL##*/}" '$2 == file || $2 == "*" file {print substr($1, 1, 12)}' "$sums") ;;
        404) version=custom ;;
    esac
    rm -f "$sums"
    [ -n "${version:-}" ] || return 1
    printf '%s' "$version"
}

stage_emulator() { # stage_emulator <version> <dir>: unpack the emulator release into a new dir
    local file
    mkdir -p "$2"
    file=$(mktemp -p "$(dirname "$2")")
    if [ -n "$EMULATOR_URL" ]; then
        curl -fsSL --retry 3 "${EMULATOR_URL//ARCH/$ARCH}" -o "$file"
    else
        fetch_release "$EMULATOR_REPO" "$1" "plusemu-linux-$ARCH.tar.gz" "$file" || die "Could not download PlusEMU $1. Nothing was changed. Try again later."
    fi
    tar xzf "$file" --no-same-owner -C "$2"
    rm -f "$file"
    [ -x "$2/Plus Emulator" ] || die "The PlusEMU $1 download is incomplete. Nothing was changed. Try again later."
    # The plugins folder belongs to the hotel owner, so a release never brings files into it.
    rm -rf "${2:?}/plugins"
}

stage_client() { # stage_client <version> <dir> [themes dir]: unpack the client release into a new dir, and its theme folders into [themes dir]
    local file
    mkdir -p "$2"
    file=$(mktemp -p "$(dirname "$2")")
    if [ -n "$CLIENT_URL" ]; then
        curl -fsSL --retry 3 "$CLIENT_URL" -o "$file"
    else
        # Client releases made before the Volt rename ship the same build as octane-client.zip.
        fetch_release "$CLIENT_REPO" "$1" volt-client.zip "$file" 2> /dev/null ||
            fetch_release "$CLIENT_REPO" "$1" octane-client.zip "$file" || die "Could not download Volt $1. Nothing was changed. Try again later."
    fi
    unzip -q "$file" -d "$2"
    rm -f "$file"
    [ -f "$2/index.html" ] || die "The Volt $1 download is incomplete. Nothing was changed. Try again later."
    # The plugins and themes folders belong to the hotel owner, so a release never brings files into them.
    # The release's own themes wait apart; the owner picks which of them go into the themes folder.
    if [ -n "${3:-}" ] && [ -d "$2/themes" ]; then
        rm -rf "$3"
        mv "$2/themes" "$3"
        local folder ids
        ids=$(client_theme_ids "$3")
        for folder in "$3"/*; do
            if ! grep -qxF -- "${folder##*/}" <<< "$ids"; then rm -rf "$folder"; fi
        done
    fi
    rm -rf "${2:?}/plugins" "${2:?}/themes"
}

owner_folders() { # owner_folders <dir> <folder>...: creates the owner's folders that <dir> lacks, empty and readable by every service
    local dir=$1 folder
    shift
    for folder in "$@"; do
        if [ ! -d "$dir/$folder" ]; then install -d -m 755 "$dir/$folder"; fi
    done
}

wait_for_emulator() {
    # Any HTTP answer from the emulator's web server means it has started; releases differ in their routes.
    for _ in $(seq 1 60); do
        if [ "$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8080/api/gamedata/furnidata/version)" != 000 ]; then
            return 0
        fi
        sleep 2
    done
    journalctl -u plusemu -n 40 --no-pager
    return 1
}

install_update_command() {
    mkdir -p "$(dirname "$UPDATE_COMMAND")"
    # The running update command still reads its file, so the new one takes its place as a whole.
    cat > "$UPDATE_COMMAND.new" <<EOF
#!/usr/bin/env bash
# Installed by the PlusEMU installer. Updates the emulator, the Volt client and the hotel files with the newest installer:
#   sudo plusemu-update [--check] [--yes] [--update-cms] [--assets] [--rollback]
# Atom CMS updates only with: sudo plusemu-update --update-cms
# Change the website theme: sudo plusemu-update --website-theme atom|dusk|official
set -euo pipefail
script=\$(mktemp)
trap 'rm -f "\$script"' EXIT
curl -fsSL "https://raw.githubusercontent.com/$INSTALLER_REPO/$INSTALLER_REF/install.sh" -o "\$script"
bash "\$script" update "\$@"
EOF
    chmod 755 "$UPDATE_COMMAND.new"
    mv -f "$UPDATE_COMMAND.new" "$UPDATE_COMMAND"
}

# ---------------------------------------------------------------- steps

port_listener() { # port_listener <port>: "<program> <pid>" of what listens on that TCP port, if anything
    ss -Hltnp "sport = :$1" 2> /dev/null | grep -o 'users:(("[^"]*",pid=[0-9]*' | head -n 1 | sed 's/^users:(("//; s/",pid=/ /' || true
}

hotel_listener() { # hotel_listener <port> <program> <pid>: the program is the one the installer puts on that port
    case $1:$2 in
        80:nginx | 3306:mariadbd) return 0 ;;
        # Installing MariaDB would remove a MySQL server, so only MariaDB's mysqld counts.
        3306:mysqld) [[ $(dpkg-query -W -f='${Status}' mariadb-server 2> /dev/null) == *'ok installed'* ]] ;;
        2096:* | 8080:* | 30001:*) [ "$(readlink "/proc/$3/exe")" = "$HOTEL_ROOT/emulator/Plus Emulator" ] ;;
        8100:*) [ "$(readlink "/proc/$3/exe")" = "$HOTEL_ROOT/atom-rust/atom-rust" ] ;;
        3100:node) [ "$(readlink "/proc/$3/cwd")" = "$HOTEL_ROOT/atom-nuxt" ] ;;
        *) return 1 ;;
    esac
}

# A PC often runs other web servers or databases. The hotel needs their ports, so the install stops before it changes anything.
check_local_ports() {
    local port listener busy='' ports='80 3306 2096 8080 30001'
    if rust_on; then ports+=' 8100 3100'; fi
    for port in $ports; do
        listener=$(port_listener "$port")
        if [ -n "$listener" ] && ! hotel_listener "$port" "${listener% *}" "${listener##* }"; then
            busy+="${busy:+; }port $port is used by ${listener% *} (process ${listener##* })"
        fi
    done
    [ -n "$busy" ] || return 0
    die "The hotel needs ports that another program uses: $busy. Stop that program (for example: sudo systemctl stop <name>), then run the installer again. Nothing was changed."
}

preflight() { # preflight [free GB needed]
    [ "$(id -u)" -eq 0 ] || die "Please run this as root, with sudo."
    [ -r /etc/os-release ] || die "This installer supports Debian 12/13 and Ubuntu 22.04/24.04/26.04 only."
    # shellcheck disable=SC1091
    . /etc/os-release
    OS_ID=$ID OS_VERSION=${VERSION_ID:-} OS_CODENAME=${VERSION_CODENAME:-}
    case "$OS_ID:$OS_VERSION" in
        debian:12 | debian:13 | ubuntu:22.04 | ubuntu:24.04 | ubuntu:26.04) ;;
        *) die "Unsupported system: ${PRETTY_NAME:-unknown}. Use Debian 12/13 or Ubuntu 22.04/24.04/26.04." ;;
    esac
    case "$(uname -m)" in
        x86_64) ARCH=x64 ;;
        aarch64) ARCH=arm64 ;;
        *) die "Unsupported processor: $(uname -m). A 64-bit (x86_64 or arm64) server is required." ;;
    esac
    require_free_space "${1:-10}"
}

require_processor() { # the emulator's .NET runtime needs these x86-64 instructions; old virtual processor types lack them
    local flags flag missing=''
    [ "$(uname -m)" = x86_64 ] || return 0
    while IFS= read -r flags; do
        for flag in cx16 popcnt pni ssse3 sse4_1 sse4_2; do
            [[ " $flags " == *" $flag "* ]] || missing+=" $flag"
        done
        [ -z "$missing" ] || die "This server's processor cannot run PlusEMU: it lacks$missing. Nothing was changed. On a virtual server, ask your provider for a newer processor type (for example \"host\" or \"x86-64-v2\")."
    done < <(sed -n 's/^flags[[:space:]]*:[[:space:]]*//p' "$CPUINFO" 2> /dev/null)
}

load_installer_files() {
    # Templates ship next to this script. When run through `curl | bash` there
    # is no script directory, so the matching installer release is downloaded.
    [ -z "${TEMPLATES:-}" ] || return 0
    local here
    here=$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd || true)
    if [ -n "$here" ] && [ -f "$here/templates/setup-guide.html" ]; then
        TEMPLATES=$here/templates
        return
    fi
    INSTALLER_TMP=$(mktemp -d)
    activity_start
    curl -fsSL "https://codeload.github.com/$INSTALLER_REPO/tar.gz/$INSTALLER_REF" | tar xz -C "$INSTALLER_TMP" --strip-components 1
    TEMPLATES=$INSTALLER_TMP/templates
    if [ "$STEP" = 0 ]; then activity_stop; fi
}

select_guide_mode() {
    GUIDE_MODE=${GUIDE_MODE_OPTION:-${PLUSEMU_GUIDE_MODE:-${1:-simple}}}
    case "$GUIDE_MODE" in
        simple | advanced) ;;
        *) die "Guide mode must be simple or advanced (this selects instructions only)." ;;
    esac
}

# A saved hotel keeps its choice. Switching it would leave half a server on a PC, or a server without its protection.
select_local() { # select_local [saved choice]: sets LOCAL to yes or no
    local requested=${LOCAL_OPTION:-${PLUSEMU_LOCAL:-}} saved=${1:-}
    case $requested in
        1) requested=yes ;;
        0) requested=no ;;
        '') requested=${saved:-no} ;;
        *) die "PLUSEMU_LOCAL must be 1 (install on this PC only) or 0 (install a server)." ;;
    esac
    if [ -n "$saved" ] && [ "$requested" != "$saved" ]; then
        if [ "$saved" = yes ]; then
            die "This PC has a local hotel at http://localhost, and the installer cannot turn it into a server install. Nothing was changed. For a public hotel, run the installer without --local on your server."
        fi
        die "This server has a hotel for $DOMAIN, and the installer cannot turn it into a local install. Nothing was changed. Run the installer with --local on another PC."
    fi
    LOCAL=$requested
}

# Once on, the AIR client stays on: players' launchers keep the hotel's game address and handshake key.
select_air() { # select_air [saved choice]: sets AIR to yes with --with-air, PLUSEMU_AIR=1 or a saved yes, and to empty otherwise
    AIR=${1:-}
    if [ "${AIR_OPTION:-}" = 1 ] || [ "${PLUSEMU_AIR:-}" = 1 ]; then AIR=yes; fi
    if [ "$AIR" != yes ]; then AIR=; fi
}

air_on() { [ "${AIR:-}" = yes ]; }

theme_name() { # theme_name <answer>: atom, dusk or official for a number or name, nothing otherwise
    case ${1,,} in
        1 | atom) printf atom ;;
        2 | dusk) printf dusk ;;
        3 | official) printf official ;;
    esac
}

select_theme() { # sets HOTEL_THEME from PLUSEMU_THEME or the answer, and dusk otherwise
    if [ -n "${PLUSEMU_THEME:-}" ]; then
        HOTEL_THEME=$(theme_name "$PLUSEMU_THEME")
        [ -n "$HOTEL_THEME" ] || die "Unknown theme: $PLUSEMU_THEME. Choose 1 (atom), 2 (dusk) or 3 (official)."
        return
    fi
    local choice later=' You can switch later in Housekeeping.'
    if rust_on; then later=' You can switch later with: sudo plusemu-update --website-theme <theme>'; fi
    say "  Website themes: 1) Atom  2) Dusk  3) Official (looks like Habbo).$later"
    while true; do
        ask choice "Website theme (1, 2 or 3)" "2"
        HOTEL_THEME=$(theme_name "$choice")
        if [ -n "$HOTEL_THEME" ]; then return; fi
        say "  ${yellow}Type 1, 2 or 3.${reset}"
    done
}

# A saved hotel keeps its website. A PHP hotel switches with plusemu-update --rust, and a Rust hotel never goes back.
select_backend() { # select_backend [saved choice]: sets BACKEND to php or rust from --rust, PLUSEMU_BACKEND, the saved choice or the answer
    local saved=${1:-} choice
    BACKEND=${BACKEND_OPTION:-${PLUSEMU_BACKEND:-$saved}}
    if [ -z "$BACKEND" ] && [ "${ARCH:-x64}" = x64 ]; then
        say "  Website: 1) PHP (Atom CMS)  2) Rust (Atom Nuxt and atom-rust, with their source code to change)."
        while [ -z "$BACKEND" ]; do
            if [ "${PLUSEMU_YES:-0}" = 1 ]; then choice=2; else ask choice "Website (1 or 2)" "2"; fi
            case $choice in
                1 | php) BACKEND=php ;;
                2 | rust) BACKEND=rust ;;
                *) say "  ${yellow}Type 1 or 2.${reset}" ;;
            esac
        done
    fi
    BACKEND=${BACKEND:-php}
    case $BACKEND in
        php | rust) ;;
        *) die "PLUSEMU_BACKEND must be php (the Atom CMS website) or rust (the Atom Nuxt and atom-rust website)." ;;
    esac
    if [ -n "$saved" ] && [ "$BACKEND" != "$saved" ]; then
        if [ "$saved" = rust ]; then die "This hotel has the Rust website, and the installer cannot switch it back to PHP. Nothing was changed."; fi
        die "This hotel has the PHP website. Switch it to the Rust website with: sudo plusemu-update --rust. Nothing was changed."
    fi
    if [ "$BACKEND" = rust ] && [ "${ARCH:-x64}" != x64 ]; then die "The Rust website needs an x86_64 server. Nothing was changed."; fi
}

rust_on() { [ "${BACKEND:-php}" = rust ]; }

select_language() { # select_language [saved choice]: sets HOTEL_LANGUAGE from --language, PLUSEMU_LANGUAGE or the saved choice, and en otherwise
    HOTEL_LANGUAGE=${LANGUAGE_OPTION:-${PLUSEMU_LANGUAGE:-${1:-en}}}
    case " $LANGUAGES " in
        *" $HOTEL_LANGUAGE "*) ;;
        *) die "Unknown language: $HOTEL_LANGUAGE. Choose one of: $LANGUAGES." ;;
    esac
}

# ---------------------------------------------------------------- client themes
# A Volt release ships theme folders. The installed release keeps them in $HOTEL_ROOT/client-themes, outside the web root,
# and the owner picks which of them go into client/themes. The looks players may pick are the standard look of Volt
# (id "standard", built in, so it has no folder) and the picked themes; at least one stays on.
# The state file keeps the looks turned off, so new themes arrive on.

client_theme_ids() { # client_theme_ids <dir>: the theme folders in <dir> with an id that Volt accepts, one per line, sorted
    local folder id
    for folder in "$1"/*/; do
        id=${folder%/}
        id=${id##*/}
        if [[ $id =~ ^[a-z][a-z0-9]*(-[a-z0-9]+)*$ ]] && ((${#id} >= 3 && ${#id} <= 24)) && [ "$id" != standard ] && [ -f "$folder/theme.json" ]; then
            printf '%s\n' "$id"
        fi
    done | LC_ALL=C sort
}

client_theme_name() { # client_theme_name <theme folder>: the name in its theme.json, or its id; "Standard" for the standard look, as players see it
    local name
    if [ "${1##*/}" = standard ]; then printf Standard && return; fi
    name=$(jq -r 'if (.name | type) == "string" then .name else empty end' "$1/theme.json" 2> /dev/null | tr -d '[:cntrl:]') || name=''
    printf '%s' "${name:-${1##*/}}"
}

client_theme_on() { [[ ,${CLIENT_THEMES_OFF:-}, != *",$1,"* ]]; }

client_themes_answer() { # client_themes_answer <answer> <id>...: sets PICKED to the looks that all, or numbers and ids name; status 2 when no look is on, 1 on anything else
    local answer=${1,,} word id
    shift
    local -A named=()
    PICKED=()
    case ${answer//[[:space:]]/} in
        all) PICKED=("$@") && return ;;
        none) return 2 ;;
        '' | *[!a-z0-9,-]*) return 1 ;;
    esac
    for word in ${answer//,/ }; do
        if [[ $word =~ ^[0-9]+$ ]]; then
            word=$((10#$word))
            ((word >= 1 && word <= $#)) || return 1
            word=${!word}
        fi
        printf '%s\n' "$@" | grep -qxF -- "$word" || return 1
        named[$word]=1
    done
    for id in "$@"; do
        if [ -n "${named[$id]:-}" ]; then PICKED+=("$id"); fi
    done
    ((${#PICKED[@]})) || return 2
}

client_themes_off() { # client_themes_off <id>...: sets CLIENT_THEMES_OFF to the release's themes that PICKED leaves out, and keeps the saved ones the release lacks
    local id off=()
    for id in ${CLIENT_THEMES_OFF:+${CLIENT_THEMES_OFF//,/ }}; do
        if ! printf '%s\n' "$@" | grep -qxF -- "$id"; then off+=("$id"); fi
    done
    for id in "$@"; do
        if ! printf '%s\n' "${PICKED[@]}" | grep -qxF -- "$id"; then off+=("$id"); fi
    done
    CLIENT_THEMES_OFF=$(printf '%s\n' "${off[@]}" | sed '/^$/d' | LC_ALL=C sort -u | paste -sd, -)
}

client_themes_intro() {
    say ""
    say "  ${bold}Client themes${reset} change how the game windows look. Players pick one in the client settings."
    say "  Standard is the built-in look. At least one look must stay on."
    say "  Every update replaces the folders of these themes. To change a theme, copy its folder to a new name."
}

client_themes_checklist() { # client_themes_checklist <dir> <id>...: arrow keys move, Space turns a look on or off, Enter continues; sets PICKED
    local dir=$1 key rest at=0 i in note=''
    shift
    local -a ids=("$@") names=() marks=()
    for i in "${!ids[@]}"; do
        names[i]=$(client_theme_name "$dir/${ids[i]}")
        marks[i]=' '
        if client_theme_on "${ids[i]}"; then marks[i]=x; fi
    done
    exec {in}< "$TTY"
    printf '\n' >&3
    while true; do
        for i in "${!ids[@]}"; do
            if ((i == at)); then
                printf '\r\e[K  %s> [%s] %s%s\n' "$bold$cyan" "${marks[i]}" "${names[i]}" "$reset" >&3
            else
                printf '\r\e[K    [%s] %s\n' "${marks[i]}" "${names[i]}" >&3
            fi
        done
        printf '\r\e[K  %s' "${note:-Up and Down: move    Space: turn on or off    Enter: continue}" >&3
        note=''
        IFS= read -rsn1 -u "$in" key || break
        case $key in
            '') break ;;
            ' ')
                if [ "${marks[at]}" != x ]; then
                    marks[at]=x
                elif [[ ${marks[*]} == *x*x* ]]; then
                    marks[at]=' '
                else
                    note="${yellow}At least one look must stay on.${reset}"
                fi
                ;;
            k) key=up ;;
            j) key=down ;;
            $'\e')
                IFS= read -rsn2 -t 1 -u "$in" rest || rest=''
                case $rest in
                    '[A' | OA) key=up ;;
                    '[B' | OB) key=down ;;
                esac
                ;;
        esac
        if [ "$key" = up ] && ((at > 0)); then at=$((at - 1)); fi
        if [ "$key" = down ] && ((at < ${#ids[@]} - 1)); then at=$((at + 1)); fi
        printf '\e[%dA' "${#ids[@]}" >&3
    done
    printf '\n' >&3
    exec {in}<&-
    PICKED=()
    for i in "${!ids[@]}"; do
        if [ "${marks[i]}" = x ]; then PICKED+=("${ids[i]}"); fi
    done
}

client_themes_question() { # client_themes_question <dir> <id>...: the numbered question, for a terminal without the checklist; sets PICKED
    local dir=$1 i id mark looks status numbers=()
    shift
    for ((i = 1; i <= $#; i++)); do
        id=${!i} mark=' '
        if client_theme_on "$id"; then mark=x numbers+=("$i"); fi
        say "    $i) [$mark] $(client_theme_name "$dir/$id")"
    done
    while true; do
        ask looks "Looks to offer: their numbers, or all" "${numbers[*]}"
        status=0
        client_themes_answer "$looks" "$@" || status=$?
        case $status in
            0) return ;;
            2) say "  ${yellow}At least one look must stay on.${reset}" ;;
            *) say "  ${yellow}Type the numbers of the looks you want, for example 1 2. Or type all.${reset}" ;;
        esac
    done
}

select_client_themes() { # select_client_themes <dir>: sets CLIENT_THEMES_OFF from PLUSEMU_CLIENT_THEMES, the terminal or the saved choice
    local dir=$1 id status names=()
    local -a ids
    mapfile -t ids < <(client_theme_ids "$dir")
    [ "${#ids[@]}" -gt 0 ] || return 0
    ids=(standard "${ids[@]}")
    PICKED=()
    for id in "${ids[@]}"; do
        if client_theme_on "$id"; then PICKED+=("$id"); fi
    done
    # A saved choice can leave no look of this client on, for example when a release stops shipping a theme.
    if [ "${#PICKED[@]}" = 0 ]; then
        PICKED=(standard)
        client_themes_off "${ids[@]}"
        say "      ${yellow}No look of this client was on, so the standard look is on again.${reset}"
    fi
    if [ -n "${PLUSEMU_CLIENT_THEMES:-}" ]; then
        status=0
        client_themes_answer "$PLUSEMU_CLIENT_THEMES" "${ids[@]}" || status=$?
        if [ "$status" = 2 ]; then
            die "PLUSEMU_CLIENT_THEMES=$PLUSEMU_CLIENT_THEMES turns every look off. At least one look must stay on. Nothing was changed."
        elif [ "$status" != 0 ]; then
            die "PLUSEMU_CLIENT_THEMES=$PLUSEMU_CLIENT_THEMES names a look this client does not have. Use all, or ids separated by commas from: $(paste -sd, - < <(printf '%s\n' "${ids[@]}")). Nothing was changed."
        fi
    elif [ "${PLUSEMU_YES:-0}" != 1 ]; then
        client_themes_intro
        # The checklist needs a terminal that understands cursor keys; the numbered question also works without one.
        if [[ ${TERM:-dumb} != dumb ]] && { [ -t 0 ]; } 2> /dev/null < "$TTY"; then
            activity_pause
            client_themes_checklist "$dir" "${ids[@]}"
            activity_resume
        else
            client_themes_question "$dir" "${ids[@]}"
        fi
    fi
    client_themes_off "${ids[@]}"
    THEMES_SELECTED=1
    for id in "${PICKED[@]}"; do names+=("$(client_theme_name "$dir/$id")"); done
    ok "Client looks: $(printf '%s\n' "${names[@]}" | paste -sd, - | sed 's/,/, /g')"
}

remember_client_themes() { # keeps CLIENT_THEMES_OFF in the state file, so updates keep the choice
    local line="CLIENT_THEMES_OFF='${CLIENT_THEMES_OFF:-}'"
    if grep -q '^CLIENT_THEMES_OFF=' "$STATE_FILE"; then
        sed -i "s/^CLIENT_THEMES_OFF=.*/$line/" "$STATE_FILE"
    else
        sed -i "\$a $line" "$STATE_FILE"
    fi
}

apply_client_themes() { # apply_client_themes <dir> <client dir> [previous dir]: the picked themes of <dir> into client/themes, and the theme settings
    local dir=$1 client=$2 previous=${3:-} id config=$2/configuration/ui-config.json picked managed new active first standard=false
    local -a ids known
    mapfile -t ids < <(client_theme_ids "$dir")
    [ "${#ids[@]}" -gt 0 ] || return 0
    # Theme folders that the previous release shipped are the installer's too, so a theme that a release drops goes away.
    mapfile -t known < <({ printf '%s\n' "${ids[@]}"; if [ -n "$previous" ]; then client_theme_ids "$previous"; fi; } | LC_ALL=C sort -u)
    mkdir -p "$client/themes"
    for id in "${known[@]}"; do
        rm -rf "${client:?}/themes/$id"
        if [ -d "$dir/$id" ] && client_theme_on "$id"; then cp -a "$dir/$id" "$client/themes/$id"; fi
    done
    [ -f "$config" ] || return 0
    picked=$(for id in "${ids[@]}"; do if client_theme_on "$id"; then printf '%s\n' "$id"; fi; done | jq -Rsc 'split("\n") | map(select(. != ""))')
    managed=$(printf '%s\n' "${known[@]}" | jq -Rsc 'split("\n") | map(select(. != ""))')
    if client_theme_on standard; then standard=true; fi
    # theme.choices: the picked themes, then the owner's own themes that it already lists.
    if ! new=$(jq --indent 4 --argjson picked "$picked" --argjson managed "$managed" --argjson standard "$standard" \
        '."theme.standard" = $standard | ."theme.choices" = ($picked + [(."theme.choices" // []) | if type == "array" then .[] else empty end | select(IN($managed[]) | not)])' "$config" 2> /dev/null); then
        say "      ${yellow}Kept configuration/ui-config.json as it is: it is not plain JSON, so the list of client themes was not changed.${reset}"
        return 0
    fi
    active=$(jq -r '."theme.active" | if type == "string" then . else "" end' <<< "$new")
    # Without the standard look, a player who did not pick gets theme.active, so it must name an installed theme.
    if [ "$standard" = false ] && { [ -z "$active" ] || [ ! -d "$client/themes/$active" ]; }; then
        first=$(jq -r '.[0]' <<< "$picked")
        new=$(jq --indent 4 --arg first "$first" '."theme.active" = $first' <<< "$new")
        say "      ${yellow}Players who did not pick a look now see $(client_theme_name "$dir/$first"), because the standard look is off.${reset}"
    elif [ -n "$active" ] && printf '%s\n' "${known[@]}" | grep -qxF -- "$active" && [ ! -d "$client/themes/$active" ]; then
        new=$(jq --indent 4 'del(."theme.active")' <<< "$new")
        say "      ${yellow}The default client theme of the hotel was $active. It is not installed now, so players who did not pick a theme see the standard look.${reset}"
    fi
    if [ "$(jq -c . <<< "$new")" != "$(jq -c . "$config")" ]; then
        printf '%s\n' "$new" > "$config.new"
        cat "$config.new" > "$config"
        rm -f "$config.new"
    fi
}

client_themes_main() { # --themes on an installed hotel: choose its client themes again, from the theme folders of the installed release
    MODE=update
    trap 'on_error $LINENO' ERR
    preflight 1
    if [ ! -f "$STATE_FILE" ] || [ ! -f "$HOTEL_ROOT/client/index.html" ]; then
        die "No hotel from the PlusEMU installer was found on this server. Install one first."
    fi
    exec 9> "$LOCK_FILE"
    flock -n 9 || die "An update or a backup is running. Try again in a few minutes."
    require_finished_update
    exec >> "$LOG" 2>&1
    local trace=${-//[^x]/} shipped=$HOTEL_ROOT/client-themes
    { set +x; } 2> /dev/null
    CLIENT_THEMES_OFF=''
    # shellcheck disable=SC1090
    . "$STATE_FILE"
    if [ -n "$trace" ]; then set -x; fi
    if [ -z "$(client_theme_ids "$shipped")" ]; then
        say ""
        say "  Your Volt client has no themes to choose from yet. Get the newest client first: sudo plusemu-update"
        return
    fi
    TOTAL_STEPS=1
    step "Setting up Volt themes"
    PLUSEMU_YES=0 select_client_themes "$shipped"
    apply_client_themes "$shipped" "$HOTEL_ROOT/client"
    remember_client_themes
    say ""
    say "${green}${bold}✓ The client themes are saved.${reset} Players see the change when they reload the hotel page."
    say "  Change them again at any time with: sudo plusemu-update --themes"
}

remote_database_list() { # remote_database_list <addresses>: each IPv4 address or network on a line, as ufw shows it; fails on anything else
    local entry ip bits part value=0 mask
    for entry in ${1//,/ }; do
        ip=${entry%/*} bits=32
        if [[ $entry == */* ]]; then bits=${entry#*/}; fi
        [[ $ip =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ && $bits =~ ^[0-9]{1,2}$ ]] || return 1
        bits=$((10#$bits))
        # Wider networks than a /8 would open the database to a large part of the internet.
        ((bits >= 8 && bits <= 32)) || return 1
        value=0
        for part in ${ip//./ }; do
            part=$((10#$part))
            ((part <= 255)) || return 1
            value=$((value * 256 + part))
        done
        mask=$(((0xFFFFFFFF << (32 - bits)) & 0xFFFFFFFF))
        value=$((value & mask))
        ip=$((value >> 24)).$((value >> 16 & 255)).$((value >> 8 & 255)).$((value & 255))
        if ((bits == 32)); then echo "$ip"; else echo "$ip/$bits"; fi
    done
}

mariadb_host() { # mariadb_host <address or network>: the host part of its MariaDB account
    local bits mask
    if [[ $1 != */* ]]; then printf '%s' "$1"; return; fi
    bits=${1#*/}
    mask=$(((0xFFFFFFFF << (32 - bits)) & 0xFFFFFFFF))
    printf '%s/%s' "${1%/*}" "$((mask >> 24)).$((mask >> 16 & 255)).$((mask >> 8 & 255)).$((mask & 255))"
}

select_remote_database() { # select_remote_database [saved addresses]: sets REMOTE_DATABASE; a rerun keeps the saved ones
    local requested=${REMOTE_DATABASE_OPTION:-${PLUSEMU_REMOTE_DATABASE:-}} list
    REMOTE_DATABASE=${1:-}
    if [ -z "$requested" ]; then return; fi
    REMOTE_DATABASE=
    if [ "$requested" = off ]; then return; fi
    if is_local; then
        die "A local hotel has its database on this PC already: connect HeidiSQL to 127.0.0.1, port 3306. Nothing was changed."
    fi
    list=$(remote_database_list "$requested") || list=
    if [ -z "$list" ]; then
        die "--remote-database needs the IPv4 addresses of your PC, separated by commas, for example 203.0.113.7 or 203.0.113.0/24. Nothing was changed."
    fi
    REMOTE_DATABASE=$(paste -sd, <<< "$list")
}

valid_webhook() { [[ $1 =~ ^https://(discord|discordapp)\.com/api/webhooks/[A-Za-z0-9._~/?=\&-]+$ ]]; }

choose_discord_webhook() { # sets DISCORD_WEBHOOK; reruns keep the saved one unless PLUSEMU_DISCORD_WEBHOOK changes it
    local url=${PLUSEMU_DISCORD_WEBHOOK:-} question="Discord webhook URL for alerts when something is wrong with your hotel (optional, press Enter to skip)"
    if [ "$url" = off ]; then
        DISCORD_WEBHOOK=
        return
    fi
    if [ -z "$url" ] && [ -n "${DISCORD_WEBHOOK+saved}" ]; then return; fi
    DISCORD_WEBHOOK=
    while true; do
        if [ -z "$url" ] && [ "${PLUSEMU_YES:-0}" != 1 ]; then
            activity_pause
            printf '  %s: ' "$question" >&3
            IFS= read -r url < "$TTY" 2> /dev/null || url=
            activity_resume
            url=${url//[[:space:]]/}
        fi
        if [ -z "$url" ] || valid_webhook "$url"; then break; fi
        say "  ${yellow}That is not a Discord webhook URL. It starts with https://discord.com/api/webhooks/${reset}"
        [ "${PLUSEMU_YES:-0}" != 1 ] || die "PLUSEMU_DISCORD_WEBHOOK is not a Discord webhook URL. Copy it again in Discord, or set it to off."
        url=
    done
    DISCORD_WEBHOOK=$url
}

choose_crowdsec() { # sets CROWDSEC to yes or no; only the advanced guide offers it
    local choice
    if [ "$GUIDE_MODE" != advanced ]; then
        if [ "${PLUSEMU_CROWDSEC:-}" = 1 ]; then say "  ${yellow}CrowdSec is offered with the advanced guide only (--guide-mode advanced).${reset}"; fi
        return
    fi
    case ${PLUSEMU_CROWDSEC:-} in
        1) CROWDSEC=yes ;;
        0) CROWDSEC=no ;;
        *)
            if [ -z "${CROWDSEC:-}" ] && [ "${PLUSEMU_YES:-0}" = 1 ]; then
                CROWDSEC=no
            elif [ -z "${CROWDSEC:-}" ]; then
                ask choice "Install CrowdSec to detect and block attackers (shared blocklist)? (y/n)" "n"
                if [[ $choice =~ ^[Yy] ]]; then CROWDSEC=yes; else CROWDSEC=no; fi
            fi
            ;;
    esac
}

# A trace (bash -x) would print the webhook, so the code that reads it runs without one.
# Traced code reads HEALTH_ALERTS (on or off) instead.
choose_options() { # the optional answers; DISCORD_WEBHOOK_NEW=1 when a webhook was added or changed
    local trace=${-//[^x]/} previous
    { set +x; } 2> /dev/null
    previous=${DISCORD_WEBHOOK:-}
    choose_discord_webhook
    DISCORD_WEBHOOK_NEW=0 HEALTH_ALERTS=off
    if [ -n "$DISCORD_WEBHOOK" ]; then HEALTH_ALERTS=on; fi
    if [ -n "$DISCORD_WEBHOOK" ] && [ "$DISCORD_WEBHOOK" != "$previous" ]; then DISCORD_WEBHOOK_NEW=1; fi
    if [ -n "$trace" ]; then set -x; fi
    choose_crowdsec
}

choose_ssh_key() { # with --setup-ssh, the key is asked first, while the owner is at the terminal
    select_setup_ssh
    if [ "$SETUP_SSH" = yes ]; then ask_ssh_key; fi
}

ask_questions() {
    select_guide_mode
    unset DISCORD_WEBHOOK CROWDSEC
    AIR='' AIR_GAME_HOST='' REMOTE_DATABASE='' HOTEL_LANGUAGE='' HOTEL_THEME='' FURNI_LANGUAGE=en CLIENT_THEMES_OFF='' BACKEND=''
    say ""
    say "${bold}Welcome to the PlusEMU hotel installer!${reset}"
    say "This sets up your emulator, client and website on this server in about 10 minutes."
    say ""

    if [ -f "$STATE_FILE" ]; then
        GUIDE_MODE=simple LOCAL=no AIR='' AIR_GAME_HOST='' REMOTE_DATABASE='' HOTEL_LANGUAGE='' HOTEL_THEME='' FURNI_LANGUAGE=en BACKEND=php
        # An older state file has no answer for these, so the questions are asked once.
        local trace=${-//[^x]/}
        { set +x; } 2> /dev/null
        # shellcheck disable=SC1090
        . "$STATE_FILE"
        if [ -n "$trace" ]; then set -x; fi
        select_local "$LOCAL"
        select_remote_database "$REMOTE_DATABASE"
        select_air "$AIR"
        select_language "$HOTEL_LANGUAGE"
        select_backend "$BACKEND"
        if [ -n "${PLUSEMU_MANAGER:-}" ]; then select_manager; fi
        choose_ssh_key
        select_guide_mode "$GUIDE_MODE"
        if [ -z "${GUIDE_TOKEN:-}" ]; then GUIDE_TOKEN=$(random_secret 12); fi
        if is_local; then
            say "Found the settings of an earlier run on this PC (http://localhost); continuing that installation."
            save_state
            return
        fi
        say "Found the settings of an earlier run for ${bold}$DOMAIN${reset}; continuing that installation."
        say "  Setup guide: $GUIDE_MODE. Selecting this guide does not change SSH, RDP, firewall, updates or backups."
        choose_options
        save_state
        if [ "$HEALTH_ALERTS" = on ]; then
            say "  Health alerts are on: they go to your Discord webhook. To change it, run the installer again with PLUSEMU_DISCORD_WEBHOOK=<new URL>, or with PLUSEMU_DISCORD_WEBHOOK=off to turn alerts off."
        fi
        return
    fi

    select_local
    select_remote_database
    select_air
    select_language
    select_backend
    select_theme
    select_manager
    choose_ssh_key
    if is_local; then
        # The game connects through the same nginx as the website, so the browser sees one origin.
        DOMAIN=localhost WS_URL=ws://localhost/ws
    else
        ask_server_addresses
    fi

    local suggested=${DOMAIN%%.*} mail_domain=$DOMAIN
    if is_local; then suggested=PlusEMU mail_domain=localhost.test; fi
    HOTEL_NAME=${PLUSEMU_HOTEL_NAME:-}
    [ -n "$HOTEL_NAME" ] || ask HOTEL_NAME "Hotel name" "${suggested^}"
    HOTEL_NAME=$(printf '%s' "$HOTEL_NAME" | tr -d '<>"`$\\'"'")
    ADMIN_USER=${PLUSEMU_ADMIN_USER:-}
    while true; do
        [ -n "$ADMIN_USER" ] || ask ADMIN_USER "Username for your admin account" "admin"
        if [[ $ADMIN_USER =~ ^[A-Za-z0-9._-]{3,25}$ ]]; then break; fi
        say "  ${yellow}Use 3-25 letters, numbers, dots, dashes or underscores.${reset}"
        ADMIN_USER=
    done
    ADMIN_EMAIL=${PLUSEMU_ADMIN_EMAIL:-}
    while true; do
        [ -n "$ADMIN_EMAIL" ] || ask ADMIN_EMAIL "Email for your admin account" "admin@$mail_domain"
        if [[ $ADMIN_EMAIL =~ ^[^@[:space:]\']+@[^@[:space:]\']+\.[^@[:space:]\']+$ ]]; then break; fi
        say "  ${yellow}That doesn't look like an email address.${reset}"
        ADMIN_EMAIL=
    done
    if ! is_local; then choose_options; fi
    ADMIN_PASSWORD=$(admin_password)
    DB_PASSWORD=$(random_secret 32)
    GUIDE_TOKEN=$(random_secret 12)

    say ""
    say "  Website:    ${bold}$(site_url)${reset}"
    say "  WebSocket:  ${bold}$WS_URL${reset}"
    say "  Hotel name: ${bold}$HOTEL_NAME${reset}"
    say "  Admin:      ${bold}$ADMIN_USER${reset} ($ADMIN_EMAIL)"
    say "  Theme:      ${bold}$HOTEL_THEME${reset}"
    if rust_on; then say "  Backend:    Rust: Atom Nuxt and atom-rust (Atom CMS stays for housekeeping)"; fi
    if air_on; then say "  AIR client: on (players can also use HabboCustomLauncher)"; fi
    if is_local; then
        say "  Local install: only this PC can open the hotel. There is no HTTPS and no Cloudflare."
        say "  The firewall, SSH, system updates and network settings of this PC stay as they are."
    else
        say "  Setup guide: $GUIDE_MODE. Selecting this guide does not change SSH, RDP, firewall, updates or backups."
        if [ "$HEALTH_ALERTS" = on ]; then say "  Health alerts: Discord"; else say "  Health alerts: log only (no Discord webhook)"; fi
        if [ "$GUIDE_MODE" = advanced ]; then say "  CrowdSec:    $CROWDSEC"; fi
        if [ -n "$REMOTE_DATABASE" ]; then say "  Database:   open to ${REMOTE_DATABASE//,/, } (port 3306)"; fi
    fi
    if [ "${PLUSEMU_YES:-0}" != 1 ]; then
        local go
        ask go "Start the installation? (y/n)" "y"
        [[ $go =~ ^[Yy] ]] || die "Installation cancelled. Nothing was changed."
    fi
    save_state
}

ask_server_addresses() { # sets DOMAIN and WS_URL
    DOMAIN=${PLUSEMU_DOMAIN:-}
    while true; do
        [ -n "$DOMAIN" ] || ask DOMAIN "Your hotel's domain name (for example myhotel.com)"
        DOMAIN=$(printf '%s' "$DOMAIN" | tr 'A-Z' 'a-z' | sed -E 's#^[a-z]+://##; s#/.*$##; s#^www\.##')
        if [[ $DOMAIN =~ ^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}$ ]]; then break; fi
        say "  ${yellow}That doesn't look like a domain name. Type it like: myhotel.com${reset}"
        DOMAIN=
    done

    say ""
    say "  The game connects through a WebSocket. Press Enter to use the recommended"
    say "  address on your own domain (no extra Cloudflare setup), or type your own,"
    say "  for example ws.$DOMAIN."
    WS_URL=${PLUSEMU_WS_URL:-}
    while true; do
        [ -n "$WS_URL" ] || ask WS_URL "WebSocket address" "wss://$DOMAIN/ws"
        WS_URL="wss://$(printf '%s' "$WS_URL" | sed -E 's#^[a-zA-Z]+://##')"
        if [[ $WS_URL =~ ^wss://[A-Za-z0-9.-]+\.[A-Za-z]{2,}(/[A-Za-z0-9._/-]*)?$ ]]; then break; fi
        say "  ${yellow}Type it like wss://$DOMAIN/ws or ws.$DOMAIN (no port).${reset}"
        WS_URL=
    done
}

# shellcheck disable=SC2034 # the {{KEY}} values are read by render() through ${!key}
derive_settings() {
    local rest=${WS_URL#*://}
    WS_HOST=${rest%%/*}
    WS_HOST=${WS_HOST,,}
    WS_PATH=/
    if [[ $rest == */* ]]; then WS_PATH=/${rest#*/}; fi
    SITE_URL=$(site_url)
    SOCKET_URL=$WS_URL
    if is_local; then
        SERVER_IP=127.0.0.1
        return
    fi
    SERVER_IP=$(curl -4 -fsS --max-time 5 https://api.ipify.org || curl -4 -fsS --max-time 5 https://ipv4.icanhazip.com || hostname -I | awk '{print $1}')
    SERVER_IP=$(printf '%s' "$SERVER_IP" | tr -d '[:space:]')
}

install_packages() {
    step "Installing system packages (nginx, MariaDB, PHP $PHP)"
    export DEBIAN_FRONTEND=noninteractive
    # These protect a server. On a PC they would start bans and restarts the owner did not ask for.
    local server_packages=(ufw fail2ban python3-systemd unattended-upgrades)
    if is_local; then server_packages=(); fi
    apt-get update
    apt-get install -y ca-certificates curl git unzip jq gnupg openssl cron nginx mariadb-server mariadb-client libicu-dev xz-utils \
        "${server_packages[@]}"
    if ! apt-cache show "php$PHP-fpm" > /dev/null 2>&1; then
        # PHP 8.5 isn't in these releases yet: use the well-known Sury/Ondřej packages.
        if [ "$OS_ID" = ubuntu ]; then
            apt-get install -y software-properties-common
            add-apt-repository -y ppa:ondrej/php
        else
            curl -fsSL https://packages.sury.org/php/apt.gpg -o /usr/share/keyrings/sury-php.gpg
            echo "deb [signed-by=/usr/share/keyrings/sury-php.gpg] https://packages.sury.org/php/ $OS_CODENAME main" > /etc/apt/sources.list.d/sury-php.list
        fi
        apt-get update
    fi
    apt-get install -y "php$PHP-fpm" "php$PHP-cli" "php$PHP-mysql" "php$PHP-mbstring" "php$PHP-xml" \
        "php$PHP-curl" "php$PHP-gd" "php$PHP-intl" "php$PHP-zip" "php$PHP-bcmath"
    ok "nginx, MariaDB $(mariadb --version | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1), PHP $(php -r 'echo PHP_VERSION;')"

    local mem_mb
    mem_mb=$(awk '/MemTotal/ {print int($2 / 1024)}' /proc/meminfo)
    if [ "$mem_mb" -lt 2500 ] && ! swapon --show | grep -q .; then
        # Building the website's theme needs more memory than small servers have.
        fallocate -l 4G /swapfile || dd if=/dev/zero of=/swapfile bs=1M count=4096
        chmod 600 /swapfile && mkswap /swapfile && swapon /swapfile
        grep -q '^/swapfile ' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
        ok "Added 4 GB of swap (this server has ${mem_mb} MB of memory)"
    fi
}

install_toolchains() {
    step "Installing Node.js $NODE_MAJOR and Composer (for the website)"
    local node_dir=/opt/node
    if is_local; then
        # The PC's own node and npm stay first for its owner: this one is only on the installer's PATH.
        node_dir=/opt/plusemu-node
        export PATH=$node_dir/bin:$PATH
    fi
    if ! node --version 2>/dev/null | grep -q "^v$NODE_MAJOR\."; then
        local base=https://nodejs.org/dist/latest-v$NODE_MAJOR.x file
        file=$(curl -fsSL "$base/SHASUMS256.txt" | awk "/node-v.*-linux-$ARCH.tar.xz\$/ {print \$2}")
        curl -fsSL "$base/$file" -o "/tmp/$file"
        curl -fsSL "$base/SHASUMS256.txt" | grep " $file\$" | (cd /tmp && sha256sum -c -)
        rm -rf "$node_dir" && mkdir -p "$node_dir"
        tar xJf "/tmp/$file" -C "$node_dir" --strip-components 1
        rm -f "/tmp/$file"
        if ! is_local; then ln -sf /opt/node/bin/node /opt/node/bin/npm /opt/node/bin/npx /opt/node/bin/corepack /usr/local/bin/; fi
    fi
    ok "Node.js $(node --version)"

    if ! command -v composer > /dev/null; then
        local expected
        expected=$(curl -fsSL https://composer.github.io/installer.sig)
        curl -fsSL https://getcomposer.org/installer -o /tmp/composer-setup.php
        [ "$(php -r "echo hash_file('sha384', '/tmp/composer-setup.php');")" = "$expected" ] || die "The Composer download failed its checksum. Run the installer again."
        php /tmp/composer-setup.php --quiet --install-dir=/usr/local/bin --filename=composer
        rm -f /tmp/composer-setup.php
    fi
    ok "Composer $(COMPOSER_ALLOW_SUPERUSER=1 composer --version 2>/dev/null | awk '{print $3}')"
}

download_releases() {
    step "Downloading PlusEMU, the Volt client and Atom CMS"
    # A re-run repairs and keeps the installed releases; `install.sh update` updates them.
    local out=$HOTEL_ROOT/emulator client=$HOTEL_ROOT/client folder
    read_versions "$VERSIONS_FILE"
    if [ -x "$out/Plus Emulator" ]; then
        ok "PlusEMU (already installed)"
    else
        EMULATOR_VERSION=$(release_version "$EMULATOR_REPO" "$EMULATOR_URL") || die "Could not find the latest PlusEMU release. Check the server's internet connection."
        rm -rf "$out"
        stage_emulator "$EMULATOR_VERSION" "$out"
        save_versions
        ok "PlusEMU $EMULATOR_VERSION"
    fi
    owner_folders "$out" plugins

    if [ -f "$client/index.html" ]; then
        ok "Volt client (already installed)"
    else
        CLIENT_VERSION=$(release_version "$CLIENT_REPO" "$CLIENT_URL") || die "Could not find the latest Volt release. Check the server's internet connection."
        rm -rf "$client.new" "$client.themes"
        stage_client "$CLIENT_VERSION" "$client.new" "$client.themes"
        # The owner picks before anything moves, so a cancelled choice leaves no client behind and a re-run asks again.
        select_client_themes "$client.themes"
        for folder in plugins themes; do
            if [ -d "$client/$folder" ]; then mv "$client/$folder" "$client.new/$folder"; fi
        done
        rm -rf "$client"
        mv "$client.new" "$client"
        if [ -d "$client.themes" ]; then
            rm -rf "$HOTEL_ROOT/client-themes"
            mv "$client.themes" "$HOTEL_ROOT/client-themes"
        fi
        save_versions
        ok "Volt client $CLIENT_VERSION"
        if [ "${THEMES_SELECTED:-0}" = 1 ]; then remember_client_themes; fi
    fi
    owner_folders "$client" plugins themes

    if keep_installed_cms; then
        save_versions
        ok "Atom CMS (already installed)"
        return
    fi
    ATOM_CMS=$(atom_cms_ref "$out") || die "Could not find the latest Atom CMS release. Check the server's internet connection."
    clone "$ATOM_REPO" "$ATOM_CMS" "$HOTEL_ROOT/cms"
    ATOM_CMS_COMMIT=$(cms_git rev-parse HEAD) || ATOM_CMS_COMMIT=''
    save_versions
    ok "Atom CMS ${ATOM_CMS:0:12}"
}

keep_installed_cms() { # succeeds when a rerun keeps the installed Atom CMS. Only another ATOM_REF moves it, and not over changes that it finds.
    local cms=$HOTEL_ROOT/cms commit changes
    if [ ! -d "$cms/.git" ]; then
        if [ ! -f "$cms/.env" ]; then return 1; fi
        [ "$ATOM_REF" = auto ] || die "ATOM_REF cannot change $cms, because it has no .git folder. Run the installer again without ATOM_REF."
        return 0
    fi
    # A download that did not finish has no commit yet.
    if ! cms_git rev-parse -q --verify 'HEAD^{commit}'; then return 1; fi
    if [ "$ATOM_REF" = auto ]; then return 0; fi
    commit=$(atom_ref_commit "$ATOM_REF") || die "Could not find $ATOM_REF in $ATOM_REPO. Check the name and the server's internet connection."
    if [ "$commit" = "$(cms_base_commit)" ]; then
        ATOM_CMS=$ATOM_REF
        return 0
    fi
    # Without the commit that was installed, the owner's own commits can look like downloaded ones.
    if ! cms_base_known; then
        say "      ${yellow}Atom CMS stays as it is, because its installed version is not known. Change it with a backup: sudo ATOM_REF=$ATOM_REF plusemu-update --update-cms${reset}"
        return 0
    fi
    changes=$(cms_changed_files && cms_own_commits) || die "Could not read the state of $cms. See $LOG"
    if [ -n "$changes" ]; then
        die "You changed files in $cms, and ATOM_REF=$ATOM_REF would replace them. Run the installer again without ATOM_REF. Then update with a backup: sudo ATOM_REF=$ATOM_REF plusemu-update --update-cms"
    fi
    return 1
}

cms_git() { git -c "safe.directory=$HOTEL_ROOT/cms" -C "$HOTEL_ROOT/cms" --no-optional-locks "$@"; }

cms_changed_files() { cms_git status --porcelain --untracked-files=no; }

cms_base_known() { cms_git cat-file -e "${ATOM_CMS_COMMIT:-unknown}^{commit}"; } # whether the commit that was installed is known

cms_own_commits() { # the commits of the installed Atom CMS that the owner made, newest first
    local -a installed=(--remotes --tags)
    # Without a saved commit, every commit on a remote branch or a tag counts as downloaded. Git lists the single commits that the installer downloads in .git/shallow.
    if cms_base_known; then installed=("$ATOM_CMS_COMMIT"); fi
    cms_git rev-list HEAD --not "${installed[@]}" | { grep -vxF -f <(cat "$HOTEL_ROOT/cms/.git/shallow" 2> /dev/null) || true; }
}

cms_base_commit() { # the Atom CMS commit that the installed website, with the owner's commits on top, comes from
    cms_git rev-list HEAD | { grep -vxF -f <(cms_own_commits) || true; } | sed -n 1p
}

atom_ref_commit() { # atom_ref_commit <branch, tag or full commit>: the commit it is at now
    local refs
    if [[ $1 =~ ^[0-9a-f]{40}$ ]]; then
        printf '%s' "$1"
        return
    fi
    refs=$(git ls-remote "$ATOM_REPO" "$1" "refs/tags/$1^{}") || return 1
    awk -v ref="$1" '{ commit[$2] = $1 }
        END {
            count = split("refs/tags/" ref "^{} refs/tags/" ref " refs/heads/" ref " " ref, names, " ")
            for (i = 1; i <= count; i++) if (names[i] in commit) { print commit[names[i]]; exit 0 }
            exit 1
        }' <<< "$refs"
}

has_user_currencies() { grep -qs 'CREATE TABLE `user_currencies`' "$1/Database/FreshInstall.sql"; } # has_user_currencies <emulator dir>

atom_cms_ref() { # atom_cms_ref [emulator dir]: ATOM_REF when set, ATOM_CMS_PIN for an emulator without user_currencies, otherwise the newest release
    if [ "$ATOM_REF" != auto ]; then
        printf '%s' "$ATOM_REF"
    # Newer Atom CMS reads user_currencies (PlusEMU migration 59); older emulator releases need the last commit before that.
    elif [ -n "${1:-}" ] && ! has_user_currencies "$1"; then
        printf '%s' "$ATOM_CMS_PIN"
    else
        release_version "$ATOM_CMS_REPO" ''
    fi
}

# shellcheck disable=SC2034 # the {{KEY}} values are read by render() through ${!key}
write_client_config() { # write_client_config [dir]
    # Newer emulators build FurnitureData.json from the furniture table; older ones need the static file.
    FURNIDATA_URL='${gamedata.url}/FurnitureData.json?t=%timestamp%'
    if curl -fsS -o /dev/null http://127.0.0.1:8080/api/gamedata/furnidata; then
        FURNIDATA_URL="$SITE_URL/api/gamedata/furnidata"
    fi
    local config=${1:-$HOTEL_ROOT/client/configuration} file kept example
    for file in renderer-config.json ui-config.json client-mode.json; do
        # The owner chooses the client plugins, the themes and the form of the client language, so a rerun keeps them.
        kept=''
        if [ -f "$config/$file" ]; then
            kept=$(jq -c 'with_entries(select(.key | IN("plugins.enabled", "theme.active", "theme.choices", "theme.standard", "base.locale")))' "$config/$file" 2> /dev/null) || kept=''
        fi
        render "$TEMPLATES/$file" "$config/$file"
        # The release ships the defaults of every setting it knows. The installer chooses the plugins and the themes itself.
        case $file in
            renderer-config.json) example=$config/renderer-config.json.example.json ;;
            ui-config.json) example=$config/ui-config.example ;;
            *) example='' ;;
        esac
        if [ -n "$example" ] && [ -f "$example" ] &&
            jq --indent 4 -s '(.[0] | del(."plugins.enabled", ."theme.active", ."theme.choices", ."theme.standard")) * .[1]' "$example" "$config/$file" > "$config/$file.new" 2> /dev/null; then
            cat "$config/$file.new" > "$config/$file"
        fi
        rm -f "$config/$file.new"
        if [ -n "$kept" ] && ! jq -e --argjson kept "$kept" '. + $kept == .' "$config/$file" > /dev/null; then
            jq --indent 4 --argjson kept "$kept" '. + $kept' "$config/$file" > "$config/$file.new"
            cat "$config/$file.new" > "$config/$file"
            rm -f "$config/$file.new"
        fi
    done
}

setup_database() {
    step "Creating the hotel database"
    systemctl enable --now mariadb
    sql <<EOF
CREATE DATABASE IF NOT EXISTS plus CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER IF NOT EXISTS 'hotel'@'localhost' IDENTIFIED BY '$DB_PASSWORD';
ALTER USER 'hotel'@'localhost' IDENTIFIED BY '$DB_PASSWORD';
GRANT ALL PRIVILEGES ON plus.* TO 'hotel'@'localhost';
FLUSH PRIVILEGES;
EOF
    # The import has no accounts and the website adds the first one, so a database with accounts is a hotel and is never replaced.
    local accounts=0
    if [ "$(sql -N -e "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = 'plus' AND table_name = 'users'")" = 1 ]; then
        accounts=$(sql -N plus -e 'SELECT COUNT(*) FROM users')
    fi
    if [ "$accounts" = 0 ]; then
        sql -e "DROP DATABASE plus; CREATE DATABASE plus CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;"
        sql plus < "$HOTEL_ROOT/emulator/Database/FreshInstall.sql"
        ok "Imported the PlusEMU database ($(sql -N plus -e 'SELECT COUNT(*) FROM furniture') furniture types)"
    else
        ok "The database already exists; kept it as it is"
    fi
}

download_hotel_files() {
    step "Downloading the hotel files (furniture, clothes, badges, texts; about 720 MB)"
    # A re-run installs the newest pack over the hotel files when it changed. Files the owner added stay.
    local files=$HOTEL_ROOT/hotel-files latest pack
    latest=$(pack_version) || latest=unknown
    if [ "$latest" != unknown ] && [ "$latest" = "$ASSETS_VERSION" ] && [ -d "$files" ]; then
        ok "Already downloaded (version $latest)"
        return
    fi
    mkdir -p "$files"
    pack=$(mktemp -p "$HOTEL_ROOT")
    fetch_checked "${ASSET_PACK_URL%/*}" "${ASSET_PACK_URL##*/}" "$pack" || die "Could not download the hotel files. Run the installer again."
    tar xzf "$pack" --no-same-owner -C "$files"
    rm -f "$pack" "$files/.complete"
    ASSETS_VERSION=$latest
    save_versions
    ok "Hotel files $latest ready ($(du -sh "$files" | cut -f1))"
}

write_emulator_config() { # write_emulator_config <config.json>: the emulator's connection settings
    local limits='.'
    # A local hotel has one visitor address, so the per-IP limits would block the owner's own test clients.
    if is_local; then limits='.Nitro.MaxConnectionsPerIp = 0 | .LoginThrottle.MaxFailuresPerIp = 0'; fi
    jq --arg pass "$DB_PASSWORD" "
        .Database.Hostname = \"127.0.0.1\" | .Database.Port = 3306 | .Database.Username = \"hotel\"
        | .Database.Password = \$pass | .Database.Name = \"plus\"
        | .Flash.Hostname = \"127.0.0.1\"
        | .Nitro.Hostname = \"127.0.0.1\" | .Nitro.Port = 2096 | .Nitro.Name = \"Volt\"
        | .Rcon.Hostname = \"127.0.0.1\" | .Rcon.Port = 30001 | .Rcon.AllowedAddresses = [\"127.0.0.1\", \"localhost\"]
        | $limits" "$1" > "$1.new"
    mv "$1.new" "$1"
    camera_settings "$1"
    if [ "${AIR_READY:-0}" = 1 ]; then air_settings "$1"; fi
}

camera_settings() { # camera_settings <config.json>: a private camera service password and a photo folder that nginx serves
    jq --arg bearer "$(random_secret 48)" --arg photos "$HOTEL_ROOT/camera" '
        .Camera.Bearer |= (if ((. // "") | length) < 32 then $bearer else . end)
        | .Camera.OutputDirectory |= (if (. // "camera") == "camera" then $photos else . end)' "$1" > "$1.new"
    # Writing over the file keeps its owner and permissions.
    cat "$1.new" > "$1"
    rm -f "$1.new"
}

start_emulator() {
    step "Starting the emulator"
    id plusemu > /dev/null 2>&1 || useradd --system --home-dir "$HOTEL_ROOT/emulator" --shell /usr/sbin/nologin plusemu
    local out=$HOTEL_ROOT/emulator config=$HOTEL_ROOT/emulator/Config/config.json
    sed -i '1s/^\xEF\xBB\xBF//' "$config"
    # Every packet is logged at Trace level by default, which floods the journal.
    sed -i 's/minlevel="Trace"/minlevel="Info"/' "$out/Config/nlog.config"
    write_emulator_config "$config"
    chmod 600 "$config"
    chown -R plusemu:plusemu "$out"
    # The emulator writes camera photos there and cannot create the folder itself.
    mkdir -p "$HOTEL_ROOT/camera" && chown plusemu:plusemu "$HOTEL_ROOT/camera"

    cat > /etc/systemd/system/plusemu.service <<EOF
[Unit]
Description=PlusEMU hotel emulator
After=network-online.target mariadb.service
Wants=network-online.target
Requires=mariadb.service

[Service]
User=plusemu
WorkingDirectory=$out
ExecStart="$out/Plus Emulator"
Restart=always
RestartSec=5
OOMPolicy=continue
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=full
ProtectHome=true

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
    systemctl enable plusemu
    systemctl restart plusemu
    wait_for_emulator || die "The emulator didn't start. See: journalctl -u plusemu -n 100"
    ok "The emulator is running (service: plusemu)"
}

allow_chromium_sandbox() { # Ubuntu 23.10 and newer give user namespaces, which Chromium's sandbox needs, only to programs with an AppArmor profile
    if [ "$(cat /proc/sys/kernel/apparmor_restrict_unprivileged_userns 2> /dev/null)" != 1 ] || ! command -v apparmor_parser > /dev/null; then return 0; fi
    cat > "$CAMERA_APPARMOR" <<EOF
abi <abi/4.0>,
include <tunables/global>

profile plusemu-camera $CAMERA_BROWSERS/chromium_headless_shell-*/chrome-*/chrome-headless-shell flags=(unconfined) {
  userns,
}
EOF
    apparmor_parser -r "$CAMERA_APPARMOR" || true
}

avatar_secret() { # the secret the website signs avatar addresses with; made once and kept
    if [ ! -s "$AVATAR_SECRET_FILE" ]; then
        install -d -m 700 "$(dirname "$AVATAR_SECRET_FILE")" || return 1
        (umask 077 && random_secret 48 > "$AVATAR_SECRET_FILE") || return 1
    fi
    cat "$AVATAR_SECRET_FILE"
}

draws_avatars() { [ -f "$HOTEL_ROOT/emulator/CameraRenderer/avatar.mjs" ]; } # this emulator release draws avatar images

website_imager() { sql -N plus -e "SELECT value FROM website_settings WHERE \`key\` = 'avatar_imager'"; }

set_website_imager() { # the website keeps its settings in a cache, so the old value is dropped from it
    sql plus -e "UPDATE website_settings SET value = '$1' WHERE \`key\` = 'avatar_imager'" || return 1
    (cd "$HOTEL_ROOT/cms" && php artisan cache:forget website_settings)
}

website_avatars() { # the website uses the hotel's own avatar images only while the camera service can draw them
    local cms=$HOTEL_ROOT/cms secret="" current imager official='https://www.habbo.com/habbo-imaging/avatarimage?figure=' route
    route="$(site_url)/api/avatar-image?figure="
    [ -f "$cms/.env" ] || return 0
    if [ "${CAMERA_READY:-yes}" = yes ] && draws_avatars && [ -f "$cms/app/Http/Controllers/Api/AvatarImageController.php" ]; then secret=$(avatar_secret) || return 1; fi
    if [ -n "$secret" ]; then
        printf '17 4 * * * plusemu find %s -type f -atime +60 -delete; find %s -mindepth 2 -type d -empty -delete\n' "$HOTEL_ROOT/avatars" "$HOTEL_ROOT/avatars" > "$AVATAR_CRON"
    else
        rm -f "$AVATAR_CRON"
    fi
    current=$(env_value "$cms/.env" AVATAR_IMAGER_SECRET)
    if [ "$current" != "$secret" ]; then
        website_setting AVATAR_IMAGER_SECRET "$secret"
        # The website reads its settings from a cache.
        if [ -f "$cms/bootstrap/cache/config.php" ]; then
            (cd "$cms" && php artisan config:cache && chown -R www-data:www-data bootstrap/cache) || return 1
        fi
    fi
    # An imager address the owner chose stays as it is.
    imager=$(website_imager) || return 1
    if [ -n "$secret" ] && [ "$imager" = "$official" ]; then
        set_website_imager "$route"
    elif [ -z "$secret" ] && [ "$imager" = "$route" ]; then
        set_website_imager "$official"
    fi
}

camera_service() { # camera_service [keep stopped: 0|1]: install and start the installed emulator's camera service; fails when it cannot
    local keep_stopped=${1:-0} app=$HOTEL_ROOT/emulator/CameraRenderer configuration=$HOTEL_ROOT/client/configuration node bearer sandbox=1 avatars=""
    node=$(command -v node) || return 1
    bearer=$(sed '1s/^\xEF\xBB\xBF//' "$HOTEL_ROOT/emulator/Config/config.json" | jq -r '.Camera.Bearer // ""') || return 1
    [ "${#bearer}" -ge 32 ] || return 1
    (cd "$app" && npm ci --omit=dev --no-audit --no-fund) || return 1
    (cd "$app" && PLAYWRIGHT_BROWSERS_PATH=$CAMERA_BROWSERS npx playwright install --with-deps --only-shell chromium < /dev/null) || return 1
    chown -R plusemu:plusemu "$app" || return 1
    allow_chromium_sandbox
    # Some servers (containers, older kernels) cannot run Chromium's sandbox. The service only opens its own page.
    if ! runuser -u plusemu -- env -C "$app" PLAYWRIGHT_BROWSERS_PATH="$CAMERA_BROWSERS" "$node" --input-type=module \
        -e "const { chromium } = await import('playwright'); await (await chromium.launch()).close();"; then
        sandbox=0
    fi
    if draws_avatars; then
        avatars=$(avatar_secret) || return 1
        avatars=$(printf 'AVATAR_IMAGER_SECRET=%s\nAVATAR_IMAGER_ROOT=%s' "$avatars" "$HOTEL_ROOT/avatars")
        mkdir -p "$HOTEL_ROOT/avatars" && chown plusemu:plusemu "$HOTEL_ROOT/avatars" || return 1
    fi
    install -d -m 700 "$(dirname "$CAMERA_ENV")" || return 1
    (umask 077 && cat > "$CAMERA_ENV" <<EOF
CAMERA_RENDERER_SECRET=$bearer
CAMERA_ASSET_LAYOUT=hotel-files
CAMERA_ASSET_ROOT=$HOTEL_ROOT/hotel-files
CAMERA_IMAGES_ROOT=$HOTEL_ROOT/hotel-files/c_images
CAMERA_MEDIA_ROOT=$HOTEL_ROOT/camera
CAMERA_PAGE_ROOT=$HOTEL_ROOT/client
CAMERA_RENDERER_CONFIG=$configuration/renderer-config.json
CAMERA_UI_CONFIG=$configuration/ui-config.json
CAMERA_FURNIDATA_URL=http://127.0.0.1:8080/api/gamedata/furnidata
CAMERA_CHROMIUM_SANDBOX=$sandbox
PLAYWRIGHT_BROWSERS_PATH=$CAMERA_BROWSERS
$avatars
EOF
    ) || return 1
    cat > "$UNIT_DIR/plusemu-camera.service" <<EOF || return 1
[Unit]
Description=PlusEMU camera (draws the photos)
After=network-online.target plusemu.service
Wants=network-online.target

[Service]
User=plusemu
WorkingDirectory=$app
EnvironmentFile=$CAMERA_ENV
ExecStart=$node server.mjs
Restart=always
RestartSec=2
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=full
ProtectHome=true

[Install]
WantedBy=multi-user.target
EOF
    if [ "$keep_stopped" = 1 ]; then systemctl daemon-reload; return; fi
    systemctl daemon-reload && systemctl enable plusemu-camera && systemctl restart plusemu-camera || return 1
    for _ in $(seq 1 30); do
        if port_answers 3921; then return 0; fi
        sleep 1
    done
    return 1
}

refresh_camera() { # after an update or a restore: the camera service of the emulator that is now installed
    local keep_stopped=0
    if [ ! -f "$HOTEL_ROOT/emulator/CameraRenderer/server.mjs" ]; then
        systemctl disable --now plusemu-camera 2> /dev/null || true
        return
    fi
    if [ -f "$UNIT_DIR/plusemu-camera.service" ] && [ "$(service_state plusemu-camera)" = inactive ]; then keep_stopped=1; fi
    if camera_service "$keep_stopped" && add_camera_route; then
        if [ "$keep_stopped" = 1 ]; then
            ok "The camera was stopped before, so it stays stopped. Start it with: sudo systemctl start plusemu-camera"
            return
        fi
        ok "The camera is running"
        if ! { add_avatar_route && website_avatars; }; then
            say "      ${yellow}Avatar images could not be set up, so the website keeps the avatar images it has now.${reset}"
        fi
    else
        say "      ${yellow}The camera could not be set up, so photos do not work. See: journalctl -u plusemu-camera -n 50${reset}"
    fi
}

select_manager() {
    local choice=${PLUSEMU_MANAGER:-}
    if [ -z "$choice" ] && [ "${PLUSEMU_YES:-0}" != 1 ]; then
        while true; do
            ask choice "Install Plus Manager too? Server installs publish its sign-in page through Cloudflare (y/n)" y
            case ${choice,,} in y | yes | n | no) break ;; esac
            say "  Type y or n."
        done
    fi
    case ${choice,,} in
        1 | yes | y) INSTALL_MANAGER=yes ;;
        0 | no | n | '') INSTALL_MANAGER=no ;;
        *) die "Set PLUSEMU_MANAGER to 1 or 0." ;;
    esac
}

manager_build_resources() {
    require_free_space 6 /opt
    if ! awk '/^(MemAvailable|SwapFree):/ {kb += $2} END {exit kb < 2097152}' /proc/meminfo; then
        die "Free at least 2 GB of memory including swap before building Plus Manager."
    fi
}

manager_requirements() {
    if port_answers 8000 || [ -n "$(port_listener 8000)" ]; then die "Port 8000 is in use. Free it before installing Plus Manager."; fi
    require_free_space 1 /opt
}

manager_latest() { # the tag of the newest Plus Manager release
    local tag
    tag=$(release_version "$MANAGER_REPO" '') || return 1
    [[ $tag =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 1
    printf '%s' "$tag"
}

manager_installed_version() { # the Plus Manager tag the installer put in $MANAGER_DIR; empty for installs from before versions were saved
    local version=''
    read -r version < "$MANAGER_DIR/.plusemu-installer" 2> /dev/null || true
    [[ $version =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || version=''
    printf '%s' "$version"
}

manager_fetch() { # manager_fetch <root-owned stage> <tag>: the ready-made Linux package of that release, or a build from source for releases without one
    local asset status base=https://github.com/$MANAGER_REPO/releases/download/$2
    asset=plus-manager-linux-$(uname -m).tar.gz
    status=$(curl -sSIL --retry 3 -o /dev/null -w '%{http_code}' "$base/$asset") || status=000
    case $status in
        200) ;;
        404)
            say "      Plus Manager $2 has no ready-made Linux package. It is built on this server instead."
            manager_build_resources
            chown plus-manager:plus-manager "$1" || die "Could not prepare the Plus Manager build folder."
            manager_build "$1" "$2"
            return
            ;;
        *) die "Could not reach the Plus Manager download (HTTP $status). Check the internet connection and try again. Nothing was changed." ;;
    esac
    say "      Downloading Plus Manager $2."
    fetch_checked "$base" "$asset" "$1/.package.tar.gz" required || die "Could not download Plus Manager $2. Nothing was changed. Try again later."
    tar -xzf "$1/.package.tar.gz" -C "$1" --no-same-owner || die "Could not unpack Plus Manager $2. Nothing was changed."
    rm -f "$1/.package.tar.gz"
    chown -R plus-manager:plus-manager "$1" || die "Could not prepare the Plus Manager files. Nothing was changed."
    if ! ldconfig -p | grep -q 'libsqlite3\.so\.0'; then
        DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l apt-get install -o DPkg::Lock::Timeout=300 -y --no-install-recommends libsqlite3-0 ||
            die "Could not install SQLite, which Plus Manager needs. Nothing was changed."
    fi
}

manager_build() { # manager_build <stage> <tag>: builds that release from source, as the Manager user
    say "      Building Plus Manager $2. This takes 5 to 15 minutes. Keep this window open."
    DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l apt-get update || die "Could not update the package lists. Try again later."
    DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l apt-get install -o DPkg::Lock::Timeout=300 -y --no-install-recommends \
        build-essential cmake pkg-config libsqlite3-dev ca-certificates curl xz-utils || die "Could not install the build tools for Plus Manager."

    runuser -u plus-manager -- env -i HOME="$1/.build" PATH=/opt/plusemu-node/bin:/usr/local/bin:/usr/bin:/bin \
        bash -euo pipefail -s -- "$1" "$2" "$ARCH" 3>&- 9>&- <<'BUILD' || die "Could not build Plus Manager $2. Nothing was changed. See $LOG."
stage=$1 tag=$2 arch=$3
echo 1000 > /proc/self/oom_score_adj
mkdir -m 700 "$HOME"
cd "$HOME"
get() { curl -fsSL --retry 3 "$1" -o "$2"; }

if ! command -v npm >/dev/null || ! node -e '
    const [major, minor] = process.versions.node.split(".").map(Number)
    process.exit((major === 22 && minor >= 18) || (major === 24 && minor >= 11) || major >= 26 ? 0 : 1)
'; then
    base=https://nodejs.org/dist/latest-v24.x
    get "$base/SHASUMS256.txt" SHASUMS256.txt
    file=$(awk -v arch="$arch" '$2 ~ ("^node-v24[.][0-9]+[.][0-9]+-linux-" arch "[.]tar[.]xz$") {print $2}' SHASUMS256.txt)
    get "$base/${file:?Missing Node.js archive}" "$file"
    sha256sum --check --ignore-missing SHASUMS256.txt
    mkdir node
    tar -xJf "$file" -C node --strip-components=1
    export PATH="$HOME/node/bin:$PATH"
fi

base="https://static.rust-lang.org/rustup/dist/$(uname -m)-unknown-linux-gnu/rustup-init"
get "$base" rustup-init
get "$base.sha256" rustup-init.sha256
sha256sum --check rustup-init.sha256
chmod +x rustup-init
./rustup-init -y --profile minimal --default-toolchain stable --no-modify-path < /dev/null
export PATH="$HOME/.cargo/bin:$PATH"

get "https://github.com/plus-emulator/plus-manager/archive/refs/tags/$tag.tar.gz" source.tar.gz
mkdir source
tar -xzf source.tar.gz -C source --strip-components=1
cd source
npm ci --include=dev --no-audit --no-fund < /dev/null
npm run build < /dev/null
cargo build --release --locked --jobs 2 < /dev/null
mv target/release/plus-manager .env.example database public resources storage "$stage/"
cd "$stage"
rm -rf .build
BUILD
}

manager_services() { # the services Plus Manager may control, as name=Label pairs separated by commas
    local services="plusemu=Emulator,nginx=Web server,mariadb=Database,php$PHP-fpm=PHP"
    if [ -e "$UNIT_DIR/plusemu-camera.service" ]; then services+=,plusemu-camera=Camera; fi
    if [ -e "$UNIT_DIR/atom-rust.service" ]; then services+=',atom-rust=Website API,atom-nuxt=Website'; fi
    if [ -e "$UNIT_DIR/atom-rust.service" ] && grep -qx 'SESSION_DRIVER="redis"' "$HOTEL_ROOT/atom-rust/.env" 2> /dev/null; then services+=',redis-server=Redis'; fi
    printf '%s' "$services"
}

manager_refresh_services() { # Plus Manager controls the services the hotel has now, such as the Rust website after a switch
    local changed=no
    if [ ! -f "$MANAGER_DIR/.plusemu-installer" ] || [ ! -f "$UNIT_DIR/plus-manager.service" ]; then return 0; fi
    if [ "$(env_value "$MANAGER_DIR/.env" SERVICES)" = "$(manager_services)" ]; then return 0; fi
    manager_access changed
    if [ "$changed" = yes ] && systemctl is-active --quiet plus-manager; then
        systemctl restart plus-manager
        manager_wait
    fi
}

manager_settings() { # the settings Manager reads; every Manager setup adds the ones .env lacks and keeps the present ones
    local ports
    cat <<EOF
HOTEL_FILES_PATH=$HOTEL_ROOT/hotel-files
FIGURE_XML_PATH=$HOTEL_ROOT/emulator/manager/figuredata.xml
CLIENT_PATH=$HOTEL_ROOT/client
CLIENT_UI_CONFIG=$HOTEL_ROOT/client/configuration/ui-config.json
EMULATOR_PLUGINS_PATH=$HOTEL_ROOT/emulator/plugins
ASSET_ROOTS="Catalogue images=$HOTEL_ROOT/hotel-files/c_images/catalogue,Furniture=$HOTEL_ROOT/hotel-files/c_images/hof_furni,Badges=$HOTEL_ROOT/hotel-files/c_images/album1584,Clothing=$HOTEL_ROOT/hotel-files/assets/figure,Furniture bundles=$HOTEL_ROOT/hotel-files/assets/furniture"
EMULATOR_SERVICE=plusemu
SERVICES="$(manager_services)"
SERVICES_KEEP_RUNNING=$MANAGER_KEEP_RUNNING
SERVICE_CONTROL_COMMAND="/usr/bin/sudo -n $MANAGER_SYSTEM_COMMAND service"
NGINX_CONFIG=$MANAGER_DIR/storage/app/nginx/sites.conf
NGINX_CONTROL_COMMAND="/usr/bin/sudo -n $MANAGER_SYSTEM_COMMAND nginx"
HAB_CONVERTER=$HAB_CONVERTER
EOF
    if ! is_local && [ -x "$UFW" ]; then
        ports=$({ echo 22; (sshd -T 2> /dev/null || true) | awk '/^port / {print $2}'; } | awk '!seen[$0]++' | paste -sd,)
        printf 'FIREWALL_COMMAND="/usr/bin/sudo -n %s firewall"\nFIREWALL_PROTECTED_PORTS=%s\n' "$MANAGER_SYSTEM_COMMAND" "$ports"
    fi
    if [ -e "$MANAGER_MAINTENANCE_COMMAND" ]; then echo MAINTENANCE_ENABLED=true; fi
}

manager_grants() { # manager_grants <database user>: the hotel tables Manager may use, the same as Get-ManagerGrants in install.ps1; granting again is safe
    cat <<EOF
GRANT SELECT, INSERT, UPDATE ON plus.furniture TO '$1'@'127.0.0.1';
GRANT SELECT, INSERT, UPDATE, DELETE ON plus.catalog_pages TO '$1'@'127.0.0.1';
GRANT SELECT, INSERT, UPDATE ON plus.catalog_offers TO '$1'@'127.0.0.1';
GRANT SELECT, INSERT, UPDATE (page_id, position), DELETE ON plus.catalog_page_offers TO '$1'@'127.0.0.1';
GRANT SELECT, INSERT ON plus.catalog_offer_products TO '$1'@'127.0.0.1';
GRANT SELECT, INSERT, UPDATE (image), DELETE ON plus.catalog_page_images TO '$1'@'127.0.0.1';
GRANT SELECT ON plus.catalog_page_texts TO '$1'@'127.0.0.1';
GRANT SELECT, INSERT, UPDATE (name, description, weight, security_level, badge_code, is_staff, is_hidden), DELETE ON plus.roles TO '$1'@'127.0.0.1';
GRANT SELECT, INSERT, DELETE ON plus.role_permissions TO '$1'@'127.0.0.1';
GRANT SELECT, INSERT, UPDATE (value), DELETE ON plus.role_limits TO '$1'@'127.0.0.1';
GRANT SELECT ON plus.acl_permissions TO '$1'@'127.0.0.1';
GRANT SELECT (role_id) ON plus.user_roles TO '$1'@'127.0.0.1';
GRANT SELECT (required_permission) ON plus.navigator_categories TO '$1'@'127.0.0.1';
GRANT SELECT (required_permission) ON plus.room_models TO '$1'@'127.0.0.1';
GRANT SELECT, INSERT, UPDATE ON plus.server_settings TO '$1'@'127.0.0.1';
EOF
}

manager_prepare() (
    set +x
    local stage credentials db_user password tag account_created=no
    sql <<'EOF' || die "Manager needs the PlusEMU furniture, catalogue and settings tables."
SELECT 1 FROM plus.furniture, plus.catalog_pages, plus.catalog_offers,
    plus.catalog_page_offers, plus.catalog_offer_products, plus.server_settings LIMIT 0;
EOF
    stage=$(mktemp -d "$MANAGER_DIR.XXXXXXXX")
    cleanup_manager() {
        rm -rf "$stage"
        rm -f "${credentials:-}"
        if [ "$account_created" = yes ] && [ ! -e "$MANAGER_DIR" ]; then
            rm -f "$MANAGER_CREDENTIALS"
            sql <<< "DROP USER IF EXISTS '$db_user'@'127.0.0.1';"
        fi
    }
    trap cleanup_manager EXIT
    tag=$(manager_latest) || die "Could not find the latest Plus Manager release. Check the internet connection and try again."
    manager_fetch "$stage" "$tag"

    db_user=manager_$(random_secret 12)
    password=$(random_secret 40)
    [ "${#password}" = 40 ] || die "Could not generate the Manager database password."
    local -a run=(runuser -u plus-manager -- env -i -C "$stage" HOME="$stage" PATH=/usr/bin:/bin)
    umask 077
    "${run[@]}" tee .env > /dev/null <<EOF
APP_NAME="Plus Manager"
APP_ENV=production
APP_KEY=
APP_DEBUG=false
APP_URL=http://127.0.0.1:8000
SESSION_ENCRYPT=true
SESSION_DRIVER=database
DB_CONNECTION=sqlite
DATABASE_URL=sqlite://storage/app/manager.sqlite?mode=rwc&journal_mode=wal
HOTEL_DATABASE_URL=mysql://$db_user:$password@127.0.0.1:3306/plus
$(manager_settings)
EOF
    "${run[@]}" chmod 600 .env
    printf '%s\n' "$tag" | "${run[@]}" tee .plusemu-installer > /dev/null
    "${run[@]}" ./plus-manager key:generate > /dev/null
    "${run[@]}" ./plus-manager migrate --force
    credentials=$(mktemp "$MANAGER_CREDENTIALS.XXXXXXXX")
    "${run[@]}" ./plus-manager manager:install > "$credentials"
    grep -q 'Password:' "$credentials" || die "Manager did not create an administrator."
    sql 2>/dev/null <<EOF || die "Could not create the Manager database account."
CREATE USER '$db_user'@'127.0.0.1' IDENTIFIED BY '$password';
EOF
    account_created=yes
    manager_grants "$db_user" | sql || die "Could not grant Manager access to the hotel tables."
    mv -T "$credentials" "$MANAGER_CREDENTIALS"
    mv -T "$stage" "$MANAGER_DIR"
)

manager_env_add() { # manager_env_add <line...>: adds settings to the end of the Manager's .env, as the Manager user
    local -a lines=("$@")
    if [ -n "$(tail -c 1 "$MANAGER_DIR/.env")" ]; then lines=('' "${lines[@]}"); fi
    printf '%s\n' "${lines[@]}" | runuser -u "$MANAGER_USER" -- env -i -C "$MANAGER_DIR" PATH=/usr/bin:/bin tee -a .env > /dev/null ||
        die "Could not update the Plus Manager settings."
}

manager_browser() ( # creates the separate database browser account and saves it in BROWSER_DATABASE_URL
    set +x
    local password
    password=$(openssl rand -hex 32)
    [[ $password =~ ^[0-9a-f]{64}$ ]] || die "Could not generate the password of the database browser account."
    # The database prints parts of a failed statement, and these statements hold the password.
    sql 2> /dev/null <<EOF || die "Could not create the database browser account for Plus Manager. Nothing was saved."
CREATE USER IF NOT EXISTS 'plus_browser'@'127.0.0.1' IDENTIFIED BY '$password' WITH MAX_USER_CONNECTIONS 3 MAX_STATEMENT_TIME 3;
ALTER USER 'plus_browser'@'127.0.0.1' IDENTIFIED BY '$password';
GRANT SELECT, UPDATE ON \`plus\`.* TO 'plus_browser'@'127.0.0.1';
CREATE DATABASE IF NOT EXISTS plus_manager_guard;
CREATE SQL SECURITY DEFINER VIEW IF NOT EXISTS plus_manager_guard.row_tables AS
SELECT t.TABLE_SCHEMA AS db_name, t.TABLE_NAME AS table_name
FROM information_schema.TABLES t
WHERE t.TABLE_SCHEMA = 'plus' AND t.TABLE_TYPE='BASE TABLE' AND t.ENGINE='InnoDB'
AND NOT EXISTS (
    SELECT 1 FROM information_schema.TRIGGERS g
    WHERE g.EVENT_OBJECT_SCHEMA=t.TABLE_SCHEMA AND g.EVENT_OBJECT_TABLE=t.TABLE_NAME)
AND NOT EXISTS (
    SELECT 1 FROM information_schema.KEY_COLUMN_USAGE k
    WHERE k.REFERENCED_TABLE_SCHEMA=t.TABLE_SCHEMA AND k.REFERENCED_TABLE_NAME=t.TABLE_NAME);
GRANT SELECT ON plus_manager_guard.row_tables TO 'plus_browser'@'127.0.0.1';
EOF
    manager_env_add "BROWSER_DATABASE_URL=mysql://plus_browser:$password@127.0.0.1:3306/plus"
)

manager_maintenance() { # installs the maintenance helper of the installed Manager version; a failed download keeps the helper that is there
    local tag download
    tag=$(manager_installed_version)
    download=$(mktemp)
    if [ -n "$tag" ] && curl -fsSL --retry 3 "https://raw.githubusercontent.com/$MANAGER_REPO/$tag/scripts/maintenance.py" -o "$download" &&
        install -o root -g root -m 0700 "$download" "$MANAGER_MAINTENANCE_COMMAND"; then
        rm -f "$download"
        return
    fi
    rm -f "$download"
    if [ -e "$MANAGER_MAINTENANCE_COMMAND" ]; then
        say "      ${yellow}Could not download the Plus Manager maintenance helper. The installed one stays.${reset}"
    else
        say "      ${yellow}Could not download the Plus Manager maintenance helper, so maintenance stays off. Retry with: sudo plusemu-update --install-manager${reset}"
    fi
}

manager_sudoers() { # lets the Manager user run the two root helpers through sudo; visudo checks the file before it is used
    local next
    next=$(mktemp "$MANAGER_SUDOERS.XXXXXX")
    cat > "$next" <<EOF
$MANAGER_USER ALL=(root) NOPASSWD: $MANAGER_SYSTEM_COMMAND
$MANAGER_USER ALL=(root) NOPASSWD: $MANAGER_MAINTENANCE_COMMAND status, $MANAGER_MAINTENANCE_COMMAND start *
EOF
    if ! chmod 440 "$next" || ! visudo -cf "$next" || ! mv -f "$next" "$MANAGER_SUDOERS"; then
        rm -f "$next"
        die "Could not give Plus Manager its sudo rights. Check $LOG."
    fi
}

manager_nginx_files() { # the published Manager sites, the nginx include for them and the Manager's own working copy
    local working=$MANAGER_DIR/storage/app/nginx/sites.conf include="include $MANAGER_NGINX_SITES;"
    install -d -o root -g root -m 755 "${MANAGER_NGINX_SITES%/*}"
    if [ ! -e "$MANAGER_NGINX_SITES" ]; then install -o root -g root -m 644 /dev/null "$MANAGER_NGINX_SITES"; fi
    if [ ! -e "$working" ]; then
        runuser -u "$MANAGER_USER" -- install -d -m 700 "${working%/*}"
        runuser -u "$MANAGER_USER" -- install -m 600 "$MANAGER_NGINX_SITES" "$working"
    fi
    if [ "$(cat "$MANAGER_NGINX_INCLUDE" 2> /dev/null)" != "$include" ]; then
        printf '%s\n' "$include" > "$MANAGER_NGINX_INCLUDE"
        chmod 644 "$MANAGER_NGINX_INCLUDE"
        if ! nginx -t; then
            rm -f "$MANAGER_NGINX_INCLUDE"
            die "nginx refused the Plus Manager sites in $MANAGER_NGINX_SITES. Check $LOG, then run sudo plusemu-update --install-manager again."
        fi
        systemctl reload nginx || die "Could not reload nginx. Check: sudo nginx -t"
    fi
}

manager_unit() {
    cat <<EOF
[Unit]
Description=Plus Manager
After=network.target mariadb.service

[Service]
User=$MANAGER_USER
WorkingDirectory=$MANAGER_DIR
ExecStart=$MANAGER_DIR/plus-manager serve --host 127.0.0.1 --port 8000
Restart=on-failure
UMask=0077
PrivateTmp=true
ProtectHome=true
ProtectSystem=full
ReadOnlyPaths=$MANAGER_DIR
ReadWritePaths=$MANAGER_DIR/storage -${MANAGER_NGINX_SITES%/*} -/etc/ufw

[Install]
WantedBy=multi-user.target
EOF
}

manager_converter() (
    local arch=amd64 tmp
    [ ! -x "$HAB_CONVERTER" ] || return 0
    [ "${ARCH:-x64}" != arm64 ] || arch=arm64
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    fetch_checked https://github.com/plus-emulator/hab-converter/releases/download/v0.1.1 \
        "hab-converter-linux-$arch" "$tmp/converter" required || exit 1
    install -m 755 "$tmp/converter" "$HAB_CONVERTER"
)

manager_quote_commands() {
    local pair key value
    local -a replacements=()
    for pair in SERVICE_CONTROL_COMMAND=service NGINX_CONTROL_COMMAND=nginx FIREWALL_COMMAND=firewall; do
        key=${pair%=*}
        value="/usr/bin/sudo -n $MANAGER_SYSTEM_COMMAND ${pair#*=}"
        if grep -Fxq "$key=$value" "$MANAGER_DIR/.env"; then
            replacements+=(-e "s|^$key=$value\$|$key=\"$value\"|")
        fi
    done
    [ "${#replacements[@]}" -gt 0 ] || return 0
    runuser -u "$MANAGER_USER" -- env -i -C "$MANAGER_DIR" PATH=/usr/bin:/bin \
        sed -i "${replacements[@]}" .env || die "Could not quote the Plus Manager commands."
    printf -v "$1" '%s' yes
}

manager_access() { # manager_access <variable>: gives Plus Manager the access it needs; sets <variable> to yes when .env or the unit changed
    local env_file=$MANAGER_DIR/.env unit=$UNIT_DIR/plus-manager.service user line outcome=no
    local -a missing=() added=()
    command -v sudo > /dev/null || missing+=(sudo)
    command -v python3 > /dev/null || missing+=(python3)
    command -v setfacl > /dev/null || missing+=(acl)
    if [ "${#missing[@]}" -gt 0 ]; then
        DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l apt-get install -o DPkg::Lock::Timeout=300 -y --no-install-recommends "${missing[@]}" ||
            die "Could not install ${missing[*]}, which Plus Manager needs."
    fi
    user=$(env_value "$env_file" HOTEL_DATABASE_URL | sed -n 's|^mysql://\(manager_[A-Za-z0-9]*\):.*|\1|p')
    if [ -n "$user" ]; then
        manager_grants "$user" | sql || die "Could not give Plus Manager access to the hotel tables it needs."
    fi
    if ! grep -q '^BROWSER_DATABASE_URL=' "$env_file"; then
        manager_browser || exit 1
        outcome=yes
    fi
    if ! manager_converter; then
        say "  Asset conversion is unavailable. Retry with sudo plusemu-update --install-manager."
    fi
    manager_maintenance
    write_manager_system_command
    manager_sudoers
    manager_nginx_files

    manager_quote_commands outcome
    local key previous base="plusemu=Emulator,nginx=Web server,mariadb=Database,php$PHP-fpm=PHP"
    local -a replacements=()
    while IFS= read -r line; do
        key=${line%%=*}
        if ! previous=$(grep -m1 "^$key=" "$env_file"); then
            added+=("$line")
        elif [ "$previous" != "$line" ]; then
            case "$previous" in
                "FIGURE_XML_PATH=$HOTEL_ROOT/emulator/Config/figuredata.xml" | \
                "ASSET_ROOTS=\"Furniture=$HOTEL_ROOT/hotel-files/assets/furniture,Icons=$HOTEL_ROOT/hotel-files/c_images/hof_furni/icons,Clothing=$HOTEL_ROOT/hotel-files/assets/figure\"" | \
                'SERVICES=plusemu=Emulator' | "SERVICES=\"$base\"" | "SERVICES=\"$base,plusemu-camera=Camera\"" | \
                "SERVICES=\"$base,atom-rust=Website API,atom-nuxt=Website\"" | \
                "SERVICES=\"$base,plusemu-camera=Camera,atom-rust=Website API,atom-nuxt=Website\"")
                    replacements+=(-e "s|^$key=.*|$line|") ;;
            esac
        fi
    done < <(manager_settings)
    if [ "${#replacements[@]}" -gt 0 ]; then
        runuser -u "$MANAGER_USER" -- env -i -C "$MANAGER_DIR" PATH=/usr/bin:/bin \
            sed -i "${replacements[@]}" .env || die "Could not update the Plus Manager settings."
        outcome=yes
    fi
    if [ "${#added[@]}" -gt 0 ]; then
        manager_env_add "${added[@]}"
        outcome=yes
    fi

    if [ "$(cat "$unit" 2> /dev/null)" != "$(manager_unit)" ]; then
        manager_unit > "$unit"
        systemctl daemon-reload
        outcome=yes
    fi
    manager_files
    printf -v "$1" '%s' "$outcome"
    ok "Plus Manager can control the hotel services, the web server and the database."
}

# Plus Manager adds, replaces and removes files in these hotel folders, so they and their folders get the Manager group
# with group write. It replaces a file through a new one that keeps the old owner, so those files belong to the Manager.
manager_files() {
    local figure=$HOTEL_ROOT/emulator/manager/figuredata.xml link=$HOTEL_ROOT/emulator/Config/figuredata.xml path
    local -a uploads=("$HOTEL_ROOT"/hotel-files/{assets/furniture,assets/figure,c_images/hof_furni/icons,c_images/catalogue,c_images/album1584})
    local -a roots=("${uploads[@]}" "$HOTEL_ROOT/hotel-files/gamedata"
        "$HOTEL_ROOT"/client/{configuration,themes,plugins} "$HOTEL_ROOT/emulator/plugins" "${figure%/*}") folders=() files=()
    for path in "${roots[@]}"; do
        [ "$(realpath -m "$path")" = "$path" ] || die "Check the linked Manager folder $path."
        if [ ! -d "$path" ]; then install -d -m 755 "$path"; fi
        # Dot folders such as the emulator's plugins/.staging are not the Manager's.
        mapfile -d '' -t -O "${#folders[@]}" folders < <(find "$path" -name '.*' -prune -o -type d -print0)
    done
    # The emulator reads Config/figuredata.xml, and the Manager may not write in Config. A regular file there is the newest
    # copy: from the first setup or from an update.
    [ ! -L "$figure" ] || die "Check the linked Manager file $figure."
    if [ -f "$link" ] && [ ! -L "$link" ]; then mv -fT "$link" "$figure"; fi
    if [ -f "$figure" ] && [ ! -e "$link" ] && [ ! -L "$link" ]; then ln -s ../manager/figuredata.xml "$link"; fi
    for path in "$HOTEL_ROOT"/hotel-files/gamedata/{FigureData,FigureMap,ClothingPending}.json "$HOTEL_ROOT/client/configuration/ui-config.json" "$figure"; do
        if [ -f "$path" ] && [ ! -L "$path" ]; then files+=("$path"); fi
    done
    chown -h ":$MANAGER_USER" "${folders[@]}" && chmod g+w "${folders[@]}" || die "Could not give Plus Manager access to the hotel folders."
    # Manager keeps a private umask. Only public uploads need to inherit read access for nginx.
    if ! command -v setfacl > /dev/null || ! find "${uploads[@]}" -name '.*' -prune -o -type d -exec setfacl -P -d -m u:www-data:rx {} +; then
        say "  nginx may not be able to read new Manager uploads. Check filesystem ACL support and run sudo plusemu-update --install-manager."
    fi
    if [ "${#files[@]}" -gt 0 ]; then
        chown -h "$MANAGER_USER:$MANAGER_USER" "${files[@]}" || die "Could not give Plus Manager access to the hotel files."
    fi
    if [ -f "$figure" ]; then chmod a+r "$figure"; fi
}

# The installer writes the Manager's folders and files as root, so every run gives them back, also one that fails.
restore_manager_files() {
    [ -f "$MANAGER_DIR/.plusemu-installer" ] || return 0
    (manager_files) || say "  ${yellow}Plus Manager may not be able to change the hotel files. Run: sudo plusemu-update --install-manager${reset}"
}

# The plus-manager-system command. Plus Manager runs it as root through sudo, so it allows only what the Manager
# needs: the listed services, publishing its own nginx sites, and a part of ufw.
manager_system() {
    case ${1:-} in
        service)
            [ "$#" = 3 ] || manager_system_usage
            manager_system_service "$2" "$3"
            ;;
        nginx)
            case "$#:${2:-}" in
                2:test) manager_system_nginx_test ;;
                2:reload) exec systemctl reload nginx ;;
                *) manager_system_usage ;;
            esac
            ;;
        firewall)
            shift
            manager_system_firewall "$@"
            ;;
        *) manager_system_usage ;;
    esac
}

manager_system_usage() {
    echo 'Usage: plus-manager-system service <status|logs|start|stop|restart> <name> | nginx <test|reload> | firewall <ufw arguments>' >&2
    exit 2
}

manager_system_listed() { # manager_system_listed <word> <list...>: the word is in the list
    local item
    for item in "${@:2}"; do
        if [ "$item" = "$1" ]; then return 0; fi
    done
    return 1
}

manager_system_service() { # manager_system_service <action> <service>
    if ! manager_system_listed "$2" "${allowed_services[@]}"; then
        echo 'Plus Manager may not control this service.' >&2
        exit 1
    fi
    case $1 in
        status) exec systemctl is-active "$2" ;;
        logs) exec journalctl -u "$2" -n 200 --no-pager ;;
        start | restart) exec systemctl "$1" "$2" ;;
        stop)
            if manager_system_listed "$2" "${keep_running[@]}"; then
                echo 'This service must keep running. Restart it instead.' >&2
                exit 1
            fi
            exec systemctl stop "$2"
            ;;
    esac
    echo 'Unknown service action.' >&2
    exit 1
}

manager_system_firewall() {
    case ${1:-} in
        status | show | allow | deny | reject | limit | delete | prepend | disable) exec "$UFW" "$@" ;;
        --force) if [ "$#" = 2 ] && [ "$2" = enable ]; then exec "$UFW" --force enable; fi ;;
    esac
    echo 'Plus Manager may not run this firewall command.' >&2
    exit 1
}

manager_system_nginx_test() { # publishes the Manager's working copy of its sites when it passes the checks and nginx -t
    local fd text previous='' output limit=262144
    # Every check reads the one open file, so a link or a swap after the checks cannot change what is published.
    if ! { exec {fd}< "$nginx_working"; } 2> /dev/null; then
        echo 'Cannot open the Plus Manager copy of the nginx sites.' >&2
        exit 1
    fi
    case $(stat -c '%F:%U' - <&"$fd") in
        "regular file:$MANAGER_USER" | "regular empty file:$MANAGER_USER") ;;
        *)
            echo 'The Plus Manager copy of the nginx sites must be a regular file of the Manager user.' >&2
            exit 1
            ;;
    esac
    IFS= read -r -N "$((limit + 1))" text <&"$fd" || true
    exec {fd}<&-
    if [ "${#text}" -gt "$limit" ]; then
        echo 'The Plus Manager copy of the nginx sites is larger than 256 KiB.' >&2
        exit 1
    fi
    manager_system_check_sites "$text" || exit 1
    if [ -f "$MANAGER_NGINX_SITES" ]; then
        previous=$(cat "$MANAGER_NGINX_SITES"; printf x)
        previous=${previous%x}
    fi
    if ! manager_system_publish "$text"; then
        echo 'Could not write the nginx sites.' >&2
        exit 1
    fi
    if ! output=$(nginx -t 2>&1); then
        manager_system_publish "$previous" || echo 'Could not put the previous nginx sites back.' >&2
        printf '%s\n' "$output" >&2
        exit 1
    fi
    printf '%s\n' "$output"
}

# nginx reads the sites as root, so only server and location blocks with these directives may pass. Others such as
# include, root, access_log or ssl_certificate_key would let the panel read or write files as root.
manager_system_check_sites() { # manager_system_check_sites <text>: says "line <n>: <reason>" and fails when a line breaks the rules
    local line name number=0 depth=0
    local directives=' listen server_name server_tokens proxy_pass proxy_http_version proxy_set_header proxy_read_timeout proxy_send_timeout proxy_connect_timeout proxy_buffering proxy_redirect client_max_body_size return add_header '
    local first=$'[^[:cntrl:][:space:]{};#"\'\\]' rest=$'[^[:cntrl:]{};#"\'\\]'
    local ignored='^[[:blank:]]*(#.*)?$' server='^[[:blank:]]*server[[:blank:]]+\{[[:blank:]]*$' close='^[[:blank:]]*\}[[:blank:]]*$'
    local location="^[[:blank:]]*location[[:blank:]]$first$rest*\\{[[:blank:]]*\$"
    local directive="^[[:blank:]]*([a-z_]+)[[:blank:]]$first$rest*;[[:blank:]]*\$"
    while IFS= read -r line; do
        number=$((number + 1))
        if [[ $line =~ $ignored ]]; then
            continue
        elif [[ $line =~ $server ]]; then
            if [ "$depth" != 0 ]; then echo "line $number: a server block must not be inside another block" >&2; return 1; fi
            depth=1
        elif [[ $line =~ $location ]]; then
            if [ "$depth" = 0 ]; then echo "line $number: a location block must be inside a server block" >&2; return 1; fi
            depth=$((depth + 1))
        elif [[ $line =~ $close ]]; then
            if [ "$depth" = 0 ]; then echo "line $number: this } closes no block" >&2; return 1; fi
            depth=$((depth - 1))
        elif [[ $line =~ $directive ]]; then
            name=${BASH_REMATCH[1]}
            if [[ $directives != *" $name "* ]]; then echo "line $number: $name is not allowed" >&2; return 1; fi
            if [ "$depth" = 0 ]; then echo "line $number: $name must be inside a server block" >&2; return 1; fi
            # nginx creates a listen socket file as root, at any path.
            if [ "$name" = listen ] && [[ $line == *unix:* ]]; then echo "line $number: listen must use a port, not a Unix socket" >&2; return 1; fi
        else
            echo "line $number: only one simple statement per line is allowed, without quotes, backslashes or control characters" >&2
            return 1
        fi
    done <<< "$text"
    if [ "$depth" != 0 ]; then
        echo "line $number: a block is not closed" >&2
        return 1
    fi
}

manager_system_publish() { # manager_system_publish <text>: replaces the published sites through a new file in the same folder
    local next
    next=$(mktemp "$MANAGER_NGINX_SITES.XXXXXX") || return 1
    if printf '%s' "$1" > "$next" && chmod 644 "$next" && mv -f "$next" "$MANAGER_NGINX_SITES"; then return 0; fi
    rm -f "$next"
    return 1
}

write_manager_system_command() {
    local nginx_working=$MANAGER_DIR/storage/app/nginx/sites.conf next
    local -a allowed_services keep_running
    IFS=, read -ra allowed_services <<< "$(manager_services)"
    allowed_services=("${allowed_services[@]%%=*}")
    IFS=, read -ra keep_running <<< "$MANAGER_KEEP_RUNNING"
    mkdir -p "${MANAGER_SYSTEM_COMMAND%/*}"
    next=$(mktemp "$MANAGER_SYSTEM_COMMAND.XXXXXX")
    {
        echo '#!/usr/bin/env bash'
        echo '# Installed by the PlusEMU installer. Plus Manager runs it through sudo to control services, nginx and ufw.'
        echo 'set -Eeuo pipefail'
        echo 'LC_ALL=C'
        declare -p MANAGER_USER MANAGER_NGINX_SITES UFW nginx_working allowed_services keep_running
        declare -f manager_system manager_system_usage manager_system_listed manager_system_service manager_system_firewall \
            manager_system_nginx_test manager_system_check_sites manager_system_publish
        echo 'manager_system "$@"'
    } > "$next"
    chmod 755 "$next"
    mv -f "$next" "$MANAGER_SYSTEM_COMMAND"
}

manager_site() {
    local login_limits housekeeping_limits conn_limit
    site_limits
    cat <<EOF
# Plus Manager, generated by the PlusEMU installer.
server {
    listen 80;
    listen [::]:80;
    listen 443 ssl;
    listen [::]:443 ssl;
    server_name manager.$DOMAIN;
    ssl_certificate $SSL_DIR/cert.pem;
    ssl_certificate_key $SSL_DIR/key.pem;
    if (\$plusemu_from_cloudflare = 0) { return 444; }
    if (\$scheme = http) { return 301 https://manager.$DOMAIN\$request_uri; }

    server_tokens off;
    client_max_body_size 32m;
    proxy_read_timeout 300s;
    proxy_set_header Host manager.$DOMAIN;
    proxy_set_header X-Forwarded-Host manager.$DOMAIN;
    proxy_set_header X-Forwarded-Port 443;
    proxy_set_header X-Forwarded-Proto https;
    proxy_set_header X-Forwarded-For \$remote_addr;
    proxy_set_header X-Real-IP \$remote_addr;
    proxy_set_header Forwarded "";
    proxy_hide_header Cache-Control;
    add_header Cache-Control "private, no-store" always;
    add_header Strict-Transport-Security "max-age=31536000" always;
    add_header X-Content-Type-Options nosniff always;
    add_header X-Frame-Options DENY always;
    add_header Referrer-Policy same-origin always;
    add_header X-Robots-Tag noindex always;

    location ~ ^/(login|two-factor)/?\$ {
        $login_limits
        proxy_pass http://127.0.0.1:8000;
    }
    location / {
        $conn_limit
        proxy_pass http://127.0.0.1:8000;
    }
}
EOF
}

manager_login() { # manager_login [address]: the public login answers, asked at this Cloudflare address when one is given
    local url=https://manager.$DOMAIN
    local -a probe=(curl -fsS --max-time 8)
    if [ -n "${1:-}" ]; then probe+=(--resolve "manager.$DOMAIN:443:$1"); fi
    [[ $("${probe[@]}" "$url/login") == *"Plus Manager"* ]] &&
        [ "$("${probe[@]}" -o /dev/null -w '%{http_code} %{redirect_url}' "$url/")" = "302 $url/login" ]
}

manager_public() { # waits up to a minute until Cloudflare serves the Manager; says what Cloudflare answered if it does not
    local host=manager.$DOMAIN edge status attempt
    local -a at=()
    # A server can remember for 30 minutes that a new name did not exist, so the hotel's own Cloudflare address is asked first.
    edge=$(getent ahostsv4 "$DOMAIN" | awk 'NR == 1 {print $1}') || true
    if [ -n "$edge" ]; then
        at=(--resolve "$host:443:$edge")
        for attempt in {1..12}; do
            if manager_login "$edge"; then
                manager_login || say "  The new address can take up to 30 minutes to work on every network."
                return 0
            fi
            if [ "$attempt" = 1 ]; then say "  Waiting for Cloudflare to serve $host. This can take a minute."; fi
            sleep 5
        done
    fi
    if manager_login; then return 0; fi
    status=$(curl -s -o /dev/null -w '%{http_code}' --max-time 8 "${at[@]}" "https://$host/login") || true
    say "  Could not verify https://$host/login. Cloudflare answered with HTTP ${status:-000} (000 means no answer)."
    say "  Check the proxied DNS record for $host and Full (strict) TLS in Cloudflare."
    return 1
}

manager_proxy() (
    local site=$NGINX_DIR/conf.d/plusemu-manager.conf config result backup changed=no previous='' url=https://manager.$DOMAIN
    local CF_ERROR='' CF_ZONE=''
    local -a manager=(runuser -u plus-manager -- env -i -C "$MANAGER_DIR" PATH=/usr/bin:/bin)
    config=$(manager_site) || return 1
    if [ -e "$site" ]; then
        if [ "$(< "$site")" != "$config" ]; then
            say "  $site already contains another configuration. Check it before you retry."
            return 1
        fi
    else
        printf '%s\n' "$config" > "$site" || return 1
        changed=yes
    fi
    # shellcheck disable=SC2317 # Called by the EXIT trap.
    restore_manager() {
        if [ "$changed" = yes ]; then rm -f "$site"; fi
        if [ -n "$previous" ]; then
            "${manager[@]}" mv -T "$previous" .env && systemctl restart plus-manager
        fi
    }
    trap restore_manager EXIT
    if ! result=$(nginx -t 2>&1) || [[ $result == *"conflicting server name"* ]]; then
        say "  nginx rejected the Manager site. Check $LOG."
        echo "$result"
        return 1
    fi
    if [ -n "$CLOUDFLARE_TOKEN" ]; then
        if [[ ! $SERVER_IP =~ ^[0-9]+(\.[0-9]+){3}$ ]] || [ "$(remote_database_list "$SERVER_IP")" != "$SERVER_IP" ]; then
            say "  Could not determine the server IPv4 address. Check the network and retry."
            return 1
        fi
        if ! cf_api GET "/zones?name=$DOMAIN" || ! CF_ZONE=$(jq -er '.result[0].id // empty' <<< "$CF_BODY") ||
            ! cloudflare_proxy_dns "manager.$DOMAIN"; then
            say "  Could not set up manager.$DOMAIN. Check Zone Read and DNS Edit for $DOMAIN. ${CF_ERROR:-}"
            return 1
        fi
        unset CLOUDFLARE_TOKEN
    fi
    if ! "${manager[@]}" grep -Fxq "APP_URL=$url" .env || ! "${manager[@]}" grep -Fxq 'TRUSTED_PROXIES=127.0.0.1' .env; then
        backup=$("${manager[@]}" mktemp .env.XXXXXXXX) || return 1
        "${manager[@]}" cp .env "$backup" || return 1
        previous=$backup
        "${manager[@]}" sed -i -e "1i APP_URL=$url\nTRUSTED_PROXIES=127.0.0.1" \
            -e '/^TRUSTED_PROXIES=/d' -e '/^APP_URL=/d' .env || return 1
        systemctl restart plus-manager || return 1
        manager_wait || return 1
    fi
    systemctl reload nginx || return 1
    trap - EXIT
    if [ -n "$previous" ]; then "${manager[@]}" rm "$previous"; fi
)

manager_publish() (
    set +x
    local host=manager.$DOMAIN CLOUDFLARE_TOKEN=${manager_token:-}
    if [[ ! $DOMAIN =~ ^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}$ ]] || [ "${WS_HOST,,}" = "$host" ]; then
        say "  Check the domain and WebSocket address in $STATE_FILE. Manager needs its own hostname."
        return 1
    fi
    if ! grep -qs 'default 0;' "$REAL_IP_CONF"; then
        say "  Refresh the trusted Cloudflare addresses with sudo plusemu-cloudflare-ips before publishing Manager."
        return 1
    fi
    if ! openssl x509 -in "$SSL_DIR/cert.pem" -noout -checkend 0 > /dev/null ||
        ! openssl x509 -in "$SSL_DIR/cert.pem" -noout -checkhost "$host" | grep -q 'does match certificate'; then
        say "  The hotel needs an HTTPS certificate that covers $host."
        return 1
    fi
    if [ -z "$CLOUDFLARE_TOKEN" ]; then
        read_secret CLOUDFLARE_TOKEN "Paste a Cloudflare token with Zone Read and DNS Edit for $DOMAIN, or press Enter to use existing DNS" || true
    fi
    if [ -z "$CLOUDFLARE_TOKEN" ] && ! getent ahosts "$host" > /dev/null; then
        say "  To create the DNS record for $host, provide a Cloudflare token at the prompt or set PLUSEMU_CLOUDFLARE_TOKEN."
        return 1
    fi
    manager_proxy || return 1
    manager_public || return 1
)

manager_wait() { # the Manager runs and answers on this server
    local host
    # In production the Manager serves only the host in its APP_URL and answers every other host with 400.
    host=$(sed -n '/^APP_URL=/{s/^APP_URL="\?https\?:\/\/\([^/"]*\).*/\1/p;q}' "$MANAGER_DIR/.env")
    for _ in {1..30}; do
        if systemctl is-active --quiet plus-manager &&
            curl -fsS --max-time 2 -o /dev/null -H "Host: ${host:-127.0.0.1:8000}" http://127.0.0.1:8000/login 2> /dev/null; then
            return 0
        fi
        sleep 1
    done
    return 1
}

sync_manager_r2() (
    local config=${STATE_FILE%/*}/r2.conf dest=${RCLONE%/*}/manager-r2.conf temp link
    [ -f "$MANAGER_DIR/.plusemu-installer" ] || return 0
    if [ ! -f "$config" ]; then
        rm -f "$dest"
        return
    fi
    if cmp -s "$config" "$dest"; then return 0; fi
    rm -f "$dest"
    [ "${PLUSEMU_YES:-0}" != 1 ] || return 0
    say "  Linking lets the Plus Manager service read all backups, including passwords, and delete unlocked copies."
    ask link "Connect Plus Manager to this R2 bucket? (yes/no)" no
    case "${link,,}" in yes | y) ;; *) return 0 ;; esac
    temp=$(mktemp "$dest.XXXXXX")
    trap 'rm -f "$temp"' EXIT
    cp "$config" "$temp"
    chgrp plus-manager "$temp"
    chmod 640 "$temp"
    mv -f "$temp" "$dest"
)

install_manager() {
    step "Setting up Plus Manager"
    local unit=$UNIT_DIR/plus-manager.service access_changed
    if [ ! -e "$MANAGER_DIR" ]; then
        if [ -e "$unit" ] || [ -e "$MANAGER_CREDENTIALS" ]; then
            die "Found an existing Manager service or login without $MANAGER_DIR. Check the installation first."
        fi
        if ! (manager_requirements); then
            if [ "${1:-}" = optional ]; then
                say "  Your hotel is installed. Add Plus Manager later with: sudo plusemu-update --install-manager"
                return
            fi
            exit 1
        fi
        id plus-manager > /dev/null 2>&1 || useradd --system --user-group --home-dir "$MANAGER_DIR" --no-create-home --shell /usr/sbin/nologin plus-manager
        manager_prepare
    elif [ ! -f "$MANAGER_DIR/.plusemu-installer" ]; then
        die "The installer does not manage $MANAGER_DIR. Your existing files have not been changed."
    elif [ ! -f "$MANAGER_DIR/.env" ] || [ ! -x "$MANAGER_DIR/plus-manager" ]; then
        die "Found an incomplete installation in $MANAGER_DIR. Check it before installing Plus Manager."
    fi

    manager_access access_changed
    sync_manager_r2
    if [ "$access_changed" = yes ] && systemctl is-active --quiet plus-manager; then systemctl restart plus-manager; fi
    systemctl enable --now plus-manager
    manager_wait || die "Plus Manager did not start. Check sudo journalctl -u plus-manager -n 50."
    if [ -f "$MANAGER_CREDENTIALS" ]; then say "  First login: sudo cat $MANAGER_CREDENTIALS"; fi
    if [ -z "${DOMAIN:-}" ]; then
        say "  No domain is saved in $STATE_FILE. Set up a hotel domain before publishing Manager."
    elif is_local; then
        ok "Plus Manager is running at http://127.0.0.1:8000/login on this computer."
    elif manager_publish; then
        ok "Sign in to Plus Manager at https://manager.$DOMAIN/login"
    else
        say "  Manager is installed, but public access needs attention. Retry with sudo plusemu-update --install-manager"
        [ "${1:-}" = optional ] || exit 1
    fi
}

manager_replace() ( # manager_replace <installed tag> <new tag>: puts in the new version and brings the old one back if anything fails
    local current=$1 latest=$2 stage previous=$MANAGER_DIR.previous stopped=no swapped=no item access_changed
    local -a run=(runuser -u plus-manager -- env -i -C "$MANAGER_DIR" HOME="$MANAGER_DIR" PATH=/usr/bin:/bin)
    stage=$(mktemp -d "$MANAGER_DIR.XXXXXXXX")
    # shellcheck disable=SC2317,SC2329 # Called by the EXIT trap.
    restore_manager() {
        local status=$?
        rm -rf "$stage"
        if [ "$status" = 0 ]; then
            rm -rf "$previous"
            return
        fi
        [ "$stopped" = yes ] || return
        say ""
        say "  Putting back Plus Manager ${current:-as it was}."
        systemctl stop plus-manager || true
        if [ "$swapped" = yes ] && ! { rm -rf "$MANAGER_DIR" && mv -T "$previous" "$MANAGER_DIR"; }; then
            say "  Could not put the old files back. A copy is in $previous."
            return
        fi
        if systemctl start plus-manager && manager_wait; then
            say "  ${green}✓${reset} Plus Manager runs as before. Your accounts and settings are unchanged."
        else
            say "  The old Plus Manager did not start. Check: sudo journalctl -u plus-manager -n 50"
        fi
    }
    trap restore_manager EXIT

    step "Downloading Plus Manager $latest"
    manager_fetch "$stage" "$latest"
    ok "Downloaded Plus Manager $latest."

    step "Installing Plus Manager $latest"
    say "      Plus Manager is offline for a moment. The hotel keeps running."
    rm -rf "$previous"
    stopped=yes
    systemctl stop plus-manager || die "Could not stop Plus Manager. Nothing was changed."
    cp -a "$MANAGER_DIR" "$previous" || die "Could not save a copy of the current Plus Manager. Check the free disk space."
    swapped=yes
    while IFS= read -r -d '' item; do
        rm -rf "${MANAGER_DIR:?}/${item##*/}" || die "Could not replace the Plus Manager files."
        mv "$item" "$MANAGER_DIR/" || die "Could not replace the Plus Manager files."
    done < <(find "$stage" -mindepth 1 -maxdepth 1 ! -name storage ! -name .build -print0)
    "${run[@]}" mkdir -p storage/app storage/logs || die "Could not prepare the Plus Manager storage folder."
    ok "Kept your settings, accounts and uploads."
    say "      Updating the Manager database."
    manager_quote_commands access_changed
    "${run[@]}" ./plus-manager migrate --force || die "The Manager database update failed."
    printf '%s\n' "$latest" > "$MANAGER_DIR/.plusemu-installer" || die "Could not save the Plus Manager version."
    manager_access access_changed
    ok "Updated the Manager database and hotel access."

    step "Starting Plus Manager $latest"
    systemctl start plus-manager || die "Plus Manager $latest did not start."
    manager_wait || die "Plus Manager $latest did not start."
    ok "Plus Manager $latest is running."
)

update_manager() {
    local current latest url access_changed
    STEP=0 TOTAL_STEPS=4
    step "Checking for a new Plus Manager"
    [ -e "$MANAGER_DIR" ] || die "Plus Manager is not installed on this server. Add it with: sudo plusemu-update --install-manager"
    [ -f "$MANAGER_DIR/.plusemu-installer" ] || die "The installer does not manage $MANAGER_DIR. Your existing files have not been changed."
    if [ ! -f "$MANAGER_DIR/.env" ] || [ ! -x "$MANAGER_DIR/plus-manager" ]; then
        die "Found an incomplete installation in $MANAGER_DIR. Check it before updating Plus Manager."
    fi
    [ -f "$UNIT_DIR/plus-manager.service" ] || die "The Plus Manager setup did not finish. Finish it with: sudo plusemu-update --install-manager"
    current=$(manager_installed_version)
    latest=$(manager_latest) || die "Could not find the newest Plus Manager release. Check the internet connection and try again."
    url=$(env_value "$MANAGER_DIR/.env" APP_URL)/login
    if [ "$current" = "$latest" ]; then
        manager_access access_changed
        if [ "$access_changed" = yes ] && systemctl is-active --quiet plus-manager; then
            systemctl restart plus-manager
            manager_wait || die "Plus Manager did not start. Check sudo journalctl -u plus-manager -n 50."
        fi
        say ""
        say "${green}${bold}✓ Plus Manager $current is already the newest version.${reset}"
        say "  Sign in at $url"
        return
    fi
    ok "New version found: ${current:-your version} -> ${bold}$latest${reset}"
    require_free_space 2 /opt
    manager_replace "$current" "$latest"
    say ""
    say "${green}${bold}✓ Plus Manager is updated to $latest.${reset}"
    say "  Sign in at $url"
    say ""
}

manager_update_hint() { # one line for the hotel update overview, when the installer manages Plus Manager
    local current latest
    [ -f "$MANAGER_DIR/.plusemu-installer" ] || return 0
    latest=$(manager_latest) || return 0
    current=$(manager_installed_version)
    if [ "$current" = "$latest" ]; then
        say "  Plus Manager:       $current (up to date)"
    else
        say "  Plus Manager:       ${current:-older version} -> ${bold}$latest${reset} (install with: sudo plusemu-update --update-manager)"
    fi
}

manager_main() { # manager_main [update]: --install-manager, or --update-manager with "update"
    { set +x; } 2> /dev/null
    local manager_token=${PLUSEMU_CLOUDFLARE_TOKEN:-} DOMAIN='' WS_URL='' LOCAL=no
    unset PLUSEMU_CLOUDFLARE_TOKEN
    MODE=update
    LOG=$UPDATE_LOG
    preflight 1
    if [ ! -f "$STATE_FILE" ] || [ ! -x "$HOTEL_ROOT/emulator/Plus Emulator" ]; then
        die "No hotel from the PlusEMU installer was found on this server. Install one first."
    fi
    exec 9> "$LOCK_FILE"
    flock -n 9 || die "An update or a backup is running. Try again in a few minutes."
    require_finished_update
    touch "$LOG"
    chmod 600 "$LOG"
    exec >> "$LOG" 2>&1
    trap 'on_error $LINENO' ERR
    # shellcheck disable=SC1090
    . "$STATE_FILE"
    if [ "${1:-}" = update ]; then
        update_manager
        return
    fi
    if ! is_local && [ -n "$DOMAIN" ]; then derive_settings; fi
    TOTAL_STEPS=1
    install_manager
}

camera_main() { # --install-camera: set up the camera on a hotel that is already installed
    MODE=update
    trap 'on_error $LINENO' ERR
    preflight 1
    if [ ! -f "$STATE_FILE" ] || [ ! -x "$HOTEL_ROOT/emulator/Plus Emulator" ]; then
        die "No hotel from the PlusEMU installer was found on this server. Install one first."
    fi
    if [ ! -f "$HOTEL_ROOT/emulator/CameraRenderer/server.mjs" ]; then
        die "Your PlusEMU version has no camera yet. Update it with: sudo plusemu-update. The update sets up the camera too."
    fi
    exec 9> "$LOCK_FILE"
    flock -n 9 || die "An update or a backup is running. Try again in a few minutes."
    require_finished_update
    exec >> "$LOG" 2>&1
    # shellcheck disable=SC1090
    . "$STATE_FILE"
    if is_local; then export PATH=/opt/plusemu-node/bin:$PATH; fi
    command -v node > /dev/null || die "Node.js is missing. Run the installer again without --install-camera to repair the hotel."
    TOTAL_STEPS=2
    local config=$HOTEL_ROOT/emulator/Config/config.json before
    sed -i '1s/^\xEF\xBB\xBF//' "$config"

    step "Setting up the camera"
    before=$(cat "$config")
    camera_settings "$config"
    mkdir -p "$HOTEL_ROOT/camera" && chown plusemu:plusemu "$HOTEL_ROOT/camera"
    if [ "$(cat "$config")" != "$before" ]; then
        # The emulator reads its camera settings when it starts.
        systemctl restart plusemu
        wait_for_emulator || die "The emulator didn't start. See: journalctl -u plusemu -n 100"
        ok "The emulator restarted with the camera settings (players were disconnected)"
    fi
    camera_service || die "The camera service did not start. See $LOG and: journalctl -u plusemu-camera -n 50"
    ok "The camera service is running (plusemu-camera)"

    step "Serving the photos"
    add_camera_route || die "Could not add the /camera/ route to $NGINX_DIR/sites-available/hotel.conf. Nothing was changed there. See $LOG"
    if draws_avatars; then
        if ! add_avatar_route || ! website_avatars; then die "Could not set up avatar images. Check $LOG."; fi
    fi
    ok "nginx serves the photos at /camera/"
    say ""
    say "${green}${bold}✓ Players can take photos now.${reset} They may need to reload the hotel page."
    say ""
}

install_camera() {
    step "Setting up the camera"
    if [ ! -f "$HOTEL_ROOT/emulator/CameraRenderer/server.mjs" ]; then
        ok "Skipped: this PlusEMU release has no camera service yet. Get it later with: sudo plusemu-update"
        return
    fi
    CAMERA_READY=no
    if camera_service; then
        CAMERA_READY=yes
        ok "Players can take photos (service plusemu-camera)"
    else
        say "      ${yellow}The camera could not be set up, so photos do not work yet. The rest of the hotel works.${reset}"
        say "      ${yellow}Details: $LOG and journalctl -u plusemu-camera -n 50. Run the installer again to retry.${reset}"
    fi
}

atom_theme_option() { # the chosen theme for a new website; a finished website keeps the theme its owner chose in housekeeping
    if [ "$(sql -N plus -e 'SELECT COUNT(*) FROM website_installation WHERE completed = 1' 2>/dev/null || echo 0)" = 0 ]; then
        printf -- '--theme=%s' "${HOTEL_THEME:-dusk}"
    fi
}

build_website_themes() { # build_website_themes <active theme>: run in the website folder
    local theme
    for theme in resources/themes/*/; do
        theme=$(basename "$theme")
        if [ "$theme" = "$1" ] || ! jq -e --arg script "build:$theme" '.scripts[$script]' package.json > /dev/null; then continue; fi
        npm run "build:$theme" || say "      ${yellow}The $theme theme did not build, so it cannot be switched on yet. Details: $LOG${reset}"
    done
    # Older websites share one build folder, so the active theme builds last.
    npm run "build:$1" || die "The $1 website theme did not build. Details: $LOG. Run the installer again to retry."
}

# In a Rust hotel, Atom CMS serves housekeeping only. Its scheduler stays: atom-rust's scheduled tasks are the same ones.
headless_cms() { # the headless settings; the caller caches them
    local cms=$HOTEL_ROOT/cms site
    site=$(site_url)
    set_env "$cms/.env" ATOM_MODE headless
    set_env "$cms/.env" ATOM_FRONTEND_URL "$site"
    set_env "$cms/.env" ATOM_CORS_ORIGINS "$site"
    # atom-rust names its session cookie from APP_NAME too, so the same name would sign the owner out of one of them.
    set_env "$cms/.env" SESSION_COOKIE atom_housekeeping_session
}

build_housekeeping() {
    local cms=$HOTEL_ROOT/cms
    if [ ! -d "$cms/node_modules" ]; then (cd "$cms" && npm ci --no-audit --no-fund); fi
    (cd "$cms" && npm run build:housekeeping)
}

remove_website_builds() { rm -rf "$HOTEL_ROOT/cms/public/build" "$HOTEL_ROOT/cms/node_modules"; } # the PHP website themes, which a Rust hotel never shows

website_logo_folder() { # the logo generator saves new logos here as the web server
    local logos=$HOTEL_ROOT/cms/public/assets/images/generated-logos
    mkdir -p "$logos" && chown www-data:www-data "$logos"
}

optimize_cms() { (cd "$HOTEL_ROOT/cms" && php artisan optimize && chown -R www-data:www-data storage bootstrap/cache); }

stage_cms() { # stage_cms <ref> <dir>: a copy of the installed Atom CMS at that ref, built, while the website keeps running
    local dir=$2 theme
    mkdir -p "$dir"
    # The running website writes in storage, and that folder moves over as a whole at the end.
    tar -C "$HOTEL_ROOT/cms" --exclude=./node_modules --exclude=./storage -cf - . | tar -C "$dir" -xpf - ||
        die "Could not copy Atom CMS. Nothing was changed. Details: $LOG"
    { [ -f "$dir/artisan" ] && [ -d "$dir/.git" ]; } || die "The copy of Atom CMS is incomplete. Nothing was changed. Details: $LOG"
    mkdir -p "$dir"/storage/{logs,framework/{cache/data,sessions,views}}
    # The old code's cached paths and packages.
    rm -f "$dir"/bootstrap/cache/*.php
    clone "$ATOM_REPO" "$1" "$dir" || die "Could not download Atom CMS $1. Nothing was changed. Try again later."
    export COMPOSER_ALLOW_SUPERUSER=1 COMPOSER_NO_INTERACTION=1
    if rust_on; then
        (cd "$dir" && composer install --no-dev --optimize-autoloader && npm ci --no-audit --no-fund && npm run build:housekeeping) ||
            die "Atom CMS $1 did not build. Nothing was changed. Details: $LOG"
        return
    fi
    theme=$(sql -N plus -e "SELECT value FROM website_settings WHERE \`key\` = 'theme'")
    (cd "$dir" && composer install --no-dev --optimize-autoloader && npm ci --no-audit --no-fund && build_website_themes "$theme") ||
        die "Atom CMS $1 did not build. Nothing was changed. Details: $LOG"
}

install_staged_cms() { # install_staged_cms <dir> <old dir>: the database update, then the staged website in place of the installed one
    local cms=$HOTEL_ROOT/cms path
    (cd "$1" && php artisan migrate --force) || die "The Atom CMS database update failed. Details: $LOG"
    # The old website leaves its place first, so it never runs without its settings. Then the files that change while it runs move into the new one.
    mv "$cms" "$2"
    for path in .env storage public/assets/images/generated-logos; do
        if [ -e "$2/$path" ]; then
            rm -rf "${1:?}/$path"
            mkdir -p "$(dirname "$1/$path")"
            mv "$2/$path" "$1/$path"
        fi
    done
    mv "$1" "$cms"
    (cd "$cms" && php artisan optimize:clear)
    optimize_cms
    if rust_on; then remove_website_builds; fi
}

install_cms() {
    step "Installing the Atom CMS website"
    local cms=$HOTEL_ROOT/cms env=$HOTEL_ROOT/cms/.env
    export COMPOSER_ALLOW_SUPERUSER=1 COMPOSER_NO_INTERACTION=1
    cd "$cms"
    if [ ! -f "$env" ]; then
        cp .env.example "$env"
        set_env "$env" APP_LOCALE "${HOTEL_LANGUAGE:-en}"
    fi
    set_env "$env" APP_NAME "$HOTEL_NAME"
    set_env "$env" APP_ENV production
    set_env "$env" APP_DEBUG false
    set_env "$env" APP_URL "$SITE_URL"
    set_env "$env" LOG_LEVEL warning
    set_env "$env" DB_CONNECTION mariadb
    set_env "$env" DB_HOST 127.0.0.1
    set_env "$env" DB_PORT 3306
    set_env "$env" DB_DATABASE plus
    set_env "$env" DB_USERNAME hotel
    set_env "$env" DB_PASSWORD "$DB_PASSWORD"
    set_env "$env" EMULATOR_DRIVER plus
    set_env "$env" CLIENT_NITRO_ENABLED true
    set_env "$env" NITRO_CLIENT_PATH "$SITE_URL/client"
    set_env "$env" RCON_HOST 127.0.0.1
    set_env "$env" RCON_PORT 30001
    # http://localhost has no HTTPS, so Atom must not send visitors there or keep its cookies for HTTPS only.
    local https=true
    if is_local; then https=false; fi
    set_env "$env" FORCE_HTTPS "$https"
    set_env "$env" SESSION_SECURE_COOKIE "$https"
    set_env "$env" TRUSTED_PROXIES 127.0.0.1
    if [ "${AIR_READY:-0}" = 1 ]; then set_env "$env" AIR_CLIENT_ENABLED true; fi
    chmod 640 "$env"

    composer install --no-dev --optimize-autoloader
    npm ci --no-audit --no-fund
    local theme_option
    theme_option=$(atom_theme_option)
    php artisan atom:install --emulator=plus ${theme_option:+"$theme_option"} --skip-build --no-interaction
    if ! rust_on; then build_website_themes "$(sql -N plus -e "SELECT value FROM website_settings WHERE \`key\` = 'theme'")"; fi

    if [ "$(sql -N plus -e 'SELECT COUNT(*) FROM website_installation WHERE completed = 1' 2>/dev/null || echo 0)" = 0 ]; then
        repair_admin_password
        local settings
        settings=$(mktemp)
        jq -n --arg name "$HOTEL_NAME" '{hotel_name: $name}' > "$settings"
        ATOM_ADMIN_EMAIL=$ADMIN_EMAIL ATOM_ADMIN_PASSWORD=$ADMIN_PASSWORD \
            php artisan atom:setup --complete --settings="$settings" --admin="$ADMIN_USER" --no-interaction
        rm -f "$settings"
        # Atom seeds a placeholder "Admin" with a random password, and --admin=admin
        # only promotes it, so set the admin's name, email and password explicitly.
        ADMIN_USER=$ADMIN_USER ADMIN_EMAIL=$ADMIN_EMAIL ADMIN_PASSWORD=$ADMIN_PASSWORD php <<'PHP'
<?php
require 'vendor/autoload.php';
$app = require 'bootstrap/app.php';
$app->make(Illuminate\Contracts\Console\Kernel::class)->bootstrap();
$user = App\Models\User::where('username', getenv('ADMIN_USER'))->firstOrFail();
$user->forceFill(['username' => getenv('ADMIN_USER'), 'mail' => getenv('ADMIN_EMAIL'), 'password' => getenv('ADMIN_PASSWORD')])->save();
PHP
    fi
    sql plus <<EOF
UPDATE website_settings SET value = CASE \`key\`
    WHEN 'nitro_path' THEN '$SITE_URL/client'
    WHEN 'rcon_ip' THEN '127.0.0.1'
    WHEN 'rcon_port' THEN '30001'
    WHEN 'badges_path' THEN '$SITE_URL/hotel-files/c_images/album1584'
    WHEN 'furniture_icons_path' THEN '$SITE_URL/hotel-files/c_images/hof_furni/icons'
    ELSE value END
WHERE \`key\` IN ('nitro_path', 'rcon_ip', 'rcon_port', 'badges_path', 'furniture_icons_path');
EOF
    website_avatars
    if rust_on; then
        headless_cms
        build_housekeeping
    fi
    php artisan optimize:clear
    php artisan optimize
    chown -R www-data:www-data storage bootstrap/cache
    website_logo_folder
    chgrp www-data "$env"
    echo "* * * * * www-data cd $cms && php artisan schedule:run > /dev/null 2>&1" > "$CMS_CRON"
    if rust_on; then remove_website_builds; fi
    cd /
    ok "Website installed (admin: $ADMIN_USER)"
}

# ---------------------------------------------------------------- the Rust website
# Atom Nuxt shows the pages and atom-rust answers the API. Atom CMS stays for housekeeping only, on the same database.

unpack_release() { # unpack_release <owner/repo> <version> <tar.gz asset> <dir> <name>: download and unpack a release into a new dir
    local file
    mkdir -p "$4"
    file=$(mktemp -p "$(dirname "$4")")
    fetch_release "$1" "$2" "$3" "$file" || die "Could not download $5 $2. Nothing was changed. Try again later."
    tar xzf "$file" --no-same-owner -C "$4"
    rm -f "$file"
}

stage_atom_rust() { # stage_atom_rust <version> <dir>
    unpack_release "$ATOM_RUST_REPO" "$1" atom-rust-linux-x86_64.tar.gz "$2" atom-rust
    { [ -x "$2/atom-rust" ] && [ -f "$2/.env.example" ]; } || die "The atom-rust $1 download is incomplete. Nothing was changed. Try again later."
}

stage_atom_nuxt() { # stage_atom_nuxt <version> <theme> <dir>
    unpack_release "$ATOM_NUXT_REPO" "$1" "atom-nuxt-$2.tar.gz" "$3" "Atom Nuxt"
    [ -f "$3/.output/server/index.mjs" ] || die "The Atom Nuxt $1 download is incomplete. Nothing was changed. Try again later."
}

atom_rust_env() { # atom_rust_env <atom-rust dir>: its .env, from the release's example, with the hotel's settings and the website's key
    local dir=$1 env=$1/.env cms=$HOTEL_ROOT/cms site https=true line locale logos=$HOTEL_ROOT/cms/public/assets/images/generated-logos
    site=$(site_url)
    if is_local; then https=false; fi
    if [ -f "$env" ]; then
        locale=$(env_value "$env" APP_LOCALE)
    else
        cp "$dir/.env.example" "$env"
        locale=$(env_value "$cms/.env" APP_LOCALE)
    fi
    # Sessions and the cache live in Redis: atom-rust's database sessions do not fit the tables it shares with Atom CMS.
    while IFS= read -r line; do set_env "$env" "${line%%=*}" "${line#*=}"; done <<EOF
APP_NAME=$HOTEL_NAME
APP_ENV=production
APP_DEBUG=false
APP_URL=$site
APP_KEY=$(env_value "$cms/.env" APP_KEY)
APP_LOCALE=${locale:-${HOTEL_LANGUAGE:-en}}
DATABASE_URL=mariadb://hotel:$(jq -rn --arg password "$DB_PASSWORD" '$password | @uri')@127.0.0.1:3306/plus
DB_CONNECTION=mariadb
SERVER_HOST=127.0.0.1
SERVER_PORT=8100
SESSION_DRIVER=redis
CACHE_STORE=redis
REDIS_URL=redis://127.0.0.1:6379
REDIS_DB=0
REDIS_CACHE_DB=1
SESSION_SECURE_COOKIE=$https
TRUSTED_PROXIES=127.0.0.1
ATOM_FRONTEND_URL=$site
ATOM_CORS_ORIGINS=$site
NITRO_CLIENT_PATH=$site/client
RCON_HOST=127.0.0.1
RCON_PORT=30001
AIR_CLIENT_ENABLED=$(env_value "$cms/.env" AIR_CLIENT_ENABLED)
AVATAR_IMAGER_SECRET=$(env_value "$cms/.env" AVATAR_IMAGER_SECRET)
AVATAR_IMAGER_URL=$(env_value "$cms/.env" AVATAR_IMAGER_URL)
GENERATED_LOGO_PATH=$logos
LOG_LEVEL=warning
EOF
    if [ -z "$(env_value "$env" AIR_CLIENT_ENABLED)" ]; then set_env "$env" AIR_CLIENT_ENABLED false; fi
    if [ -z "$(env_value "$env" AVATAR_IMAGER_URL)" ]; then set_env "$env" AVATAR_IMAGER_URL /avatars; fi
    chmod 640 "$env"
    chown root:www-data "$env"
    mkdir -p "$dir/storage/framework/sessions" "$logos"
    chown -R www-data:www-data "$dir/storage"
    chown www-data:www-data "$logos"
}

install_atom_rust() { # install_atom_rust [unpacked release]: the release in place of the installed one with its .env and sessions, then the settings and the database
    local dir=$HOTEL_ROOT/atom-rust new=${1:-}
    install_redis
    if [ -n "$new" ]; then
        if [ -f "$UNIT_DIR/atom-rust.service" ]; then systemctl stop atom-rust; fi
        if [ -f "$dir/.env" ]; then cp -a "$dir/.env" "$new/.env"; fi
        if [ -d "$dir/storage" ]; then mv "$dir/storage" "$new/storage"; fi
        rm -rf "$dir"
        mv "$new" "$dir"
    fi
    atom_rust_env "$dir"
    runuser -u www-data -- env -C "$dir" ./atom-rust migrate --force < /dev/null
}

install_redis() { # Redis keeps the Rust website's sessions and cache; Debian and Ubuntu serve it on 127.0.0.1 only
    if ! systemctl cat redis-server > /dev/null 2>&1; then
        export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l
        apt-get install -o DPkg::Lock::Timeout=300 -y redis-server < /dev/null ||
            { apt-get -o DPkg::Lock::Timeout=300 update < /dev/null && apt-get install -o DPkg::Lock::Timeout=300 -y redis-server < /dev/null; } ||
            die "Could not install Redis, which the Rust website needs. Check the server's internet connection, then run the command again."
    fi
    systemctl enable --now redis-server
}

install_atom_nuxt() { # install_atom_nuxt <unpacked release>
    if [ -f "$UNIT_DIR/atom-nuxt.service" ]; then systemctl stop atom-nuxt; fi
    rm -rf "$HOTEL_ROOT/atom-nuxt"
    mv "$1" "$HOTEL_ROOT/atom-nuxt"
}

wait_for_port() { # wait_for_port <port> <service>: fails, and shows the service's log, when nothing answers within 60 seconds
    for _ in $(seq 1 60); do
        if port_answers "$1"; then return 0; fi
        sleep 1
    done
    journalctl -u "$2" -n 40 --no-pager
    return 1
}

write_atom_units() { # the atom-rust and atom-nuxt services
    local node
    node=$(command -v node) || die "Node.js is missing. Run the installer again to repair the hotel."
    cat > "$UNIT_DIR/atom-rust.service" <<EOF
[Unit]
Description=atom-rust (the website API)
After=network-online.target mariadb.service redis-server.service
Wants=network-online.target redis-server.service

[Service]
User=www-data
WorkingDirectory=$HOTEL_ROOT/atom-rust
ExecStart=$HOTEL_ROOT/atom-rust/atom-rust
Restart=always
RestartSec=5
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=full
ProtectHome=true

[Install]
WantedBy=multi-user.target
EOF
    cat > "$UNIT_DIR/atom-nuxt.service" <<EOF
[Unit]
Description=Atom Nuxt (the website pages)
After=network-online.target atom-rust.service
Wants=network-online.target

[Service]
User=www-data
WorkingDirectory=$HOTEL_ROOT/atom-nuxt
Environment=HOST=127.0.0.1 PORT=3100 NUXT_BACKEND_URL=http://127.0.0.1:8100 NODE_ENV=production
ExecStart=$node .output/server/index.mjs
Restart=always
RestartSec=5
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=full
ProtectHome=true

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
}

check_atom_services() { # both services start and answer on ports that visitors cannot reach, then they stop again
    local service
    write_atom_units
    for service in atom-rust atom-nuxt; do mkdir -p "$UNIT_DIR/$service.service.d"; done
    printf '[Service]\nEnvironment=SERVER_PORT=18100\n' > "$UNIT_DIR/atom-rust.service.d/update-check.conf"
    printf '[Service]\nEnvironment=PORT=13100 NUXT_BACKEND_URL=http://127.0.0.1:18100\n' > "$UNIT_DIR/atom-nuxt.service.d/update-check.conf"
    systemctl daemon-reload
    systemctl restart atom-rust atom-nuxt
    wait_for_port 18100 atom-rust || die "atom-rust didn't start. See: journalctl -u atom-rust -n 100"
    wait_for_port 13100 atom-nuxt || die "Atom Nuxt didn't start. See: journalctl -u atom-nuxt -n 100"
    systemctl stop atom-nuxt atom-rust
    remove_atom_check
}

remove_atom_check() { # the services use their own ports again
    local file found=0
    for file in "$UNIT_DIR"/atom-{rust,nuxt}.service.d/update-check.conf; do
        if [ -f "$file" ]; then rm -f "$file" && rmdir --ignore-fail-on-non-empty "${file%/*}" && found=1 || return 1; fi
    done
    if [ "$found" = 1 ]; then systemctl daemon-reload; fi
}

start_atom_services() { # both services, started and answering on their ports
    write_atom_units
    remove_atom_check
    systemctl enable atom-rust atom-nuxt
    systemctl restart atom-rust atom-nuxt
    wait_for_port 8100 atom-rust || die "atom-rust didn't start. See: journalctl -u atom-rust -n 100"
    wait_for_port 3100 atom-nuxt || die "Atom Nuxt didn't start. See: journalctl -u atom-nuxt -n 100"
}

install_rust_website() { # a new install, or a rerun that keeps the installed releases
    step "Installing the Rust website (Atom Nuxt and atom-rust)"
    local new=''
    if [ ! -x "$HOTEL_ROOT/atom-rust/atom-rust" ]; then
        ATOM_RUST=$(release_version "$ATOM_RUST_REPO" '') || die "Could not find the latest atom-rust release. Check the server's internet connection."
        new=$HOTEL_ROOT/atom-rust.new
        rm -rf "$new"
        stage_atom_rust "$ATOM_RUST" "$new"
    fi
    install_atom_rust ${new:+"$new"}
    save_versions
    if [ ! -f "$HOTEL_ROOT/atom-nuxt/.output/server/index.mjs" ]; then
        ATOM_NUXT=$(release_version "$ATOM_NUXT_REPO" '') || die "Could not find the latest Atom Nuxt release. Check the server's internet connection."
        rm -rf "$HOTEL_ROOT/atom-nuxt.new"
        stage_atom_nuxt "$ATOM_NUXT" "${HOTEL_THEME:-dusk}" "$HOTEL_ROOT/atom-nuxt.new"
        install_atom_nuxt "$HOTEL_ROOT/atom-nuxt.new"
        save_versions
    fi
    start_atom_services
    ok "The website runs on Atom Nuxt $ATOM_NUXT and atom-rust $ATOM_RUST (services atom-nuxt and atom-rust)"
    get_website_source
}

# The owner's copy to change: cloned once, then later runs and updates never touch it.
get_website_source() { # the source code of atom-rust and Atom Nuxt at the installed releases, in $HOTEL_ROOT/source
    local root=$HOTEL_ROOT/source name repo version dir owner
    owner=$(sudo_user)
    mkdir -p "$root"
    for name in atom-rust atom-nuxt; do
        dir=$root/$name
        if [ -d "$dir/.git" ]; then continue; fi
        if [ "$name" = atom-rust ]; then repo=$ATOM_RUST_REPO version=${ATOM_RUST:-}; else repo=$ATOM_NUXT_REPO version=${ATOM_NUXT:-}; fi
        rm -rf "$dir.new"
        if git clone -q ${version:+--branch "$version"} "https://github.com/$repo.git" "$dir.new" && mv "$dir.new" "$dir"; then
            if [ -n "$owner" ]; then chown "$owner:" "$root" && chown -R "$owner:" "$dir"; fi
            continue
        fi
        rm -rf "$dir.new"
        say "      ${yellow}Could not download the $name source code. Get it later with: git clone ${version:+--branch $version }https://github.com/$repo.git $dir${reset}"
    done
    if [ -d "$root/atom-rust/.git" ] && [ -d "$root/atom-nuxt/.git" ]; then ok "Your copy of the source code is in $root. How to build and use it: see \"Change the Rust website\" in the installer README"; fi
}

cloudflare_ranges() { # Cloudflare's published address ranges, one per line; fails unless both lists download and parse
    local list
    for list in ips-v4 ips-v6; do
        curl -fsS --max-time 20 "https://www.cloudflare.com/$list" | python3 -I -c '
import ipaddress, sys
version = int(sys.argv[1])
try:
    ranges = [ipaddress.ip_network(line.strip()) for line in sys.stdin if line.strip()]
except ValueError as error:
    sys.exit(error)
if not ranges or any(r.version != version for r in ranges):
    sys.exit("not a list of IPv%d ranges" % version)
# The same form ufw writes, so the old rules can be told apart from the new ones.
for r in ranges:
    print(r.network_address if r.prefixlen == r.max_prefixlen else r)
' "${list#ips-v}" || return 1
    done
}

real_ip_conf() { # real_ip_conf <ranges> [unchecked]: nginx settings for visitors that come through Cloudflare
    local range others=0 note="The hotel answers only Cloudflare and this server, so nobody can go around Cloudflare."
    # A list that was not downloaded and checked may be out of date, so it blocks nobody.
    if [ "${2:-}" = unchecked ]; then
        others=1
        note="This list was not checked, so the hotel answers every address until plusemu-cloudflare-ips runs."
    fi
    echo "# Cloudflare edge ranges: log and rate-limit the visitor's address, not Cloudflare's."
    for range in $1; do echo "set_real_ip_from $range;"; done
    echo "real_ip_header CF-Connecting-IP;"
    echo ""
    echo "# $note"
    echo "geo \$realip_remote_addr \$plusemu_from_cloudflare {"
    echo "    default $others;"
    echo "    127.0.0.0/8 1;"
    echo "    ::1 1;"
    for range in $1; do echo "    $range 1;"; done
    echo "}"
}

allow_https_from() { # allow_https_from <ranges>: HTTPS only from these ranges, replacing the previous ones
    local ipv6=no range rule added open pattern="^ufw allow from ([^ ]+) to any port 443 proto tcp comment '$CLOUDFLARE_TAG'\$"
    local -A wanted=()
    # With IPv6 off, ufw neither lists nor accepts IPv6 rules.
    if grep -qsx 'IPV6=yes' "$UFW_DEFAULTS"; then ipv6=yes; fi
    for range in $1; do
        if [[ $range == *:* && $ipv6 != yes ]]; then continue; fi
        wanted[$range]=1
        ufw allow proto tcp from "$range" to any port 443 comment "$CLOUDFLARE_TAG" > /dev/null
    done
    # The new rules are in before the old ones go, so HTTPS never closes. Other rules, such as fail2ban's bans, stay.
    added=$(ufw show added)
    while read -r rule; do
        if [[ $rule =~ $pattern ]]; then
            range=${BASH_REMATCH[1]}
            if [[ -z ${wanted[$range]:-} && ($range != *:* || $ipv6 == yes) ]]; then
                ufw delete allow proto tcp from "$range" to any port 443 comment "$CLOUDFLARE_TAG" > /dev/null
            fi
        elif [ "$rule" = 'ufw allow 443/tcp' ]; then
            ufw delete allow 443/tcp > /dev/null
        fi
    done <<< "$added"
    open=$(ufw show added | grep -E "^ufw allow (443|https|'Nginx (Full|HTTPS)')(/tcp)?( comment .*)?\$" || true)
    while read -r rule; do
        if [ -n "$rule" ]; then
            cloudflare_warn "Another firewall rule still lets every address reach HTTPS. Remove it with: sudo ${rule/ufw /ufw delete }"
        fi
    done <<< "$open"
}

cloudflare_warn() { if [ -t 1 ]; then printf '\e[33m%s\e[0m\n' "$*"; else printf '%s\n' "$*"; fi; }

# The plusemu-cloudflare-ips command. Without fresh, valid lists it changes nothing, so the hotel stays reachable.
refresh_cloudflare() {
    local ranges conf previous
    if ! ranges=$(cloudflare_ranges); then
        cloudflare_warn "$(date) Could not download Cloudflare's address ranges. The firewall and nginx were left as they are."
        return 1
    fi
    allow_https_from "$ranges"
    conf=$(real_ip_conf "$ranges")
    previous=$(cat "$REAL_IP_CONF" 2> /dev/null || true)
    if [ "$previous" != "$conf" ]; then
        printf '%s\n' "$conf" > "$REAL_IP_CONF"
        if ! nginx -t; then
            if [ -n "$previous" ]; then printf '%s\n' "$previous" > "$REAL_IP_CONF"; else rm -f "$REAL_IP_CONF"; fi
            cloudflare_warn "$(date) nginx did not accept the new Cloudflare ranges, so nginx keeps the previous ones."
            return 1
        fi
        systemctl try-reload-or-restart nginx
    fi
    if [ -d "$(dirname "$CROWDSEC_WHITELIST")" ] && crowdsec_whitelist; then
        systemctl reload crowdsec || cloudflare_warn "$(date) CrowdSec did not reload; it reads the new Cloudflare ranges when it restarts."
    fi
    echo "$(date) HTTPS is accepted only from Cloudflare's $(wc -l <<< "$ranges") address ranges."
}

install_cloudflare_command() {
    mkdir -p "$(dirname "$CLOUDFLARE_COMMAND")" "$(dirname "$CLOUDFLARE_CRON")"
    {
        echo '#!/usr/bin/env bash'
        echo '# Installed by the PlusEMU installer. Cron runs it every Sunday at 03:00; run it by hand with: sudo plusemu-cloudflare-ips'
        echo 'set -Eeuo pipefail'
        echo 'PATH=$PATH:/usr/local/sbin:/usr/sbin:/sbin'
        declare -p REAL_IP_CONF CLOUDFLARE_TAG UFW_DEFAULTS CROWDSEC_WHITELIST
        declare -f cloudflare_ranges real_ip_conf allow_https_from cloudflare_warn crowdsec_whitelist refresh_cloudflare
        echo 'refresh_cloudflare'
    } > "$CLOUDFLARE_COMMAND"
    chmod 700 "$CLOUDFLARE_COMMAND"
    echo "0 3 * * 0 root $CLOUDFLARE_COMMAND >> $CLOUDFLARE_LOG 2>&1" > "$CLOUDFLARE_CRON"
}

cloudflare_real_ip() {
    local ranges
    if ranges=$(cloudflare_ranges); then
        real_ip_conf "$ranges" > "$REAL_IP_CONF"
    elif ! grep -qs plusemu_from_cloudflare "$REAL_IP_CONF"; then
        # Cloudflare's ranges when this installer was written; plusemu-cloudflare-ips replaces them.
        real_ip_conf "173.245.48.0/20 103.21.244.0/22 103.22.200.0/22 103.31.4.0/22 141.101.64.0/18 108.162.192.0/18
190.93.240.0/20 188.114.96.0/20 197.234.240.0/22 198.41.128.0/17 162.158.0.0/15 104.16.0.0/13 104.24.0.0/14
172.64.0.0/13 131.0.72.0/22 2400:cb00::/32 2606:4700::/32 2803:f800::/32 2405:b500::/32 2405:8100::/32
2a06:98c0::/29 2c0f:f248::/32" unchecked > "$REAL_IP_CONF"
    fi
}

request_limits() {
    cat > "$NGINX_DIR/conf.d/plusemu-limits.conf" <<'EOF'
# Per-visitor limits. The visitor's address comes from cloudflare-real-ip.conf.
# Only POSTs to the login forms count, so opening the pages is never limited.
# The game client and hotel files have no limits: the client loads hundreds of them at once.
map $request_method $plusemu_login_key {
    POST $binary_remote_addr;
    default "";
}
limit_req_zone $plusemu_login_key zone=plusemu_login:10m rate=5r/m;
limit_req_zone $binary_remote_addr zone=plusemu_housekeeping:10m rate=30r/m;
limit_req_zone $binary_remote_addr zone=plusemu_avatars:10m rate=20r/s;
limit_conn_zone $binary_remote_addr zone=plusemu_conn:10m;
limit_conn_zone $binary_remote_addr zone=plusemu_ws:10m;
limit_req_status 429;
limit_conn_status 429;
EOF
}

camera_locations() { # the nginx block that serves camera photos and room thumbnails
    cat <<EOF
    # Camera photos and room thumbnails, written by the emulator.
    location ~ "^/camera/(?:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}(?:_small)?|thumbnail/[0-9]+)\.png\$" {
        root $HOTEL_ROOT;
        limit_except GET HEAD { deny all; }
        add_header X-Content-Type-Options nosniff always;
        add_header Cache-Control no-cache;
        try_files \$uri =404;
    }
    location /camera/ { return 404; }
EOF
}

add_camera_route() { # adds the camera block to a site written by an older installer; keeps the owner's own changes
    local site=$NGINX_DIR/sites-available/hotel.conf block previous
    [ -f "$site" ] || return 1
    if grep -q '^    location /camera/ ' "$site"; then return 0; fi
    block=$(camera_locations)
    previous=$(cat "$site")
    BLOCK=$block awk '
        !done && ($0 == "    # Furniture, clothes, badges and texts." || $0 ~ /^    location \/hotel-files\/ \{/) { print ENVIRON["BLOCK"]; print ""; done = 1 }
        { print }
        END { exit !done }' <<< "$previous" > "$site" || { printf '%s\n' "$previous" > "$site"; return 1; }
    if ! nginx -t; then
        printf '%s\n' "$previous" > "$site"
        return 1
    fi
    systemctl reload nginx
}

# Browsers check these client files on each load, so a changed setting, plugin or theme reaches players on their next load.
CLIENT_FRESH_RULE='        location ~ ^/client/(index\.html|configuration/|plugins/|themes/) { expires -1; }'

add_client_fresh_rule() { # gives a site written by an older installer the rule above; keeps the owner's own changes
    local site=$NGINX_DIR/sites-available/hotel.conf previous
    local old='        location ~ ^/client/(index\.html|configuration/) { expires -1; }'
    [ -f "$site" ] || return 0
    if grep -qxF -- "$CLIENT_FRESH_RULE" "$site"; then return 0; fi
    grep -qxF -- "$old" "$site" || return 3
    previous=$(cat "$site")
    OLD=$old NEW=$CLIENT_FRESH_RULE awk '$0 == ENVIRON["OLD"] { $0 = ENVIRON["NEW"] } { print }' <<< "$previous" > "$site"
    if ! nginx -t; then
        printf '%s\n' "$previous" > "$site"
        return 1
    fi
    systemctl reload nginx
}

website_cache_locations() { # website_cache_locations <connection limit>: browser caching for the PHP website's own files
    cat <<EOF
    # Built website files get a new name when they change, so browsers keep them for a year.
    location /build/ {
        $1
        expires 1y;
        try_files \$uri /index.php?\$query_string;
    }
    # Website images and fonts. The website writes some, such as its logo, again under the same name.
    location /assets/ {
        $1
        expires 1d;
        try_files \$uri /index.php?\$query_string;
    }
EOF
}

add_website_cache_rule() { # gives the PHP website of a site from an older installer the rules above; skips a Rust website and a site changed by hand
    local site=$NGINX_DIR/sites-available/hotel.conf previous login_limits housekeeping_limits conn_limit
    [ -f "$site" ] || return 0
    if grep -qxF -- '    location /build/ {' "$site" || grep -qxF -- "$RUST_WEBSITE_MARK" "$site"; then return 0; fi
    # The switch to the Rust website replaces the PHP part from its housekeeping block on, so the rules must come after it.
    grep -qxF -- '    location /housekeeping {' "$site" || return 0
    [ "$(grep -cxF -- '    location / {' "$site")" = 1 ] || return 0
    site_limits
    if ! grep -qF -- 'limit_conn plusemu_conn' "$site"; then conn_limit=''; fi
    previous=$(cat "$site")
    BLOCK=$(website_cache_locations "$conn_limit") awk '$0 == "    location / {" { print ENVIRON["BLOCK"]; print "" } { print }' <<< "$previous" > "$site"
    if ! nginx -t; then
        printf '%s\n' "$previous" > "$site"
        return 1
    fi
    systemctl reload nginx
}

avatar_locations() { # the nginx block that serves avatar images
    local limit='limit_req zone=plusemu_avatars burst=200 nodelay;'
    if is_local; then limit=''; fi
    cat <<EOF
    # Avatar images. nginx serves a stored image itself and asks the camera service only for a missing one.
    location /avatars/ {
        root $HOTEL_ROOT;
        limit_except GET HEAD { deny all; }
        # Other websites cannot show these images on their pages.
        valid_referers none server_names;
        if (\$invalid_referer) { return 403; }
        add_header X-Content-Type-Options nosniff always;
        add_header Cross-Origin-Resource-Policy same-site always;
        add_header Cache-Control "public, max-age=31536000, immutable";
        try_files \$uri @avatar;
    }
    location @avatar {
        $limit
        proxy_pass http://127.0.0.1:3921;
        proxy_read_timeout 30s;
        proxy_intercept_errors on;
        error_page 404 429 500 502 503 504 = @avatar_missing;
        add_header X-Content-Type-Options nosniff always;
        add_header Cross-Origin-Resource-Policy same-site always;
    }
    # An image that cannot be drawn right now is empty, and browsers ask for it again next time.
    location @avatar_missing {
        add_header Cache-Control no-store always;
        empty_gif;
    }
EOF
}

add_avatar_route() { # adds the avatar block to a site written by an older installer; keeps the owner's own changes
    local site=$NGINX_DIR/sites-available/hotel.conf block previous
    [ -f "$site" ] || return 1
    if grep -q '^    location /avatars/ ' "$site"; then return 0; fi
    if ! is_local; then request_limits; fi
    block=$(avatar_locations)
    previous=$(cat "$site")
    BLOCK=$block awk '
        !done && ($0 == "    # Furniture, clothes, badges and texts." || $0 ~ /^    location \/hotel-files\/ \{/) { print ENVIRON["BLOCK"]; print ""; done = 1 }
        { print }
        END { exit !done }' <<< "$previous" > "$site" || { printf '%s\n' "$previous" > "$site"; return 1; }
    if ! nginx -t; then
        printf '%s\n' "$previous" > "$site"
        return 1
    fi
    systemctl reload nginx
}

air_locations() { # the nginx blocks that pass the AIR client's launcher and game data requests to the emulator
    local proto=https
    if is_local; then proto=http; fi
    cat <<EOF
    # AIR client: launcher settings, login tickets and game data, answered by the emulator.
    location = /api/client/air.json {
        limit_except GET HEAD { deny all; }
        proxy_pass http://127.0.0.1:8080;
        proxy_set_header Host \$host;
        proxy_set_header X-Forwarded-Proto $proto;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
    }
    location ~ ^/api/client/(air-ticket|air-launcher-token)\$ {
        client_max_body_size 4k;
        proxy_pass http://127.0.0.1:8080;
        proxy_set_header Host \$host;
        proxy_set_header X-Forwarded-Proto $proto;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
    }
    location = /gamedata/hashes {
        limit_except GET HEAD { deny all; }
        proxy_pass http://127.0.0.1:8080;
        proxy_set_header Host \$host;
        proxy_set_header X-Forwarded-Proto $proto;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
    }
    location ~ ^/gamedata/(external_flash_texts|external_variables|furnidata_xml|productdata)/[^/]+\$ {
        limit_except GET HEAD { deny all; }
        proxy_pass http://127.0.0.1:8080;
        proxy_set_header Host \$host;
        proxy_set_header X-Forwarded-Proto $proto;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
    }
EOF
}

add_air_route() { # adds the stock AIR client blocks to a site written by an older installer, or puts them in place of the old ones
    # An old AIR block starts with the same line as the stock one and ends where its braces close. Changes inside it are replaced.
    # The count does not read quotes, escapes or a # inside a value. A block with them, or any other unclear block, leaves the site as it is and returns 3.
    local site=$NGINX_DIR/sites-available/hotel.conf block previous updated
    [ -f "$site" ] || return 1
    block=$(air_locations)
    previous=$(cat "$site")
    updated=$(BLOCK=$block awk '
        function braces(line) { sub(/#.*/, "", line); return gsub(/\{/, "", line) - gsub(/\}/, "", line) }
        BEGIN { n = split(ENVIRON["BLOCK"], lines, "\n"); for (i = 1; i <= n; i++) if (lines[i] ~ /^    (# AIR client:|location )/) air[lines[i]] = 1 }
        ($0 in air) && seen[$0]++ { unclear = 1; exit }
        skip {
            code = $0; sub(/#.*/, "", code)
            depth += braces(code)
            if ($0 ~ /[^ \t]#/ || code ~ /["\047\\]/ || depth < 0 || (depth > 0 && $0 ~ /^    [^ ]/) || (depth == 0 && $0 !~ /^[ \t]*\}[ \t]*(#.*)?$/)) { unclear = 1; exit }
            skip = depth > 0
            next
        }
        $0 in air { if (!done) { print ENVIRON["BLOCK"]; done = 1 }; depth = braces($0); skip = depth > 0; next }
        !done && ($0 == "    # Furniture, clothes, badges and texts." || $0 ~ /^    location \/hotel-files\/ \{/) { print ENVIRON["BLOCK"]; print ""; done = 1 }
        { print }
        END { exit (unclear || skip ? 3 : !done) }' <<< "$previous") || return
    if [ "$updated" = "$previous" ]; then return 0; fi
    printf '%s\n' "$updated" > "$site"
    if ! nginx -t; then
        printf '%s\n' "$previous" > "$site"
        return 1
    fi
    systemctl reload nginx
}

ws_location() { # the nginx block that hands the game connection to the emulator
    local limit='limit_conn plusemu_ws 20;'
    if is_local; then limit=''; fi
    cat <<EOF
    location = $WS_PATH {
        if (\$http_origin != "$SITE_URL") { return 403; }
        $limit
        proxy_pass http://127.0.0.1:2096;
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host \$host;
        # The emulator sees nginx as the peer, so it reads the visitor's address from these headers.
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_read_timeout 1d;
        proxy_send_timeout 1d;
    }
EOF
}

site_limits() { # sets the caller's login_limits, housekeeping_limits and conn_limit; a PC has none, because every local visitor is 127.0.0.1
    login_limits="limit_req zone=plusemu_login burst=5 nodelay;
        limit_conn plusemu_conn 50;" housekeeping_limits="limit_req zone=plusemu_housekeeping burst=20 nodelay;
        limit_conn plusemu_conn 50;" conn_limit='limit_conn plusemu_conn 50;'
    if is_local; then login_limits='' housekeeping_limits='' conn_limit=''; fi
}

atom_upstreams() {
    cat > "$NGINX_DIR/conf.d/plusemu-atom.conf" <<'EOF'
# The Rust website's programs, written by the PlusEMU installer.
upstream atom_rust {
    server 127.0.0.1:8100;
    keepalive 16;
}
upstream atom_nuxt {
    server 127.0.0.1:3100;
    keepalive 16;
}
EOF
}

RUST_WEBSITE_MARK='    # The website: Atom Nuxt pages, the atom-rust API, and Atom CMS for housekeeping only.'

rust_website_locations() { # the website part of the hotel's site for the Rust website; the hotel's own routes come before it
    local login_limits housekeeping_limits conn_limit proto=https https=on nuxt=$HOTEL_ROOT/atom-nuxt/.output/public path proxy
    site_limits
    if is_local; then proto=http https=off; fi
    proxy="proxy_http_version 1.1;
        proxy_set_header Connection \"\";
        proxy_set_header Host \$host;
        proxy_set_header X-Forwarded-Proto $proto;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;"
    printf '%s\n' "$RUST_WEBSITE_MARK"
    for path in storage build-housekeeping css/filament js/filament fonts/filament vendor; do
        printf "    location /%s/ { %stry_files \$uri =404; }\n" "$path" "${conn_limit:+$conn_limit }"
    done
    # Atom Nuxt ships images under /assets/ too, so a file Atom CMS does not have comes from Nuxt's folder.
    printf "    location /assets/ { %stry_files \$uri @nuxt_assets; }\n" "${conn_limit:+$conn_limit }"
    printf "    location @nuxt_assets { root %s; try_files \$uri =404; }\n" "$nuxt"
    cat <<EOF

    location /housekeeping {
        $housekeeping_limits
        try_files \$uri \$uri/ /index.php?\$query_string;
    }
    location ~ ^/livewire(-[a-z0-9]+)?/ {
        $conn_limit
        try_files \$uri /index.php?\$query_string;
    }
    location = /index.php {
        internal;
        fastcgi_pass unix:/run/php/php$PHP-fpm.sock;
        fastcgi_param SCRIPT_FILENAME \$realpath_root\$fastcgi_script_name;
        fastcgi_param HTTPS $https;
        include fastcgi_params;
        fastcgi_hide_header X-Powered-By;
    }

    location /api/ {
        $conn_limit
        proxy_pass http://atom_rust;
        $proxy
    }
    location ~ ^/install(/|\$) {
        $conn_limit
        proxy_pass http://atom_rust;
        $proxy
    }

    location /_nuxt/ {
        alias $nuxt/_nuxt/;
        add_header X-Content-Type-Options nosniff always;
        add_header Cache-Control "public, max-age=31536000, immutable";
    }
    location ~ ^/(login|register|forgot-password|reset-password/[^/]+|two-factor-challenge)\$ {
        $login_limits
        root $nuxt;
        try_files \$uri @nuxt;
    }
    location / {
        $conn_limit
        root $nuxt;
        try_files \$uri @nuxt;
    }
    location @nuxt {
        proxy_pass http://atom_nuxt;
        $proxy
    }
EOF
}

use_rust_website() { # puts the Rust website part in place of the PHP one in the hotel's site; status 3 when the site was changed by hand
    local site=$NGINX_DIR/sites-available/hotel.conf upstreams=$NGINX_DIR/conf.d/plusemu-atom.conf block previous updated had_upstreams=0
    [ -f "$site" ] || return 1
    if grep -qxF -- "$RUST_WEBSITE_MARK" "$site"; then return 0; fi
    if ! is_local; then request_limits; fi
    block=$(rust_website_locations)
    previous=$(cat "$site")
    # The PHP part runs from its first website block to the hidden-files rule; sites from the first installers start at "location / {".
    updated=$(BLOCK=$block awk '
        !done && !skip && ($0 == "    # Atom CMS sign-in, registration and password reset forms." || $0 == "    location /housekeeping {" || $0 == "    location / {") { print ENVIRON["BLOCK"]; print ""; skip = 1; next }
        skip && $0 == "    location ~ /\\.(?!well-known) { deny all; }" { skip = 0; done = 1 }
        skip { next }
        { print }
        END { exit !done }' <<< "$previous") || return 3
    if [ -f "$upstreams" ]; then had_upstreams=1; fi
    atom_upstreams
    printf '%s\n' "$updated" > "$site"
    if ! nginx -t; then
        printf '%s\n' "$previous" > "$site"
        if [ "$had_upstreams" = 0 ]; then rm -f "$upstreams"; fi
        return 1
    fi
    systemctl reload nginx
}

# nginx's own welcome page answers on every address. A default site the owner changed is theirs, so it stays.
remove_nginx_welcome() {
    local enabled=$NGINX_DIR/sites-enabled/default stock
    stock=$(dpkg-query -W -f='${Conffiles}\n' nginx-common nginx 2> /dev/null | awk '$1 == "/etc/nginx/sites-available/default" {print $2; exit}' || true)
    if [ -n "$stock" ] && [ "$(md5sum < "$enabled" 2> /dev/null | cut -d' ' -f1)" = "$stock" ]; then rm -f "$enabled"; fi
}

configure_web() {
    local ssl=$SSL_DIR php_sock=/run/php/php$PHP-fpm.sock
    if is_local; then
        step "Configuring nginx for http://localhost"
    else
        step "Configuring nginx, HTTPS and the firewall"
        mkdir -p "$ssl"
        if [ ! -f "$ssl/cert.pem" ]; then
                openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -keyout "$ssl/key.pem" -out "$ssl/cert.pem" \
                -subj "/CN=$DOMAIN" -addext "subjectAltName=DNS:$DOMAIN,DNS:*.$DOMAIN" 2> /dev/null
            chmod 600 "$ssl/key.pem"
        fi
        cloudflare_real_ip
        request_limits
    fi
    # Added to nginx's own list; .hab and .nitro already fall back to application/octet-stream.
    echo 'types { application/json jsonc; }' > "$NGINX_DIR/conf.d/hotel-mime.conf"

    # nginx 1.25.1 replaced "listen ... http2" with the http2 directive.
    local ssl_listen="listen 443 ssl http2;
    listen [::]:443 ssl http2;"
    if printf '%s\n' 1.25.1 "$(nginx -v 2>&1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+')" | sort -V -C; then
        ssl_listen="listen 443 ssl;
    listen [::]:443 ssl;
    http2 on;"
    fi

    # Slow clients that hold connections open without sending a request are dropped.
    local timeouts="client_header_timeout 10s;
    client_body_timeout 10s;
    keepalive_timeout 20s;"
    local listen="listen 80;
    listen [::]:80;
    $ssl_listen" certificate="ssl_certificate $ssl/cert.pem;
    ssl_certificate_key $ssl/key.pem;"
    # The hotel's own names answer only Cloudflare and this server (see cloudflare-real-ip.conf).
    local cloudflare_only='if ($plusemu_from_cloudflare = 0) { return 444; }'
    local hsts='add_header Strict-Transport-Security "max-age=31536000" always;'
    local login_limits housekeeping_limits conn_limit https=on guide='' public_servers
    site_limits
    if is_local; then
        # Only this PC: browsers try ::1 for localhost before 127.0.0.1.
        listen="listen 127.0.0.1:80 default_server;
    listen [::1]:80 default_server;"
        # HSTS on localhost would send the browser to https:// for every other project on this PC.
        certificate='' cloudflare_only='' hsts='' https=off
        guide="location ^~ /$GUIDE_TOKEN/ { alias $HOTEL_ROOT/setup-guide/; index index.html; }"
        public_servers=''
    else
        public_servers=$(cat <<EOF
# Requests by IP address get nothing, except the setup guide at its private address.
server {
    listen 80 default_server;
    listen [::]:80 default_server;
    server_name _;
    $timeouts
    location /$GUIDE_TOKEN/ { alias $HOTEL_ROOT/setup-guide/; index index.html; }
    location / { return 444; }
}

server {
    listen 443 ssl default_server;
    listen [::]:443 ssl default_server;
    server_name _;
    $certificate
    $timeouts
    return 444;
}

server {
    $listen
    server_name www.$DOMAIN;
    $certificate
    $timeouts
    $cloudflare_only
    return 301 https://$DOMAIN\$request_uri;
}
EOF
)
    fi

    local air=''
    if [ "${AIR_READY:-0}" = 1 ]; then air=$(air_locations); fi

    local website
    if rust_on; then
        atom_upstreams
        website=$(rust_website_locations)
    else
        website=$(cat <<EOF
    # Atom CMS sign-in, registration and password reset forms.
    location ~ ^/(login|register|forgot-password|reset-password/[^/]+|two-factor-challenge)\$ {
        $login_limits
        try_files \$uri /index.php?\$query_string;
    }

    location /housekeeping {
        $housekeeping_limits
        try_files \$uri \$uri/ /index.php?\$query_string;
    }

$(website_cache_locations "$conn_limit")

    location / {
        $conn_limit
        try_files \$uri \$uri/ /index.php?\$query_string;
    }

    location ~ \.php\$ {
        $conn_limit
        fastcgi_pass unix:$php_sock;
        fastcgi_param SCRIPT_FILENAME \$realpath_root\$fastcgi_script_name;
        fastcgi_param HTTPS $https;
        include fastcgi_params;
        fastcgi_hide_header X-Powered-By;
    }
EOF
)
    fi

    local ws_main="" ws_server=""
    if [ "$WS_HOST" = "$DOMAIN" ]; then
        ws_main=$(ws_location)
    else
        ws_server=$(cat <<EOF

server {
    $listen
    server_name $WS_HOST;
    $certificate
    $timeouts
    $cloudflare_only
$(ws_location)
    location / { return 404; }
}
EOF
)
    fi

    cat > "$NGINX_DIR/sites-available/hotel.conf" <<EOF
# Generated by the PlusEMU installer. Re-running the installer rewrites this file.

$public_servers

server {
    $listen
    server_name $DOMAIN;
    $certificate

    root $HOTEL_ROOT/cms/public;
    index index.php;
    charset utf-8;
    client_max_body_size 20m;
    server_tokens off;
    $timeouts
    $cloudflare_only
    $guide

    add_header X-Content-Type-Options nosniff always;
    add_header Referrer-Policy strict-origin-when-cross-origin always;
    $hsts
    add_header Permissions-Policy "camera=(), microphone=(), geolocation=(), usb=()" always;

    gzip on;
    gzip_types text/plain text/css application/json application/javascript text/javascript image/svg+xml application/wasm;

$ws_main

    # The game client (Volt). Hashed bundles never change; config, plugins and themes are re-read every load.
    location /client/ {
        alias $HOTEL_ROOT/client/;
        index index.html;
        location ~ ^/client/(src/)?assets/ { expires max; }
$CLIENT_FRESH_RULE
    }
    location = /client { return 301 /client/; }
    location = /ads.txt { alias $HOTEL_ROOT/client/ads.txt; }

    # Answered by the emulator: FurnitureData.json built from the furniture table, and badge rarity.
    location = /api/gamedata/furnidata { proxy_pass http://127.0.0.1:8080; }
    location = /api/badges/leaderboard { proxy_pass http://127.0.0.1:8080; }

$(camera_locations)
$air

$(avatar_locations)

    # Furniture, clothes, badges and texts.
    location /hotel-files/ {
        alias $HOTEL_ROOT/hotel-files/;
        expires 7d;
    }

$website

    location ~ /\.(?!well-known) { deny all; }
}
$ws_server
EOF
    if is_local; then
        remove_nginx_welcome
        local others
        others=$(find "$NGINX_DIR/sites-enabled" -mindepth 1 -maxdepth 1 ! -name hotel.conf -printf '%f ' 2> /dev/null || true)
        if [ -n "$others" ]; then
            say "      ${yellow}nginx also serves these sites: ${others% }. Those that listen on port 80 for every address no longer answer on localhost, because the hotel takes 127.0.0.1 and ::1.${reset}"
        fi
    else
        rm -f "$NGINX_DIR/sites-enabled/default"
    fi
    ln -sf "$NGINX_DIR/sites-available/hotel.conf" "$NGINX_DIR/sites-enabled/hotel.conf"
    nginx -t
    systemctl enable --now "php$PHP-fpm" nginx
    systemctl reload nginx
    ok "nginx serves $SITE_URL"
    if ! is_local; then
        configure_firewall
        configure_remote_database
    fi
}

# HTTP stays open to everyone for the setup guide and the redirects. HTTPS only takes Cloudflare's addresses,
# so nobody can go around Cloudflare to reach the hotel.
configure_firewall() {
    local port ports
    ports=$( (sshd -T 2>/dev/null || true) | awk '/^port / {print $2}')
    for port in 22 $ports; do ufw allow "$port/tcp"; done
    ufw allow 80/tcp
    # HTTPS is open to everyone until plusemu-cloudflare-ips has limited it to Cloudflare.
    if ! ufw show added | grep -qF "comment '$CLOUDFLARE_TAG'"; then ufw allow 443/tcp; fi
    if [ "${AIR_READY:-0}" = 1 ]; then air_firewall; fi
    ufw --force enable
    if [ "${AIR_READY:-0}" = 1 ]; then
        ok "Firewall on: only SSH, HTTP, HTTPS and the AIR client's game port $AIR_PORT are open (the database stays private)"
    else
        ok "Firewall on: only SSH, HTTP and HTTPS are open (the database and emulator stay private)"
    fi
    install_cloudflare_command
    # The health check reads the result from the log.
    if "$CLOUDFLARE_COMMAND" 2>&1 | tee -a "$CLOUDFLARE_LOG"; then
        ok "HTTPS is accepted only from Cloudflare's addresses, refreshed every Sunday at 03:00"
    elif ufw show added | grep -qF "comment '$CLOUDFLARE_TAG'"; then
        say "      ${yellow}Could not refresh Cloudflare's addresses; HTTPS keeps the previous ones. Try again later: sudo plusemu-cloudflare-ips${reset}"
    else
        say "      ${yellow}Could not download Cloudflare's addresses, so HTTPS stays open to every address. Try again later: sudo plusemu-cloudflare-ips${reset}"
    fi
}

# MariaDB listens on every address only while remote access is on. The firewall and the accounts let in only the saved addresses.
configure_remote_database() {
    local entry rule host conf='' pattern="^ufw allow from ([^ ]+) to any port 3306 proto tcp comment '$DATABASE_TAG'\$"
    local -A allowed=() accounts=()
    local addresses=${REMOTE_DATABASE:-}
    for entry in ${addresses//,/ }; do
        allowed[$entry]=1
        accounts[$(mariadb_host "$entry")]=1
        ufw allow proto tcp from "$entry" to any port 3306 comment "$DATABASE_TAG" > /dev/null
    done
    while read -r rule; do
        if [[ $rule =~ $pattern && -z ${allowed[${BASH_REMATCH[1]}]:-} ]]; then
            ufw delete allow proto tcp from "${BASH_REMATCH[1]}" to any port 3306 comment "$DATABASE_TAG" > /dev/null
        fi
    done <<< "$(ufw show added)"
    # Only accounts in the installer's address form are its own; others, such as 'hotel'@'%', belong to the owner.
    while read -r host; do
        if [[ $host =~ ^[0-9./]+$ && -z ${accounts[$host]:-} ]]; then sql <<< "DROP USER IF EXISTS 'hotel'@'$host';"; fi
    done <<< "$(sql -N -e "SELECT Host FROM mysql.user WHERE User = 'hotel' AND Host <> 'localhost'")"
    for host in "${!accounts[@]}"; do
        sql <<EOF
CREATE USER IF NOT EXISTS 'hotel'@'$host' IDENTIFIED BY '$DB_PASSWORD';
ALTER USER 'hotel'@'$host' IDENTIFIED BY '$DB_PASSWORD';
GRANT ALL PRIVILEGES ON plus.* TO 'hotel'@'$host';
EOF
    done
    if [ -n "$addresses" ]; then conf=$'[mysqld]\nbind-address = 0.0.0.0'; fi
    if [ "$conf" != "$(cat "$MARIADB_REMOTE_CONF" 2> /dev/null)" ]; then
        if [ -n "$conf" ]; then printf '%s\n' "$conf" > "$MARIADB_REMOTE_CONF"; else rm -f "$MARIADB_REMOTE_CONF"; fi
        systemctl restart mariadb
        # The emulator keeps database connections open, so it starts again with new ones.
        systemctl restart plusemu
        wait_for_emulator
    fi
    if [ -n "$addresses" ]; then
        ok "The database accepts connections on port 3306 from ${addresses//,/, } only"
    fi
}

remote_database_summary() {
    say ""
    say "  Connect to the database from your PC (for example with HeidiSQL):"
    say "      Network type: MariaDB or MySQL (TCP/IP)"
    say "      Hostname / IP: $SERVER_IP    Port: 3306"
    say "      User: hotel    Database: plus"
    printf '      Password: %s\n' "$DB_PASSWORD" >&3
    say "      Use the server's IP address, not your hotel's domain: Cloudflare does not pass database connections."
    say "      Only ${REMOTE_DATABASE//,/, } can connect. When your PC's address changes, run the installer again with"
    say "      --remote-database <new address>. Close the database again with --remote-database off."
}

remote_database_main() { # --remote-database on a hotel that is already installed: changes only who can reach the database
    MODE=update
    trap 'on_error $LINENO' ERR
    preflight 1
    exec 9> "$LOCK_FILE"
    flock -n 9 || die "An update or a backup is running. Try again in a few minutes."
    require_finished_update
    exec >> "$LOG" 2>&1
    local trace=${-//[^x]/}
    { set +x; } 2> /dev/null
    LOCAL=no REMOTE_DATABASE=
    # shellcheck disable=SC1090
    . "$STATE_FILE"
    if [ -n "$trace" ]; then set -x; fi
    select_remote_database "$REMOTE_DATABASE"
    derive_settings
    TOTAL_STEPS=1
    step "Setting who can reach the database"
    configure_remote_database
    save_state
    if [ -n "$REMOTE_DATABASE" ]; then
        remote_database_summary
    else
        ok "The database is private again: only this server can reach it"
    fi
    say ""
    say "  Only the database access changed. The website, emulator and client stay as they are."
}

# ---------------------------------------------------------------- server hardening

sshd_installed() { command -v sshd > /dev/null; }

session_sshd_pids() { # the sshd processes this run descends from
    local pid=$$ comm
    while [ "${pid:-0}" -gt 1 ]; do
        comm=$(ps -o comm= -p "$pid" 2> /dev/null) || return 0
        case $comm in sshd | sshd-session) printf '%s\n' "$pid" ;; esac
        pid=$(ps -o ppid= -p "$pid" 2> /dev/null | tr -d ' ') || return 0
    done
}

sshd_session_log() { # sshd_session_log <pid>: what sshd logged for that process
    journalctl -q --no-pager -o cat "_PID=$1" 2> /dev/null || true
    grep -h "sshd[a-z-]*\[$1\]:" /var/log/auth.log 2> /dev/null || true
}

ssh_login_used_key() { # the SSH login of this session was made with a key
    local pid
    if [[ ${SSH_AUTH_INFO_0:-} == publickey* ]]; then return 0; fi
    for pid in $(session_sshd_pids); do
        if [[ $(sshd_session_log "$pid") == *'Accepted publickey '* ]]; then return 0; fi
    done
    return 1
}

sudo_user() { # the account that ran sudo, unless it is root
    if [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != root ]; then printf '%s' "$SUDO_USER"; fi
}

sudo_user_has_keys() {
    local user home
    user=$(sudo_user)
    [ -n "$user" ] || return 1
    home=$(getent passwd "$user" | cut -d: -f6)
    [ -n "$home" ] && grep -qE '^[^#[:space:]]' "$home/.ssh/authorized_keys" 2> /dev/null
}

restore_sshd_dropin() { # restore_sshd_dropin <previous content>: an empty one removes the file
    if [ -n "$1" ]; then printf '%s\n' "$1" > "$SSHD_DROPIN"; else rm -f "$SSHD_DROPIN"; fi
}

write_sshd_dropin() { # write_sshd_dropin <password login: on|off> <previous content>: fails, and keeps the previous file, when sshd rejects it
    mkdir -p "$(dirname "$SSHD_DROPIN")"
    # sshd -t needs this folder, which only exists once the SSH service has started.
    install -d -m 755 /run/sshd 2> /dev/null || true
    {
        echo "# Written by the PlusEMU installer. sshd uses the first value it reads, so this file sorts before the other drop-ins."
        echo "PermitRootLogin prohibit-password"
        if [ "$1" = off ]; then
            echo "PasswordAuthentication no"
            echo "KbdInteractiveAuthentication no"
        fi
    } > "$SSHD_DROPIN"
    if ! sshd -t; then
        restore_sshd_dropin "$2"
        say "      ${yellow}SSH was left as it is: sshd did not accept the new settings (see $LOG).${reset}"
        return 1
    fi
    reload_ssh
}

reload_ssh() {
    if ! systemctl try-reload-or-restart ssh.service; then
        say "      ${yellow}The SSH service did not reload; the new SSH settings apply after a restart.${reset}"
    fi
}

select_setup_ssh() { # sets SETUP_SSH to yes or no
    case ${SETUP_SSH_OPTION:-${PLUSEMU_SETUP_SSH:-0}} in
        1) SETUP_SSH=yes ;;
        0) SETUP_SSH=no ;;
        *) die "PLUSEMU_SETUP_SSH must be 1 (set up SSH key login) or 0." ;;
    esac
    if [ "$SETUP_SSH" = no ]; then return; fi
    if is_local; then die "--setup-ssh is for servers. A local install leaves the SSH settings of this PC alone. Nothing was changed."; fi
    if ! sshd_installed; then die "--setup-ssh needs an SSH server, and this server has none. Nothing was changed."; fi
}

valid_public_key() { # valid_public_key <line>: one OpenSSH public key that ssh-keygen can read
    local file status=0
    [[ $1 =~ ^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521)|sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp256@openssh\.com)\ [A-Za-z0-9+/]+=*(\ [^[:cntrl:]]*)?$ ]] || return 1
    file=$(mktemp)
    printf '%s\n' "$1" > "$file"
    ssh-keygen -l -f "$file" > /dev/null 2>&1 || status=1
    rm -f "$file"
    return "$status"
}

ssh_account() { local user; user=$(sudo_user); printf '%s' "${user:-root}"; }

ask_ssh_key() { # sets SSH_KEY to the owner's public key, from PLUSEMU_SSH_KEY or the terminal
    local key=${PLUSEMU_SSH_KEY:-}
    if [ -n "$key" ]; then
        key=$(printf '%s' "$key" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
        valid_public_key "$key" || die "PLUSEMU_SSH_KEY is not an SSH public key. Copy the whole line from your .pub file."
        SSH_KEY=$key
        return
    fi
    say ""
    say "  ${bold}SSH key login${reset} for the account ${bold}$(ssh_account)${reset}. After this, SSH accepts your key only: passwords stop working."
    say "  1. On your own PC (not on this server), make a key if you have none yet. Press Enter to accept the file name."
    say "     A passphrase is optional; it protects the key if someone copies it."
    say "       Windows (PowerShell):  ssh-keygen -t ed25519"
    say "       Linux or macOS:        ssh-keygen -t ed25519"
    say "  2. Show your public key and copy the whole line. It starts with ssh-ed25519."
    say '       Windows (PowerShell):  Get-Content $env:USERPROFILE\.ssh\id_ed25519.pub'
    say "       Linux or macOS:        cat ~/.ssh/id_ed25519.pub"
    say "  3. Paste the line here. Never paste the file without .pub: that is your private key and must stay on your PC."
    while true; do
        ask key "Your SSH public key"
        key=$(printf '%s' "$key" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
        if valid_public_key "$key"; then break; fi
        if [[ $key == *PRIVATE* ]]; then
            say "  ${yellow}That is your private key. Keep it on your PC; paste the line from the .pub file instead.${reset}"
        else
            say "  ${yellow}That is not an SSH public key. Copy the whole line from the .pub file, for example: ssh-ed25519 AAAA... you@pc${reset}"
        fi
    done
    SSH_KEY=$key
}

# Password login goes off only after the owner logged in with the key in a new window, so nobody is locked out.
setup_ssh_key() {
    local account home dir file added=0 previous='' logged_in=y port login
    account=$(ssh_account)
    step "Setting up SSH key login for $account"
    home=$(getent passwd "$account" | cut -d: -f6)
    dir=$home/.ssh file=$home/.ssh/authorized_keys
    mkdir -p "$dir"
    touch "$file"
    chmod 700 "$dir"
    chmod 600 "$file"
    chown "$account:$(id -gn "$account")" "$dir" "$file"
    if ! grep -qxF -- "$SSH_KEY" "$file"; then
        if [ -s "$file" ] && [ -n "$(tail -c 1 "$file")" ]; then echo >> "$file"; fi
        printf '%s\n' "$SSH_KEY" >> "$file"
        added=1
    fi
    if [ -f "$SSHD_DROPIN" ]; then previous=$(< "$SSHD_DROPIN"); fi
    if write_sshd_dropin off "$previous"; then
        if [[ $(sshd -T 2> /dev/null) != *'passwordauthentication no'* ]]; then
            say "      ${yellow}Another SSH setting turns password login on. Check: sudo sshd -T | grep -i passwordauthentication${reset}"
            logged_in=n
        elif [ "${PLUSEMU_YES:-0}" != 1 ]; then
            port=$( (sshd -T 2> /dev/null || true) | awk '/^port / {print $2; exit}')
            login="ssh $account@$SERVER_IP"
            if [ -n "$port" ] && [ "$port" != 22 ]; then login="ssh -p $port $account@$SERVER_IP"; fi
            say ""
            say "  Keep this window open. Open a new window on your PC and log in with your key:"
            say "      ${bold}$login${reset}"
            say "  It must not ask for the server's password. A question for your key's passphrase is fine."
            ask logged_in "Did that log you in? (y/n)"
        fi
    else
        logged_in=n
    fi
    if [[ $logged_in =~ ^[Yy] ]]; then
        ok "SSH: key login only for $account (password login is off, root may log in with a key only)"
        return
    fi
    restore_sshd_dropin "$previous"
    reload_ssh
    if [ "$added" = 1 ]; then
        grep -vxF -- "$SSH_KEY" "$file" > "$file.new" || true
        cat "$file.new" > "$file"
        rm -f "$file.new"
    fi
    say "      ${yellow}Password login stays on: the key login did not work. Check that you pasted the .pub file of the key you log in with, then run the installer again with --setup-ssh.${reset}"
}

harden_ssh() { # sets SSH_PASSWORDS to on, off or none
    SSH_PASSWORDS=on
    if ! sshd_installed; then
        SSH_PASSWORDS=none
        ok "No SSH server is installed; nothing to change"
        return
    fi
    local previous='' root_keys=0
    if [ -f "$SSHD_DROPIN" ]; then previous=$(< "$SSHD_DROPIN"); fi
    # Password login only goes off when a key login is known to work, so the owner is never locked out.
    if ssh_login_used_key || sudo_user_has_keys || [[ $previous == *'PasswordAuthentication no'* ]]; then
        SSH_PASSWORDS=off
        root_keys=1
    elif [ -n "$(sudo_user)" ]; then
        root_keys=1
    fi
    if [ "$root_keys" = 0 ]; then
        say "      ${yellow}SSH password login stays on: this session did not log in with an SSH key. The setup guide explains how to turn it off.${reset}"
        return
    fi
    if ! write_sshd_dropin "$SSH_PASSWORDS" "$previous"; then
        SSH_PASSWORDS=on
        return
    fi
    if [ "$SSH_PASSWORDS" = off ]; then
        if [[ $(sshd -T 2> /dev/null) != *'passwordauthentication no'* ]]; then
            SSH_PASSWORDS=on
            say "      ${yellow}SSH password login stays on: another SSH setting turns it on. Check: sudo sshd -T | grep -i passwordauthentication${reset}"
            return
        fi
        ok "SSH: key login only (password login is off, root may log in with a key only)"
    else
        ok "SSH: root may log in with a key only"
        say "      ${yellow}SSH password login stays on: $(sudo_user) has no SSH key. The setup guide explains how to turn it off.${reset}"
    fi
}

protect_ssh_logins() {
    mkdir -p "$(dirname "$FAIL2BAN_JAIL")"
    if crowdsec_bans_ssh; then
        # One tool bans SSH attackers, so one unban command is enough.
        printf '# Written by the PlusEMU installer. CrowdSec bans SSH attackers, so this jail is off.\n[sshd]\nenabled = false\n' > "$FAIL2BAN_JAIL"
        systemctl disable --now fail2ban || true
        ok "CrowdSec bans SSH attackers, so fail2ban is off"
        return
    fi
    cat > "$FAIL2BAN_JAIL" <<'EOF'
# Written by the PlusEMU installer. Bans an address for 1 hour after 5 failed SSH logins in 10 minutes.
[sshd]
enabled = true
backend = systemd
banaction = ufw
maxretry = 5
findtime = 10m
bantime = 1h
EOF
    systemctl enable fail2ban
    if systemctl restart fail2ban; then
        ok "fail2ban bans an address for 1 hour after 5 failed SSH logins"
    else
        say "      ${yellow}fail2ban did not start. See: journalctl -u fail2ban -n 50${reset}"
    fi
}

install_security_updates() {
    cat > /etc/apt/apt.conf.d/20auto-upgrades <<'EOF'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
EOF
    # The emulator, client, website and the PHP packages are not from these sources:
    # plusemu-update and php-update.sh update them.
    cat > /etc/apt/apt.conf.d/52plusemu-security-updates <<'EOF'
// Written by the PlusEMU installer: security updates only, with a restart only when an update needs one.
#clear Unattended-Upgrade::Allowed-Origins;
#clear Unattended-Upgrade::Origins-Pattern;
Unattended-Upgrade::Origins-Pattern {
    "origin=Debian,codename=${distro_codename}-security,label=Debian-Security";
    "origin=Ubuntu,archive=${distro_codename}-security";
    "origin=UbuntuESMApps,archive=${distro_codename}-apps-security";
    "origin=UbuntuESM,archive=${distro_codename}-infra-security";
};
Unattended-Upgrade::Remove-Unused-Dependencies "true";
Unattended-Upgrade::Remove-Unused-Kernel-Packages "true";
Unattended-Upgrade::Automatic-Reboot "true";
Unattended-Upgrade::Automatic-Reboot-Time "now";
EOF
    # The package lists refresh at 04:30, after the 04:00 backup, and updates install at 05:00.
    mkdir -p /etc/systemd/system/apt-daily.timer.d /etc/systemd/system/apt-daily-upgrade.timer.d
    printf '[Timer]\nOnCalendar=\nOnCalendar=*-*-* 04:30\nRandomizedDelaySec=0\n' > /etc/systemd/system/apt-daily.timer.d/plusemu.conf
    printf '[Timer]\nOnCalendar=\nOnCalendar=*-*-* 05:00\nRandomizedDelaySec=0\n' > /etc/systemd/system/apt-daily-upgrade.timer.d/plusemu.conf
    systemctl daemon-reload
    systemctl enable apt-daily.timer apt-daily-upgrade.timer
    systemctl restart apt-daily.timer apt-daily-upgrade.timer
    ok "Security updates install every day at 05:00 server time; the server restarts only when an update needs it"
}

tune_network() {
    # Only raise the queues for new connections; a bigger server may already have more.
    local backlog somaxconn
    backlog=$(sysctl -n net.ipv4.tcp_max_syn_backlog 2> /dev/null || true)
    somaxconn=$(sysctl -n net.core.somaxconn 2> /dev/null || true)
    if ! [[ $backlog =~ ^[0-9]+$ ]] || [ "$backlog" -lt 4096 ]; then backlog=4096; fi
    if ! [[ $somaxconn =~ ^[0-9]+$ ]] || [ "$somaxconn" -lt 4096 ]; then somaxconn=4096; fi
    cat > /etc/sysctl.d/90-plusemu.conf <<EOF
# Written by the PlusEMU installer: survive floods of new connections.
net.ipv4.tcp_syncookies = 1
net.ipv4.tcp_max_syn_backlog = $backlog
net.core.somaxconn = $somaxconn
net.ipv4.tcp_fin_timeout = 15
EOF
    if sysctl --system; then
        ok "Network settings for floods of new connections (/etc/sysctl.d/90-plusemu.conf)"
    else
        say "      ${yellow}Some network settings could not be applied (this happens in some containers). See $LOG.${reset}"
    fi
}

rotate_logs() {
    cat > "$LOGROTATE_CONF" <<EOF
# Written by the PlusEMU installer.
/var/log/plusemu-*.log {
    daily
    rotate 14
    compress
    delaycompress
    missingok
    notifempty
    create 600 root root
}

$HOTEL_ROOT/cms/storage/logs/laravel.log {
    su www-data www-data
    daily
    rotate 14
    compress
    delaycompress
    missingok
    notifempty
    copytruncate
}
EOF
    # The journal holds the logs of the whole PC, so a local install leaves its limits to the owner.
    if is_local; then
        ok "The hotel's logs are kept for 14 days"
        return
    fi
    # The emulator logs to the journal. A rerun leaves the journal running when nothing changed.
    local journal=$'[Journal]\nSystemMaxUse=1G\nMaxRetentionSec=14day'
    if [ "$(cat "$JOURNALD_DROPIN" 2> /dev/null)" != "$journal" ]; then
        mkdir -p "$(dirname "$JOURNALD_DROPIN")"
        printf '%s\n' "$journal" > "$JOURNALD_DROPIN"
        systemctl restart systemd-journald
    fi
    ok "Logs are kept for 14 days (the system journal uses at most 1 GB)"
}

install_rclone() (
    local version=v1.76.1 platform=amd64 hash tmp
    if [ "$ARCH" = arm64 ]; then
        platform=arm64
        hash=3eef4b7ed3f71f9d8c37ab63939caafb35f61441819bb91c53b4ce5c1181c698
    else
        hash=76e009a1d5d9325eeec3f9e0f6140c48f7b06a8cc66cec4d8ce8f1024ffa6c31
    fi
    tmp=$(mktemp -d) || return 1
    trap 'rm -rf "$tmp"' EXIT
    curl -fsSL --retry 3 "https://downloads.rclone.org/$version/rclone-$version-linux-$platform.zip" -o "$tmp/rclone.zip" || return 1
    echo "$hash  $tmp/rclone.zip" | sha256sum -c - || die "The rclone download failed its checksum."
    unzip -p "$tmp/rclone.zip" '*/rclone' > "$tmp/rclone" || return 1
    install -D -m 755 "$tmp/rclone" "$RCLONE"
)

choose_backups() {
    local choice
    say "  Backups run every six hours and contain passwords. R2 adds a private copy locked for seven days."
    if [ -f "${STATE_FILE%/*}/r2.conf" ]; then
        local current
        current=$(sed -n '1s/^# bucket = //p' "${STATE_FILE%/*}/r2.conf")
        ask choice "Keep R2, switch to local only or create a new bucket? (keep/local/new)" keep
        case "${choice,,}" in
            keep) return ;;
            local)
                rm -f "${STATE_FILE%/*}/r2.conf"
                say "  Revoke the old bucket token for $current in Cloudflare if you no longer need it."
                return ;;
            new) say "  After setup succeeds, revoke the token for $current if you no longer need it." ;;
            *) die "Choose keep, local or new." ;;
        esac
    else
        ask choice "Set up Cloudflare R2 backups automatically? (yes/no)" no
        case "${choice,,}" in
            no | n) return ;;
            yes | y) ;;
            *) say "  Backups stay local. Run sudo plusemu-update --setup-backups to try again."; return ;;
        esac
    fi
    use_r2=yes
    say "  Enable R2 first. Add Workers R2 Storage / Edit and Account API Tokens / Edit"
    say "  to the temporary setup token for this account only. Delete it after setup."
}

provision_r2() (
    set +x
    local account=${1:-} base bucket group policy key='' secret config=${STATE_FILE%/*}/r2.conf temp=''
    if [ -z "$account" ]; then
        CLOUDFLARE_TOKEN=${PLUSEMU_CLOUDFLARE_TOKEN:-}
        unset PLUSEMU_CLOUDFLARE_TOKEN
        if [ -z "$CLOUDFLARE_TOKEN" ]; then
            read_secret CLOUDFLARE_TOKEN "Paste your temporary Cloudflare API token" || return 1
        fi
        [ -n "$CLOUDFLARE_TOKEN" ] || return 1
        cf_api GET '/accounts?per_page=2' || die "Could not find the account. Check the Cloudflare token."
        account=$(jq -er '.result | select(length == 1) | .[0].id' <<< "$CF_BODY") ||
            die "Limit the setup token to one Cloudflare account."
    fi
    [[ $account =~ ^[a-f0-9]{32}$ ]] || return 1
    base=/accounts/$account
    cf_api GET "$base/tokens/permission_groups?name=Workers%20R2%20Storage%20Bucket%20Item%20Write" ||
        die "The setup token needs Account API Tokens / Edit."
    group=$(jq -er '.result[] | select(.name == "Workers R2 Storage Bucket Item Write") | .id' <<< "$CF_BODY") || return 1
    [[ $group =~ ^[a-f0-9]{32}$ ]] || return 1
    install_rclone || return 1
    bucket=plusemu-backups-$(openssl rand -hex 6) || return 1
    cf_api POST "$base/r2/buckets" "{\"name\":\"$bucket\"}" ||
        die "Could not create the backup bucket. Enable R2 and check Workers R2 Storage / Edit."
    [ "$(jq -r '.result.name' <<< "$CF_BODY")" = "$bucket" ] || return 1
    rollback_r2_setup() {
        if [ -n "$temp" ]; then rm -f "$temp"; fi
        if [[ $key =~ ^[a-f0-9]{32}$ ]]; then
            cf_api DELETE "$base/tokens/$key" || say "  Revoke the unused account token $bucket."
        fi
        cf_api DELETE "$base/r2/buckets/$bucket" || say "  Check the unused bucket $bucket in Cloudflare."
    }
    trap rollback_r2_setup EXIT
    say "  Created private bucket $bucket."
    cf_api PUT "$base/r2/buckets/$bucket/lock" '{"rules":[{"id":"PlusEMU backups","enabled":true,"prefix":"plusemu/","condition":{"type":"Age","maxAgeSeconds":604800}}]}' ||
        die "Could not protect $bucket for seven days."
    policy=$(jq -nc --arg name "$bucket" --arg group "$group" --arg resource "com.cloudflare.edge.r2.bucket.${account}_default_$bucket" \
        '{name:$name,policies:[{effect:"allow",resources:{($resource):"*"},permission_groups:[{id:$group}]}]}') || return 1
    temp=$(mktemp "$config.XXXXXX") || return 1
    cf_api POST "$base/tokens" "$policy" || die "Could not issue the bucket key. Check your account token permissions."
    key=$(jq -er '.result.id' <<< "$CF_BODY") || return 1
    [[ $key =~ ^[a-f0-9]{32}$ ]] || return 1
    secret=$(jq -ej '.result.value | strings | select(length > 0)' <<< "$CF_BODY" | sha256sum | cut -d' ' -f1) || return 1
    cat > "$temp" <<CONF || return 1
# bucket = $bucket
[r2]
type = s3
provider = Cloudflare
endpoint = https://$account.r2.cloudflarestorage.com
region = auto
no_check_bucket = true
access_key_id = $key
secret_access_key = $secret
CONF
    "$RCLONE" --config "$temp" lsf "r2:$bucket" --max-depth 1 --retries 3 --retries-sleep 2s > /dev/null 2>&1 ||
        die "Could not verify access to $bucket."
    mv -f "$temp" "$config" || return 1
    trap - EXIT
    ok "Backups will also upload to $bucket/plusemu. Keep the account token named $bucket."
)

upload_backup() (
    local target=$1 scope=$2 config=${STATE_FILE%/*}/r2.conf bucket archive
    shift 2
    [ -f "$config" ] || return 0
    bucket=$(sed -n '1s/^# bucket = //p' "$config")
    [[ $bucket =~ ^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$ ]] || { echo "Invalid R2 bucket name."; return 1; }
    printf '%s %s\n' "$bucket" "$scope" > "$target/r2.pending" || return 1
    local free_mb size_mb
    free_mb=$(df -Pm "$NIGHTLY_ROOT" | awk 'NR == 2 {print $4}') || return 1
    size_mb=$(du -sm "$target" | cut -f1) || return 1
    if [ "$free_mb" -lt $((size_mb + 2048)) ]; then
        echo "$(date) Not enough space to pack the backup for R2."
        return 1
    fi
    archive=$NIGHTLY_ROOT/upload.tar
    trap 'rm -f "$archive"' EXIT
    tar -C "$target" -cf "$archive" "$@" || return 1
    "$RCLONE" --config "$config" copyto "$archive" "r2:$bucket/plusemu/${target##*/}${scope:+-$scope}.tar" --immutable || return 1
    rm -f "$target/r2.pending" || return 1
    if [ -z "$scope" ] && [ "${retry:-no}" != yes ]; then touch "${STATE_FILE%/*}/r2.last" || return 1; fi
    echo "$(date) Uploaded ${target##*/} to R2"
)

# The plusemu-backup command. It saves what a download cannot bring back: the database,
# the settings, the website's uploads, the hotel's texts and the owner's plugins and themes.
nightly_backup() {
    local target partial free_mb database_mb=0 path saved=() settings=() assets='' scope='' archive_files=()
    exec 9> "$LOCK_FILE"
    if ! flock -w "${BACKUP_LOCK_WAIT:-3600}" 9; then
        echo "$(date) An update is still running; no backup was made."
        return 1
    fi
    install -d -m 700 "$BACKUP_ROOT" "$NIGHTLY_ROOT"
    if [[ ${1:-} == --manager-scope ]]; then
        [[ ( $# == 2 && $2 == database ) || ( $# == 4 && $2 == files ) ]] || {
            echo 'Invalid Manager backup scope.' >&2
            return 1
        }
        scope=$2
        shift 2
    fi
    if (( $# )); then
        [[ $# == 2 && $1 == --manager-assets && $2 =~ ^manager-[a-zA-Z0-9_-]+$ ]] || {
            echo 'Invalid Manager asset directory.' >&2
            return 1
        }
        assets=$BACKUP_ROOT/$2/manager-assets.zip
        [[ ! -L $BACKUP_ROOT/$2 && -f $assets && ! -L $assets && -O $assets && -s $assets ]] || {
            echo 'Missing or unsafe Manager asset archive.' >&2
            return 1
        }
    fi
    if [ "$scope" != files ]; then
        database_mb=$(mariadb --protocol=socket -uroot -N -e "SELECT COALESCE(ROUND(SUM(data_length + index_length) / 1048576), 0) FROM information_schema.tables WHERE table_schema = 'plus'")
    fi
    free_mb=$(df -Pm "$NIGHTLY_ROOT" | awk 'NR == 2 {print $4}')
    if [ "$free_mb" -lt $((database_mb + 2048)) ]; then
        echo "$(date) Only $free_mb MB free in $NIGHTLY_ROOT; no backup was made."
        return 1
    fi
    target=$NIGHTLY_ROOT/$(date -u +%Y%m%d-%H%M%S-%N)
    partial=$target.partial
    install -d -m 700 "$partial"
    if [ "$scope" != files ]; then
        mariadb-dump --protocol=socket -uroot --single-transaction --routines --triggers --events plus | gzip > "$partial/database.sql.gz"
        archive_files+=(database.sql.gz)
    fi
    if [ "$scope" != database ]; then
        for path in emulator/Config emulator/manager emulator/plugins client/configuration client/plugins client/themes cms/.env cms/storage/app atom-rust/.env hotel-files/gamedata camera; do
            if [ -e "$HOTEL_ROOT/$path" ]; then saved+=("$path"); fi
        done
        # Exit code 1 only means a file changed while it was read. The staged plugin copies are the emulator's own cache.
        tar -C "$HOTEL_ROOT" --exclude=emulator/plugins/.staging --warning=no-file-changed -czf "$partial/hotel.tar.gz" "${saved[@]}" || [ "$?" = 1 ]
        for path in "$STATE_FILE" "$VERSIONS_FILE" "$SSL_DIR"; do
            if [ -e "$path" ]; then settings+=("${path#/}"); fi
        done
        local db=$MANAGER_DIR/storage/app/manager.sqlite
        if [ -z "$scope" ] && [ -f "$MANAGER_DIR/.plusemu-installer" ] && [ -f "$db" ]; then
            mkdir "$partial/manager"
            cp -P "$MANAGER_DIR/.env" "$partial/manager/"
            python3 -I - "$db" "$partial/manager/manager.sqlite" <<'PYTHON'
import sqlite3, sys
with sqlite3.connect("file:" + sys.argv[1] + "?mode=ro", uri=True) as source, sqlite3.connect(sys.argv[2]) as target:
    source.backup(target)
PYTHON
            settings+=(-C "$partial" manager)
        fi
        tar -C / -czf "$partial/settings.tar.gz" "${settings[@]}"
        if [ -d "$partial/manager" ]; then rm -rf "$partial/manager"; fi
        archive_files+=(hotel.tar.gz settings.tar.gz)
        if [ -n "$assets" ]; then
            mv "$assets" "$partial/manager-assets.zip"
            archive_files+=(manager-assets.zip)
        fi
    fi
    mv "$partial" "$target"
    find "$NIGHTLY_ROOT" -mindepth 1 -maxdepth 1 -type d -name '*.partial' -exec rm -rf {} +
    find "$NIGHTLY_ROOT" -mindepth 1 -maxdepth 1 -type d -name '[0-9]*' -print0 |
        sort -z | head -z -n -"$KEEP_NIGHTLY" | xargs -0r -I% find % -maxdepth 0 -mtime +6 -exec rm -rf -- {} +
    echo "$(date) Backup saved in $target"
    upload_backup "$target" "$scope" "${archive_files[@]}" || return 74
    local config=${STATE_FILE%/*}/r2.conf pending bucket old_scope old file
    [ -f "$config" ] || return 0
    for pending in "$NIGHTLY_ROOT"/[0-9]*/r2.pending; do
        [ -f "$pending" ] || continue
        read -r bucket old_scope < "$pending"
        [ "# bucket = $bucket" = "$(head -n1 "$config")" ] || continue
        old=${pending%/*}
        archive_files=()
        for file in database.sql.gz hotel.tar.gz settings.tar.gz manager-assets.zip; do
            if [ -f "$old/$file" ]; then archive_files+=("$file"); fi
        done
        retry=yes upload_backup "$old" "$old_scope" "${archive_files[@]}" || return 74
    done
}

install_backup_command() {
    write_backup_command
    ok "Backups every six hours in $NIGHTLY_ROOT (kept for at least seven days)"
}

write_backup_command() {
    mkdir -p "$(dirname "$BACKUP_COMMAND")" "$(dirname "$BACKUP_CRON")"
    {
        echo '#!/usr/bin/env bash'
        echo '# Installed by the PlusEMU installer. Cron runs it every six hours; run it by hand with: sudo plusemu-backup'
        echo 'set -Eeuo pipefail'
        declare -p HOTEL_ROOT MANAGER_DIR STATE_FILE VERSIONS_FILE SSL_DIR BACKUP_ROOT NIGHTLY_ROOT KEEP_NIGHTLY LOCK_FILE RCLONE
        declare -f upload_backup nightly_backup
        echo 'nightly_backup "$@"'
    } > "$BACKUP_COMMAND"
    chmod 700 "$BACKUP_COMMAND"
    echo "0 4,10,16,22 * * * root $BACKUP_COMMAND >> $BACKUP_LOG 2>&1" > "$BACKUP_CRON"
}

# ---------------------------------------------------------------- AIR client

air_supported() { # air_supported <emulator dir>: the release has the AirClient settings, so it serves the AIR client
    sed '1s/^\xEF\xBB\xBF//' "$1/Config/config.json" 2> /dev/null | jq -e 'has("AirClient")' > /dev/null 2>&1
}

air_files_present() { [ -s "$1/air/external_variables.txt" ] && [ -s "$1/air/external_flash_texts.txt" ]; }

air_manifest_url() { # air_manifest_url <emulator dir>: the list for the emulator's AIR build, because only that client can connect; an emulator that does not name its build gets the newest list
    local build=''
    if [ -f "$1/air-build.txt" ]; then build=$(tr -d '\r\n' < "$1/air-build.txt"); fi
    if [[ $build =~ ^[A-Za-z0-9]+(-[A-Za-z0-9]+)*$ ]]; then
        printf '%s/builds/%s.json' "${AIR_MANIFEST_URL%/*}" "$build"
    else
        printf '%s' "$AIR_MANIFEST_URL"
    fi
}

fetch_air_files() { # fetch_air_files <Config dir>: Habbo's AIR texts from the published list into <dir>/air; on failure AIR_ERROR says why and the old files stay
    local dir=$1/air tmp entry url sum list
    list=$(air_manifest_url "$(dirname "$1")")
    tmp=$(mktemp -d)
    if ! curl -fsSL --retry 3 --max-time 60 "$list" -o "$tmp/latest.json" ||
        ! jq -e '(.version | type == "string" and length > 0) and (.client.url | type == "string" and startswith("https://"))
            and all(.externalVariables, .externalFlashTexts; (.url | type == "string" and startswith("https://")) and (.sha256 | type == "string" and test("^[0-9a-f]{64}$")))' \
            "$tmp/latest.json" > /dev/null 2>&1; then
        rm -rf "$tmp"
        AIR_ERROR="Could not read the AIR client list at $list."
        return 1
    fi
    for entry in externalVariables:external_variables.txt externalFlashTexts:external_flash_texts.txt; do
        url=$(jq -r ".${entry%%:*}.url" "$tmp/latest.json")
        sum=$(jq -r ".${entry%%:*}.sha256" "$tmp/latest.json")
        if ! curl -fsSL --retry 3 --max-time 300 "$url" -o "$tmp/${entry#*:}" || [ "$(sha256sum "$tmp/${entry#*:}" | cut -d' ' -f1)" != "$sum" ]; then
            rm -rf "$tmp"
            AIR_ERROR="The download of ${entry#*:} for the AIR client failed, or it does not match its published checksum."
            return 1
        fi
    done
    mkdir -p "$dir"
    mv "$tmp/external_variables.txt" "$tmp/external_flash_texts.txt" "$dir/"
    AIR_VERSION=$(jq -r .version "$tmp/latest.json")
    AIR_CLIENT_URL=$(jq -r .client.url "$tmp/latest.json")
    rm -rf "$tmp"
}

air_key() { # air_key <emulator dir>: the handshake key, made once; an existing key is never replaced, because players' clients carry its modulus
    local name file
    name=$(sed '1s/^\xEF\xBB\xBF//' "$1/Config/config.json" | jq -r '.Encryption.RsaPrivateKeyFile // "" | if . == "" then "rsa-private.pem" else . end') || return 1
    case $name in
        /*) file=$name ;;
        *) file=$1/Config/$name ;;
    esac
    if [ -s "$file" ]; then return 0; fi
    (cd "$1" && timeout 120 "./Plus Emulator" --generate-rsa-key "$file" < /dev/null) || return 1
    [ -s "$file" ] || return 1
    if id plusemu > /dev/null 2>&1; then chown plusemu:plusemu "$file"; fi
}

air_game_host() { # the address the AIR client connects to: game.<domain> once Cloudflare has its DNS-only record, otherwise the server's IPv4 address
    if is_local; then
        printf 127.0.0.1
    elif [ -n "${AIR_GAME_HOST:-}" ]; then
        printf '%s' "$AIR_GAME_HOST"
    else
        printf '%s' "$SERVER_IP"
    fi
}

air_settings() { # air_settings <config.json>: the Flash listener, the handshake key and the AirClient section; every other setting stays
    local site listen=0.0.0.0 gamedata=$HOTEL_ROOT/hotel-files/gamedata
    site=$(site_url)
    # A local hotel is for this PC only, so its game port stays private too.
    if is_local; then listen=127.0.0.1; fi
    sed '1s/^\xEF\xBB\xBF//' "$1" | jq --arg listen "$listen" --argjson port "$AIR_PORT" --arg site "$site" --arg host "$(air_game_host)" \
        --arg texts "$gamedata/ExternalTexts.json" --arg products "$gamedata/ProductData.json" \
        --arg version "${AIR_VERSION:-}" --arg client "${AIR_CLIENT_URL:-}" '
        .Flash.Hostname = $listen | .Flash.Port = $port
        | .Encryption.RsaPrivateKeyFile |= (if (. // "") == "" then "rsa-private.pem" else . end)
        | .AirClient.UrlPrefix = $site
        | .AirClient.ExternalVariablesFiles = (["air/external_variables.txt"] as $ours | $ours + ((.AirClient.ExternalVariablesFiles // []) - $ours))
        | .AirClient.ExternalTextsFiles = (["air/external_flash_texts.txt", $texts] as $ours | $ours + ((.AirClient.ExternalTextsFiles // []) - $ours))
        | .AirClient.ProductDataFile = $products
        | .AirClient.Variables = ((.AirClient.Variables // {}) + {
            "external.texts.txt": "\($site)/gamedata/external_flash_texts/1",
            "external.override.texts.txt": "\($site)/gamedata/external_flash_texts/1",
            "badge.image.path": "\($site)/hotel-files/c_images/album1584",
            "image.library.catalogue.url": "\($site)/hotel-files/c_images/catalogue/"})
        | .AirClient.GameHost = $host | .AirClient.GamePorts = ($port | tostring)
        | if $client != "" then .AirClient.ClientUrl = $client | .AirClient.ClientVersion = $version else . end' > "$1.new"
    # Writing over the file keeps its owner and permissions.
    cat "$1.new" > "$1"
    rm -f "$1.new"
    language_emulator_config "$1"
}

air_texts() { # air_texts <emulator dir> <new|update>: Habbo's AIR texts; a new setup stops without them, an update keeps the old ones
    if fetch_air_files "$1/Config"; then
        ok "AIR client $AIR_VERSION: Habbo's AIR texts downloaded and checked"
    elif air_files_present "$1/Config"; then
        say "      ${yellow}$AIR_ERROR The AIR client keeps the texts it had. Try again later: sudo plusemu-update --with-air${reset}"
    elif [ "$2" = update ]; then
        say "      ${yellow}$AIR_ERROR The AIR client was not set up. Try again later: sudo plusemu-update --with-air${reset}"
        return 1
    else
        die "$AIR_ERROR Check the server's internet connection, then run the installer again."
    fi
}

prepare_air() { # sets AIR_READY=1 when the emulator can serve the AIR client
    step "Preparing the AIR client"
    local out=$HOTEL_ROOT/emulator
    AIR_READY=0
    if ! air_supported "$out"; then
        say "      ${yellow}This PlusEMU version has no AIR client yet, so it was skipped. Run sudo plusemu-update: it installs the newest PlusEMU and sets up the AIR client.${reset}"
        return
    fi
    air_texts "$out" new
    air_key "$out" || die "Could not create the AIR client's handshake key. See $LOG"
    AIR_READY=1
    ok "Handshake key ready (an existing key is never replaced)"
}

air_refresh() { # air_refresh <staged emulator dir>: on an update, the newest AIR texts and client version; sets AIR_READY=1 when it serves the AIR client
    AIR_READY=0
    if ! air_supported "$1"; then
        say "      ${yellow}This PlusEMU version has no AIR client yet, so the AIR client stays off.${reset}"
        return 0
    fi
    if [ -z "${SERVER_IP:-}" ]; then derive_settings; fi
    air_texts "$1" update || return 0
    air_key "$1" || die "Could not create the AIR client's handshake key. Nothing was changed. See $LOG"
    air_settings "$1/Config/config.json"
    chown -R plusemu:plusemu "$1/Config"
    AIR_READY=1
}

air_firewall() { # the game port is open to every address, because the AIR client connects directly, not through Cloudflare
    if ! ufw show added | grep -qxF "ufw allow $AIR_PORT/tcp"; then ufw allow "$AIR_PORT/tcp" > /dev/null; fi
}

air_website() { # the website's "Open AIR client" button
    local cms=$HOTEL_ROOT/cms
    if grep -qx 'AIR_CLIENT_ENABLED="true"' "$cms/.env"; then return 0; fi
    website_setting AIR_CLIENT_ENABLED true
    (cd "$cms" && php artisan optimize:clear && php artisan optimize) || return 1
    chown -R www-data:www-data "$cms/storage" "$cms/bootstrap/cache"
}

air_server() { # on an installed hotel: the web routes, the firewall and the website button; AIR_ERROR says what failed
    local site=$NGINX_DIR/sites-available/hotel.conf route=0
    add_air_route || route=$?
    if [ "$route" = 3 ]; then
        say "      ${yellow}The AIR client blocks in $site were edited by hand, so they were left as they are.${reset}"
        say "      ${yellow}Add these two lines yourself to each location block for /api/client/ and /gamedata/:${reset}"
        say "      ${yellow}    proxy_set_header X-Real-IP \$remote_addr;${reset}"
        say "      ${yellow}    proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;${reset}"
        say "      ${yellow}Then reload nginx: sudo nginx -t && sudo systemctl reload nginx${reset}"
    elif [ "$route" != 0 ]; then
        AIR_ERROR="Could not add the AIR client routes to $site. Nothing was changed there. See $LOG"
        return 1
    else
        ok "nginx passes the AIR client's launcher and game data requests to the emulator"
    fi
    if ! is_local; then
        air_firewall
        ok "Firewall: port $AIR_PORT is open for the AIR client's game connection"
    fi
    if ! air_website; then
        AIR_ERROR="Could not turn on the website's \"Open AIR client\" button. See $LOG"
        return 1
    fi
    ok "The website shows the \"Open AIR client\" button (AIR_CLIENT_ENABLED=true)"
}

air_check() { # the launcher settings, the game data and the game port answer; AIR_ERROR says what does not
    local name reason problems=''
    for _ in $(seq 1 15); do
        problems=''
        for name in air_launcher air_gamedata air_port; do
            if ! reason=$("health_$name" 2>&1); then problems+="$reason "; fi
        done
        if [ -z "$problems" ]; then return 0; fi
        sleep 2
    done
    AIR_ERROR=${problems% }
    return 1
}

check_air() { # the last install step: the game address Cloudflare may have just given, and a check from this server
    step "Checking the AIR client"
    if [ "${AIR_READY:-0}" != 1 ]; then
        ok "Skipped: this PlusEMU version has no AIR client yet. Get it with: sudo plusemu-update"
        return
    fi
    local config=$HOTEL_ROOT/emulator/Config/config.json
    if [ "$(jq -r '.AirClient.GameHost // ""' "$config")" != "$(air_game_host)" ]; then
        air_settings "$config"
        systemctl restart plusemu
        wait_for_emulator || die "The emulator didn't start. See: journalctl -u plusemu -n 100"
        ok "The AIR client now connects to $(air_game_host)"
    fi
    if air_check; then
        ok "air.json, the game data and port $AIR_PORT answer"
    else
        say "      ${yellow}The AIR client does not work yet: $AIR_ERROR See: journalctl -u plusemu -n 100${reset}"
    fi
}

air_summary() {
    local version
    version=$(sed '1s/^\xEF\xBB\xBF//' "$HOTEL_ROOT/emulator/Config/config.json" | jq -r '.AirClient.ClientVersion // ""' 2> /dev/null || true)
    say ""
    say "  ${bold}The AIR client is on${reset} (client version ${version:-unknown}, game address $(air_game_host):$AIR_PORT). What players do:"
    say "      1. Install HabboCustomLauncher: https://github.com/DennisObject/HabboCustomLauncher/releases"
    say "      2. Open $(site_url), sign in and press \"Open AIR client\" (or type $DOMAIN as the hotel domain in the launcher)."
    if ! is_local && [ -z "${AIR_GAME_HOST:-}" ]; then
        say "  The AIR client connects to the server's IP address. To give it the name game.$DOMAIN in Cloudflare instead, run:"
        say "      sudo PLUSEMU_CLOUDFLARE_TOKEN=<your token> plusemu-update --with-air"
    fi
}

air_cloudflare() { # with PLUSEMU_CLOUDFLARE_TOKEN on an installed hotel: the game.<domain> DNS record; without it, players use the server's IP address
    local trace=${-//[^x]/}
    { set +x; } 2> /dev/null
    CLOUDFLARE_TOKEN=$PLUSEMU_CLOUDFLARE_TOKEN
    unset PLUSEMU_CLOUDFLARE_TOKEN
    CF_ERROR=
    if ! cf_api GET "/zones?name=$DOMAIN" || ! CF_ZONE=$(jq -r '.result[0].id // empty' <<< "$CF_BODY") || [ -z "$CF_ZONE" ] || ! cloudflare_game_dns; then
        say "      ${yellow}Could not add game.$DOMAIN in Cloudflare (${CF_ERROR:-no site $DOMAIN for this token}). Players connect to $SERVER_IP instead.${reset}"
    fi
    unset CLOUDFLARE_TOKEN
    if [ -n "$trace" ]; then set -x; fi
}

# ---------------------------------------------------------------- language

language_name() { # language_name <code>
    case $1 in
        de) printf German ;;
        nl) printf Dutch ;;
        fr) printf French ;;
        es) printf Spanish ;;
        it) printf Italian ;;
        fi) printf Finnish ;;
        tr) printf Turkish ;;
        br) printf 'Brazilian Portuguese' ;;
        *) printf English ;;
    esac
}

language_dir() { printf '%s/hotel-files/language' "$HOTEL_ROOT"; }

language_active() { # the language the client shows: the chosen one once its pack is in place, English until then
    local marker
    marker=$(language_dir)/.language
    if [ "${HOTEL_LANGUAGE:-en}" != en ] && [ "$(cat "$marker" 2> /dev/null)" = "$HOTEL_LANGUAGE" ]; then
        printf '%s' "$HOTEL_LANGUAGE"
    else
        printf en
    fi
}

fetch_language_pack() { # the chosen language's pack into hotel-files/language; on failure LANGUAGE_ERROR says why and the old files stay
    local dir tmp url sum
    dir=$(language_dir)
    mkdir -p "$HOTEL_ROOT/hotel-files"
    tmp=$(mktemp -d "$HOTEL_ROOT/hotel-files/.language.XXXXXX")
    if ! curl -fsSL --retry 3 --max-time 60 "$LANGUAGE_MANIFEST_URL/$HOTEL_LANGUAGE.json" -o "$tmp/manifest.json" ||
        ! jq -e --arg code "$HOTEL_LANGUAGE" '.language == $code and (.url | type == "string" and startswith("https://"))
            and (.sha256 | type == "string" and test("^[0-9a-f]{64}$"))' "$tmp/manifest.json" > /dev/null 2>&1; then
        rm -rf "$tmp"
        LANGUAGE_ERROR="Could not read the $(language_name "$HOTEL_LANGUAGE") language pack at $LANGUAGE_MANIFEST_URL/$HOTEL_LANGUAGE.json."
        return 1
    fi
    url=$(jq -r .url "$tmp/manifest.json")
    sum=$(jq -r .sha256 "$tmp/manifest.json")
    mkdir "$tmp/pack"
    if ! curl -fsSL --retry 3 --max-time 300 "$url" -o "$tmp/pack.tar.gz" || [ "$(sha256sum "$tmp/pack.tar.gz" | cut -d' ' -f1)" != "$sum" ] ||
        ! tar xzf "$tmp/pack.tar.gz" --no-same-owner -C "$tmp/pack" ||
        ! jq -e 'type == "object"' "$tmp/pack/ExternalTexts.json" "$tmp/pack/furni-names.json" "$tmp/pack/product-names.json" > /dev/null 2>&1; then
        rm -rf "$tmp"
        LANGUAGE_ERROR="The download of the $(language_name "$HOTEL_LANGUAGE") language pack failed, or it does not match its published checksum."
        return 1
    fi
    printf '%s\n' "$HOTEL_LANGUAGE" > "$tmp/pack/.language"
    rm -rf "$dir"
    mv "$tmp/pack" "$dir"
    rm -rf "$tmp"
}

language_product_data() { # hotel-files/language/ProductData.json: the stock products with the pack's names
    local dir stock
    dir=$(language_dir) stock=$HOTEL_ROOT/hotel-files/gamedata/ProductData.json
    rm -f "$dir/ProductData.json"
    [ -f "$stock" ] || return 0
    if jq -c --slurpfile names "$dir/product-names.json" '.productdata.product |= map(. + ($names[0][.code | tostring] // {}))' "$stock" > "$dir/ProductData.json.new"; then
        mv "$dir/ProductData.json.new" "$dir/ProductData.json"
    else
        rm -f "$dir/ProductData.json.new"
    fi
}

language_client_config() { # language_client_config <renderer-config.json>: the client loads the active language's texts after the stock ones
    local file=$1 dir on='' ui=false products=false locale
    [ -f "$file" ] || return 0
    dir=$(language_dir)
    locale=$(language_active)
    if [ "$locale" != en ]; then on=1; fi
    # The hotel code br is Brazilian Portuguese; as a language tag br is Breton.
    if [ "$locale" = br ]; then locale=pt-BR; fi
    if [ -f "$dir/UITexts.jsonc" ]; then ui=true; fi
    if [ -f "$dir/ProductData.json" ]; then products=true; fi
    # Client plugins read base.locale. A regional form of the active language set by hand, such as de-AT, stays.
    if ! jq --arg base "$(site_url)/hotel-files/language" --arg on "$on" --argjson ui "$ui" --argjson products "$products" --arg locale "$locale" '
        def ours: test("/hotel-files/language/");
        def after($pattern; $add): (reduce .[] as $url ([]; . + [$url] + (if ($url | test($pattern)) then $add else [] end))) as $list
            | if ($list | length) == length then $list + $add else $list end;
        .["external.texts.url"] |= ((. // []) | map(select(ours | not))
            | if $on == "1" then after("/ExternalTexts[.]json"; ["\($base)/ExternalTexts.json?t=%timestamp%"])
                | after("/UITexts[.]jsonc"; if $ui then ["\($base)/UITexts.jsonc?t=%timestamp%"] else [] end) else . end)
        | .["productdata.url"] |= (if $on == "1" and $products then "\($base)/ProductData.json?t=%timestamp%"
            elif (. // "" | ours) then "${gamedata.url}/ProductData.json?t=%timestamp%" else . end)
        | .["base.locale"] |= (if type == "string" and (ascii_downcase | split("-")[0] | split("_")[0]) == ($locale | ascii_downcase | split("-")[0]) then . else $locale end)' "$file" > "$file.new" 2> /dev/null; then
        rm -f "$file.new"
        say "      ${yellow}Kept configuration/renderer-config.json as it is: it is not plain JSON, so the client language was not set in it.${reset}"
        return 0
    fi
    if [ "$(jq -S . "$file.new")" != "$(jq -S . "$file")" ]; then
        # Writing over the file keeps its owner and permissions.
        cat "$file.new" > "$file"
    fi
    rm -f "$file.new"
}

language_emulator_config() { # language_emulator_config <config.json>: the AIR client's texts and products in the active language
    local file=$1 dir on='' products=false
    sed '1s/^\xEF\xBB\xBF//' "$file" | jq -e 'has("AirClient")' > /dev/null 2>&1 || return 0
    dir=$(language_dir)
    if [ "$(language_active)" != en ]; then on=1; fi
    if [ -f "$dir/ProductData.json" ]; then products=true; fi
    sed '1s/^\xEF\xBB\xBF//' "$file" | jq --arg dir "$dir" --arg stock "$HOTEL_ROOT/hotel-files/gamedata/ProductData.json" \
        --arg on "$on" --argjson products "$products" '
        def ours: type == "string" and startswith($dir + "/");
        .AirClient.ExternalTextsFiles = (((.AirClient.ExternalTextsFiles // []) | map(select(ours | not)))
            + (if $on == "1" then [$dir + "/ExternalTexts.json"] else [] end))
        | if $on == "1" and $products then .AirClient.ProductDataFile = $dir + "/ProductData.json"
          elif (.AirClient.ProductDataFile | ours) then .AirClient.ProductDataFile = $stock else . end' > "$file.new"
    cat "$file.new" > "$file"
    rm -f "$file.new"
}

language_furni_names() { # the furniture table's names in the active language, only when it changed, so names the owner edited stay; sets NAMES_CHANGED=1
    local active source filter statements
    NAMES_CHANGED=0
    active=$(language_active)
    [ "${FURNI_LANGUAGE:-en}" != "$active" ] || return 0
    if [ "$active" = en ]; then
        source=$HOTEL_ROOT/hotel-files/gamedata/FurnitureData.json
        filter='[.roomitemtypes.furnitype[]?, .wallitemtypes.furnitype[]?] | map(select(.classname | type == "string")
            | {key: .classname, value: {name: (.name // ""), description: (.description // "")}}) | from_entries'
    else
        source=$(language_dir)/furni-names.json filter=.
    fi
    [ -f "$source" ] || return 0
    statements=$(mktemp)
    {
        echo 'CREATE TEMPORARY TABLE language_furni_names (classname VARCHAR(255) NOT NULL PRIMARY KEY, name TEXT NOT NULL, description TEXT NOT NULL) CHARACTER SET utf8mb4;'
        jq -r --arg q "'" "$filter"' | def sql: $q + (tostring | gsub("\\\\"; "\\\\") | gsub($q; $q + $q)) + $q;
            to_entries | _nwise(500) | "INSERT IGNORE INTO language_furni_names VALUES "
            + (map("(" + (.key | sql) + ", " + (.value.name | sql) + ", " + (.value.description | sql) + ")") | join(", ")) + ";"' "$source"
        echo 'UPDATE furniture f INNER JOIN language_furni_names n ON n.classname = f.item_name SET f.name = LEFT(n.name, 255), f.description = LEFT(n.description, 1024);'
    } > "$statements"
    sql plus < "$statements"
    rm -f "$statements"
    FURNI_LANGUAGE=$active NAMES_CHANGED=1
    save_state
}

language_website() { # the website's default language; a visitor still gets their browser's language when the website has it
    local env=$HOTEL_ROOT/cms/.env
    [ -f "$env" ] || return 0
    if [ "$(env_value "$env" APP_LOCALE)" = "$HOTEL_LANGUAGE" ] &&
        { [ ! -f "$HOTEL_ROOT/atom-rust/.env" ] || [ "$(env_value "$HOTEL_ROOT/atom-rust/.env" APP_LOCALE)" = "$HOTEL_LANGUAGE" ]; }; then return 0; fi
    website_setting APP_LOCALE "$HOTEL_LANGUAGE"
    (cd "$HOTEL_ROOT/cms" && php artisan optimize:clear && php artisan optimize) || say "      ${yellow}The website reads its new language after: cd $HOTEL_ROOT/cms && sudo php artisan optimize${reset}"
}

language_apply() { # language_apply <restart>: the client, the emulator and the furniture names in the hotel's language; with restart=1 a running emulator restarts when its settings or names changed
    local config=$HOTEL_ROOT/emulator/Config/config.json before changed=0 name
    name=$(language_name "${HOTEL_LANGUAGE:-en}")
    if [ "${HOTEL_LANGUAGE:-en}" = en ]; then
        rm -rf "$(language_dir)"
    elif fetch_language_pack; then
        ok "$name language pack downloaded and checked"
    elif [ "$(language_active)" = "$HOTEL_LANGUAGE" ]; then
        say "      ${yellow}$LANGUAGE_ERROR The hotel keeps the $name texts it had. Try again later: sudo plusemu-update --language $HOTEL_LANGUAGE${reset}"
    else
        say "      ${yellow}$LANGUAGE_ERROR The client stays English for now. Try again later: sudo plusemu-update --language $HOTEL_LANGUAGE${reset}"
    fi
    if [ "$(language_active)" != en ]; then language_product_data; fi
    language_client_config "$HOTEL_ROOT/client/configuration/renderer-config.json"
    if [ -f "$config" ]; then
        before=$(cat "$config")
        language_emulator_config "$config"
        if [ "$(cat "$config")" != "$before" ]; then changed=1; fi
    fi
    language_furni_names
    if [ "$NAMES_CHANGED" = 1 ]; then
        changed=1
        ok "Furniture names are now $(language_name "$FURNI_LANGUAGE") (names you edited were replaced)"
    fi
    if [ "$1" = 1 ] && [ "$changed" = 1 ] && systemctl is-active --quiet plusemu; then
        # The emulator reads these settings and builds the furniture data when it starts.
        systemctl restart plusemu
        wait_for_emulator || die "The emulator didn't start. See: journalctl -u plusemu -n 100"
        ok "The emulator restarted with the new language (players were disconnected)"
    fi
}

language_main() { # --language <code> on an installed hotel: switch its language and keep it in later updates
    MODE=update
    trap 'on_error $LINENO' ERR
    preflight 1
    if [ ! -f "$STATE_FILE" ] || [ ! -x "$HOTEL_ROOT/emulator/Plus Emulator" ]; then
        die "No hotel from the PlusEMU installer was found on this server. Install one first."
    fi
    exec 9> "$LOCK_FILE"
    flock -n 9 || die "An update or a backup is running. Try again in a few minutes."
    require_finished_update
    exec >> "$LOG" 2>&1
    local trace=${-//[^x]/}
    { set +x; } 2> /dev/null
    LOCAL=no AIR='' AIR_GAME_HOST='' REMOTE_DATABASE='' HOTEL_LANGUAGE='' HOTEL_THEME='' FURNI_LANGUAGE=en
    # shellcheck disable=SC1090
    . "$STATE_FILE"
    if [ -n "$trace" ]; then set -x; fi
    select_language "$HOTEL_LANGUAGE"
    save_state
    TOTAL_STEPS=1
    step "Switching the hotel to $(language_name "$HOTEL_LANGUAGE")"
    language_website
    language_apply 1
    say ""
    if [ "$(language_active)" = "$HOTEL_LANGUAGE" ]; then
        say "${green}${bold}✓ Your hotel is now $(language_name "$HOTEL_LANGUAGE").${reset} Players see it when they reload the hotel page."
    else
        say "${yellow}${bold}The language is saved as $(language_name "$HOTEL_LANGUAGE"), but the client texts are not in place yet.${reset}"
    fi
    say "  Updates keep this language. Catalogue pages and emulator messages stay as they are."
}

air_main() { # --with-air on an installed hotel: turn on the AIR client and keep it on in later updates
    MODE=update
    trap 'on_error $LINENO' ERR
    preflight 1
    if [ ! -f "$STATE_FILE" ] || [ ! -x "$HOTEL_ROOT/emulator/Plus Emulator" ]; then
        die "No hotel from the PlusEMU installer was found on this server. Install one first."
    fi
    exec 9> "$LOCK_FILE"
    flock -n 9 || die "An update or a backup is running. Try again in a few minutes."
    require_finished_update
    exec >> "$LOG" 2>&1
    local trace=${-//[^x]/} out=$HOTEL_ROOT/emulator config=$HOTEL_ROOT/emulator/Config/config.json before
    { set +x; } 2> /dev/null
    LOCAL=no AIR='' AIR_GAME_HOST='' REMOTE_DATABASE=
    # shellcheck disable=SC1090
    . "$STATE_FILE"
    if [ -n "$trace" ]; then set -x; fi
    AIR=yes
    save_state
    if ! air_supported "$out"; then
        die "Your PlusEMU version has no AIR client yet. The AIR client is now saved as on: run sudo plusemu-update, which installs the newest PlusEMU and sets up the AIR client."
    fi
    derive_settings
    TOTAL_STEPS=3
    sed -i '1s/^\xEF\xBB\xBF//' "$config"

    step "Setting up the AIR client"
    air_texts "$out" new
    air_key "$out" || die "Could not create the AIR client's handshake key. See $LOG"
    ok "Handshake key ready (an existing key is never replaced)"
    if ! is_local && [ -n "${PLUSEMU_CLOUDFLARE_TOKEN:-}" ]; then air_cloudflare; fi
    before=$(cat "$config")
    air_settings "$config"
    chown -R plusemu:plusemu "$out/Config"
    if [ "$(cat "$config")" != "$before" ]; then
        # The emulator reads these settings when it starts.
        systemctl restart plusemu
        wait_for_emulator || die "The emulator didn't start. See: journalctl -u plusemu -n 100"
        ok "The emulator restarted with the AIR client settings (players were disconnected)"
    fi

    step "Opening the AIR client to players"
    air_server || die "$AIR_ERROR"
    HEALTH_ALERTS=off DISCORD_WEBHOOK_NEW=0
    if [ -n "${DISCORD_WEBHOOK:-}" ]; then HEALTH_ALERTS=on; fi
    install_health_check

    step "Checking the AIR client"
    air_check || die "The AIR client does not work yet: $AIR_ERROR See $LOG and: journalctl -u plusemu -n 100"
    ok "air.json, the game data and port $AIR_PORT answer"
    air_summary
    say ""
}

# ---------------------------------------------------------------- health check

# Each check names its function, label, troubleshooting command and optional scope.
HEALTH_CHECKS=(
    "emulator|The emulator service|sudo journalctl -u plusemu -n 100"
    "camera|The camera service|sudo journalctl -u plusemu-camera -n 100|camera"
    "manager|Plus Manager|sudo journalctl -u plus-manager -n 100|manager"
    "game_port|The game connection (port 2096)|sudo journalctl -u plusemu -n 100"
    "api_port|The emulator API (port 8080)|sudo journalctl -u plusemu -n 100"
    "web_server|The web server (nginx)|sudo systemctl status nginx"
    "website|The website|sudo tail -n 50 /var/log/nginx/error.log"
    "database|The database (MariaDB)|sudo systemctl status mariadb"
    "disk|Free disk space|df -h $HOTEL_ROOT"
    "backup|The scheduled backup|sudo tail -n 20 $BACKUP_LOG"
    "certificate|The HTTPS certificate|sudo openssl x509 -in $SSL_DIR/cert.pem -noout -enddate|server"
    "cloudflare|The Cloudflare address refresh|sudo tail -n 20 $CLOUDFLARE_LOG|server"
    "air_launcher|The AIR client settings (air.json)|sudo journalctl -u plusemu -n 100|air"
    "air_gamedata|The AIR client game data|sudo journalctl -u plusemu -n 100|air"
    "air_port|The AIR client game port ($AIR_PORT)|sudo journalctl -u plusemu -n 100|air"
    "atom_rust|The website API (atom-rust, port 8100)|sudo journalctl -u atom-rust -n 100|rust"
    "atom_nuxt|The website pages (atom-nuxt, port 3100)|sudo journalctl -u atom-nuxt -n 100|rust"
    "redis|The website sessions and cache (Redis, port 6379)|sudo journalctl -u redis-server -n 100|redis"
)

port_answers() { # port_answers <port>: a program on this server accepts connections on that port
    timeout 5 bash -c ": > /dev/tcp/127.0.0.1/$1" 2> /dev/null
}

health_emulator() { systemctl is-active --quiet plusemu || { echo "The plusemu service is not running."; return 1; }; }
health_service() {
    systemctl is-active --quiet "$1" || { echo "The $1 service is not running."; return 1; }
    systemctl is-enabled --quiet "$1" || { echo "$1 will not start automatically after a restart."; return 1; }
    port_answers "$2" || { echo "The $1 service does not answer on port $2."; return 1; }
}
health_camera() { health_service plusemu-camera 3921; }
health_manager() { health_service plus-manager 8000; }
health_game_port() { port_answers 2096 || { echo "Nothing answers on port 2096."; return 1; }; }
health_api_port() { port_answers 8080 || { echo "Nothing answers on port 8080."; return 1; }; }
health_web_server() { systemctl is-active --quiet nginx || { echo "The nginx service is not running."; return 1; }; }

health_website() {
    local code
    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 -H "Host: $DOMAIN" http://127.0.0.1/) || true
    case $code in
        [234]??) return 0 ;;
        '' | 000) echo "$(site_url) does not answer on this server." ;;
        *) echo "$(site_url) answers with error $code on this server." ;;
    esac
    return 1
}

health_database() { [ "$(mariadb --protocol=socket -uroot -N -e 'SELECT 1' 2> /dev/null)" = 1 ] || { echo "MariaDB does not answer."; return 1; }; }

health_disk() {
    local free_mb
    free_mb=$(df -Pm "$HOTEL_ROOT" | awk 'NR == 2 {print $4}')
    [ "${free_mb:-0}" -gt 2048 ] || { echo "Only ${free_mb:-0} MB is free on the disk of $HOTEL_ROOT. Keep more than 2048 MB free."; return 1; }
}

health_backup() {
    local backup newest='' state=${STATE_FILE%/*}
    if [ -f "$state/r2.conf" ] && [ -z "$(find "$state" -maxdepth 1 \( -name r2.conf -o -name r2.last \) -mmin -720)" ]; then
        echo "No successful R2 upload in the last 12 hours."
        return 1
    fi
    for backup in "$NIGHTLY_ROOT"/[0-9]*; do
        [[ $backup != *.partial && -f $backup/database.sql.gz && -f $backup/hotel.tar.gz ]] || continue
        if [[ $backup -nt $newest ]]; then newest=$backup; fi
    done
    if [ -n "$newest" ] && [ -n "$(find "$newest" -maxdepth 0 -mmin -720)" ]; then return 0; fi
    # A new hotel has no backup before its first run.
    if [ -z "$newest" ] && [ -n "$(find "$BACKUP_COMMAND" -mmin -720 2> /dev/null)" ]; then return 0; fi
    echo "The newest scheduled backup in $NIGHTLY_ROOT is older than 12 hours."
    return 1
}

health_certificate() {
    openssl x509 -in "$SSL_DIR/cert.pem" -noout -checkend 2592000 > /dev/null 2>&1 ||
        { echo "The certificate in $SSL_DIR/cert.pem expires within 30 days, or cannot be read."; return 1; }
}

health_cloudflare() {
    local log line=''
    # The daily log rotation can leave the newest line in the rotated file.
    for log in "$CLOUDFLARE_LOG" "$CLOUDFLARE_LOG.1"; do
        line=$(grep -v '^[[:space:]]*$' "$log" 2> /dev/null | tail -n 1) || true
        if [ -n "$line" ]; then break; fi
    done
    if [ -z "$line" ]; then
        echo "The refresh never ran."
        return 1
    fi
    if [[ $line != *"HTTPS is accepted only from Cloudflare's"* ]]; then
        echo "The last refresh did not work: $line"
        return 1
    fi
    if [ -z "$(find "$log" -mmin -11520)" ]; then
        echo "The last refresh that worked is older than 8 days."
        return 1
    fi
}

health_air_launcher() {
    local out code
    out=$(curl -s --max-time 10 -H "Host: $DOMAIN" -w '\n%{http_code}' http://127.0.0.1/api/client/air.json) || true
    code=${out##*$'\n'}
    if [ "$code" = 200 ] && jq -e '(.game.host // "" | length > 0) and (.rsa.modulus // "" | length > 0) and (.client.url // "" | length > 0)' \
        <<< "${out%$'\n'*}" > /dev/null 2>&1; then
        return 0
    fi
    echo "$(site_url)/api/client/air.json does not give the game address, handshake key and client (HTTP ${code:-000})."
    return 1
}

health_air_gamedata() {
    local code
    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 -H "Host: $DOMAIN" http://127.0.0.1/gamedata/hashes) || true
    [ "$code" = 200 ] || { echo "$(site_url)/gamedata/hashes answers with HTTP ${code:-000}."; return 1; }
}

health_air_port() { port_answers 30000 || { echo "Nothing answers on port 30000."; return 1; }; }
health_atom_rust() { { systemctl is-active --quiet atom-rust && port_answers 8100; } || { echo "The atom-rust service does not answer on port 8100."; return 1; }; }
health_atom_nuxt() { { systemctl is-active --quiet atom-nuxt && port_answers 3100; } || { echo "The atom-nuxt service does not answer on port 3100."; return 1; }; }
health_redis() { { systemctl is-active --quiet redis-server && port_answers 6379; } || { echo "The redis-server service does not answer on port 6379."; return 1; }; }

json_string() { # json_string <text>: the text as a JSON string
    local text
    text=$(printf '%s' "$1" | tr -d '\001-\010\013-\037')
    text=${text//'\'/'\\'}
    text=${text//'"'/'\"'}
    text=${text//$'\n'/'\n'}
    printf '"%s"' "${text//$'\t'/ }"
}

discord_send() { # discord_send <webhook> <text>: prints the reason when Discord did not take the message
    local body out code
    body=$(printf '{"username": "PlusEMU", "content": %s, "allowed_mentions": {"parse": []}}' "$(json_string "$2")")
    # The webhook reaches curl on its input, never on its command line.
    out=$(curl -sS -o /dev/null -w '\n%{http_code}' --max-time 15 -H 'Content-Type: application/json' --data-binary "$body" -K - <<< "url = \"$1\"" 2>&1) || true
    code=${out##*$'\n'}
    case $code in
        2??) return 0 ;;
        '' | 000) echo "Discord could not be reached (${out%%$'\n'*})." ;;
        *) echo "Discord answered with HTTP status $code. Check that the webhook still exists." ;;
    esac
    return 1
}

# The plusemu-health command. Discord hears about every check that starts or stops failing, once.
health_check() {
    local entry name label look scope reason now changes='' short='' count=0 sent=1 failed=()
    local -A was=()
    DOMAIN='' HOTEL_NAME=PlusEMU DISCORD_WEBHOOK='' LOCAL=no AIR='' BACKEND=php
    # shellcheck disable=SC1090
    . "$STATE_FILE"
    now=$(date '+%F %T')
    # An update stops the emulator for a while, and an installer run restarts services.
    if ! flock -n "$LOCK_FILE" true 2> /dev/null; then
        echo "$now Skipped: an update, a backup or the installer is running."
        return 0
    fi
    if [ -f "$HEALTH_STATE" ]; then
        while read -r name; do if [ -n "$name" ]; then was[$name]=1; fi; done < "$HEALTH_STATE"
    fi
    for entry in "${HEALTH_CHECKS[@]}"; do
        IFS='|' read -r name label look scope <<< "$entry"
        if [ "$scope" = camera ] && [ ! -f "$HOTEL_ROOT/emulator/CameraRenderer/server.mjs" ]; then continue; fi
        if [ "$scope" = manager ] && [ ! -f "$MANAGER_DIR/.plusemu-installer" ]; then continue; fi
        if [ "$scope" = server ] && is_local; then continue; fi
        if [ "$scope" = air ] && [ "$AIR" != yes ]; then continue; fi
        if [ "$scope" = rust ] && [ "$BACKEND" != rust ]; then continue; fi
        if [ "$scope" = redis ] && { [ "$BACKEND" != rust ] || ! grep -qx 'SESSION_DRIVER="redis"' "$HOTEL_ROOT/atom-rust/.env" 2> /dev/null; }; then continue; fi
        count=$((count + 1))
        if reason=$("health_$name" 2>&1); then
            if [ -n "${was[$name]:-}" ]; then changes+="✅ $label works again."$'\n' short+="✅ $label works again."$'\n'; fi
            continue
        fi
        failed+=("$name")
        echo "$now PROBLEM: $label: $reason Look at it with: $look"
        if [ -z "${was[$name]:-}" ]; then
            changes+="❌ $label does not work. $reason Look at it with: \`$look\`"$'\n'
            short+="❌ $label does not work."$'\n'
        fi
    done
    if [ "${#failed[@]}" = 0 ]; then
        echo "$now OK: all $count checks passed."
    else
        echo "$now ${#failed[@]} of $count checks failed."
    fi
    # Discord takes at most 2000 characters, so a long list names the checks only.
    if [ "${#changes}" -gt 1800 ]; then changes="$short"$'\n'"Run sudo plusemu-health on the server to see why."; fi
    if [ -n "$changes" ] && [ -n "$DISCORD_WEBHOOK" ]; then
        if reason=$(discord_send "$DISCORD_WEBHOOK" "**$HOTEL_NAME** health check"$'\n'"$changes"); then
            echo "$now Told Discord what changed."
        else
            sent=0
            echo "$now Could not tell Discord what changed: $reason The next run tries again."
        fi
    fi
    # After a failed message, the old state stays, so the next run sends the same changes.
    if [ "$sent" = 1 ]; then
        install -d -m 700 "$(dirname "$HEALTH_STATE")"
        if [ "${#failed[@]}" = 0 ]; then : > "$HEALTH_STATE"; else printf '%s\n' "${failed[@]}" > "$HEALTH_STATE"; fi
    fi
    [ "${#failed[@]}" = 0 ]
}

write_health_command() {
    local entry functions=(is_local site_url port_answers health_service json_string discord_send health_check)
    for entry in "${HEALTH_CHECKS[@]}"; do functions+=("health_${entry%%|*}"); done
    mkdir -p "$(dirname "$HEALTH_COMMAND")" "$(dirname "$HEALTH_CRON")"
    {
        echo '#!/usr/bin/env bash'
        echo '# Installed by the PlusEMU installer. Cron runs it every 5 minutes; run it by hand with: sudo plusemu-health'
        echo 'set -Eeuo pipefail'
        echo 'shopt -u patsub_replacement 2> /dev/null || true'
        echo 'PATH=$PATH:/usr/local/sbin:/usr/sbin:/sbin'
        declare -p STATE_FILE HOTEL_ROOT MANAGER_DIR NIGHTLY_ROOT BACKUP_COMMAND SSL_DIR CLOUDFLARE_LOG LOCK_FILE HEALTH_STATE HEALTH_LOG HEALTH_CHECKS
        declare -f "${functions[@]}"
        echo 'health_check 2>&1 | tee -a "$HEALTH_LOG"'
    } > "$HEALTH_COMMAND"
    chmod 700 "$HEALTH_COMMAND"
}

install_health_check() {
    local reason
    write_health_command
    echo "*/5 * * * * root $HEALTH_COMMAND > /dev/null 2>&1" > "$HEALTH_CRON"
    ok "Health check every 5 minutes (log: $HEALTH_LOG, run it now: sudo plusemu-health)"
    if is_local; then return; fi
    if [ "${HEALTH_ALERTS:-off}" = off ]; then
        say "      Discord alerts are off. To turn them on, run the installer again with PLUSEMU_DISCORD_WEBHOOK=<webhook URL>."
        return
    fi
    if [ "${DISCORD_WEBHOOK_NEW:-0}" = 1 ]; then
        local trace=${-//[^x]/}
        { set +x; } 2> /dev/null
        if reason=$(discord_send "$DISCORD_WEBHOOK" "✅ Health alerts for **$HOTEL_NAME** are on. You get a message here when something is wrong with your hotel, and when it works again."); then
            DISCORD_WEBHOOK_NEW=0
        else
            say "      ${yellow}Could not send the first message to Discord: $reason The health check still runs. Check the webhook, then run the installer again.${reset}"
        fi
        if [ -n "$trace" ]; then set -x; fi
    fi
    ok "Discord alerts are on. To change the webhook, run the installer again with PLUSEMU_DISCORD_WEBHOOK=<new URL> (or off)"
}

# ---------------------------------------------------------------- CrowdSec

crowdsec_bans_ssh() {
    [ "${CROWDSEC:-}" = yes ] && systemctl is-active --quiet crowdsec && systemctl is-active --quiet crowdsec-firewall-bouncer
}

# CrowdSec never bans Cloudflare's edges or this server: a firewall ban on an edge would cut off real players.
# The ranges are the ones nginx trusts (cloudflare-real-ip.conf). Fails when the file stays the same.
crowdsec_whitelist() {
    local range ips=() cidrs=() conf
    for range in $(awk '$1 == "set_real_ip_from" {sub(";", "", $2); print $2}' "$REAL_IP_CONF"); do
        if [[ $range == */* ]]; then cidrs+=("$range"); else ips+=("$range"); fi
    done
    conf=$(
        echo "# Written by the PlusEMU installer and plusemu-cloudflare-ips."
        echo "name: plusemu/cloudflare-whitelist"
        echo "description: \"Never ban Cloudflare's edges or this server\""
        echo "whitelist:"
        echo "  reason: \"Cloudflare edge or this server\""
        echo "  ip:"
        for range in 127.0.0.1 ::1 "${ips[@]}"; do echo "    - \"$range\""; done
        if [ "${#cidrs[@]}" -gt 0 ]; then
            echo "  cidr:"
            for range in "${cidrs[@]}"; do echo "    - \"$range\""; done
        fi
    )
    [ "$(cat "$CROWDSEC_WHITELIST" 2> /dev/null)" != "$conf" ] || return 1
    mkdir -p "$(dirname "$CROWDSEC_WHITELIST")"
    printf '%s\n' "$conf" > "$CROWDSEC_WHITELIST"
}

install_crowdsec() { # fails when CrowdSec or its firewall bouncer could not be set up
    local file
    install -d -m 755 "$(dirname "$CROWDSEC_KEYRING")" "$CROWDSEC_DIR/acquis.d" || return 1
    curl -fsSL "$CROWDSEC_REPO/gpgkey" | gpg --dearmor > "$CROWDSEC_KEYRING.new" && mv "$CROWDSEC_KEYRING.new" "$CROWDSEC_KEYRING" || return 1
    echo "deb [signed-by=$CROWDSEC_KEYRING] $CROWDSEC_REPO/any any main" > "$CROWDSEC_SOURCES"
    # Ubuntu ships an old CrowdSec; this keeps the one from CrowdSec's own repository.
    printf 'Package: *\nPin: release o=packagecloud.io/crowdsec/crowdsec,a=any,n=any,c=main\nPin-Priority: 1001\n' > "$CROWDSEC_PIN"
    # The package starts CrowdSec, so its port is set first. The bouncers read the port from it.
    printf 'api:\n  server:\n    listen_uri: %s\n' "$CROWDSEC_LAPI" > "$CROWDSEC_DIR/config.yaml.local"
    apt-get update || return 1
    apt-get install -y crowdsec crowdsec-firewall-bouncer-iptables || return 1
    for file in "$CROWDSEC_DIR/local_api_credentials.yaml" "$CROWDSEC_DIR"/bouncers/*.yaml "$CROWDSEC_DIR"/bouncers/*.conf; do
        if [ -f "$file" ]; then sed -i "s#127.0.0.1:8080#$CROWDSEC_LAPI#g; s#localhost:8080#$CROWDSEC_LAPI#g" "$file"; fi
    done
    cscli hub update && cscli hub upgrade || return 1
    cscli collections install crowdsecurity/sshd crowdsecurity/nginx crowdsecurity/base-http-scenarios crowdsecurity/http-cve || return 1
    # The same file names as CrowdSec's own setup, so a package upgrade replaces them instead of reading the logs twice.
    printf '# Written by the PlusEMU installer.\nfilenames:\n  - /var/log/nginx/access.log\n  - /var/log/nginx/error.log\nlabels:\n  type: nginx\n' > "$CROWDSEC_DIR/acquis.d/nginx.yaml"
    printf '# Written by the PlusEMU installer.\nsource: journalctl\njournalctl_filter:\n  - "_SYSTEMD_UNIT=ssh.service"\nlabels:\n  type: syslog\n' > "$CROWDSEC_DIR/acquis.d/sshd.yaml"
    crowdsec_whitelist || true
    systemctl enable crowdsec crowdsec-firewall-bouncer && systemctl restart crowdsec && systemctl restart crowdsec-firewall-bouncer || return 1
}

install_nginx_bouncer() {
    if ! apt-cache show libnginx-mod-http-lua > /dev/null 2>&1; then
        say "      ${yellow}This nginx has no Lua module, so CrowdSec cannot block visitors on the website. It still blocks attackers at the firewall.${reset}"
        return
    fi
    if apt-get install -y crowdsec-nginx-bouncer && nginx -t; then
        systemctl reload nginx
        ok "CrowdSec blocks banned visitors on the website by their real address (nginx bouncer)"
        return
    fi
    # The website matters more than the bouncer.
    apt-get purge -y crowdsec-nginx-bouncer || true
    rm -f "$CROWDSEC_NGINX_CONF"
    nginx -t && systemctl reload nginx
    say "      ${yellow}nginx did not accept the CrowdSec nginx bouncer, so it was removed. CrowdSec still blocks attackers at the firewall. See $LOG.${reset}"
}

setup_crowdsec() {
    if [ "${CROWDSEC:-}" = no ] && command -v cscli > /dev/null; then
        say "      CrowdSec stays installed but is no longer managed. Remove it with: sudo apt purge crowdsec crowdsec-firewall-bouncer-iptables crowdsec-nginx-bouncer"
    fi
    if [ "$GUIDE_MODE" != advanced ] || [ "${CROWDSEC:-}" != yes ]; then return; fi
    if ! install_crowdsec; then
        say "      ${yellow}CrowdSec could not be installed (see $LOG). fail2ban keeps protecting SSH. Run the installer again to try again.${reset}"
        return
    fi
    ok "CrowdSec reads the SSH and nginx logs, bans attackers and uses the shared blocklist (see the bans: sudo cscli decisions list)"
    install_nginx_bouncer
}

secure_server() {
    # A local install changes nothing on the PC outside the hotel: no SSH, fail2ban, updates, restarts or network settings.
    if is_local; then
        step "Setting up the hotel's logs, backups and health checks"
        rotate_logs
        install_backup_command
        install_health_check
        return
    fi
    step "Securing the server (SSH, failed logins, updates, logs, backups and health checks)"
    setup_crowdsec
    protect_ssh_logins
    harden_ssh
    install_security_updates
    tune_network
    rotate_logs
    install_backup_command
    install_health_check
}

# ---------------------------------------------------------------- Cloudflare API setup

# Each step: the function, the token permission it needs, and its name in messages.
CLOUDFLARE_STEPS=(
    "cloudflare_dns|Zone / DNS / Edit|DNS records"
    "cloudflare_certificate|Zone / SSL and Certificates / Edit|origin certificate"
    "cloudflare_settings|Zone / Zone Settings / Edit|SSL/TLS and security settings"
    "cloudflare_bot_fight_mode|Zone / Bot Management / Edit|Bot Fight Mode"
    "cloudflare_rate_limit|Zone / Zone WAF / Edit|rate limiting rule"
    "cloudflare_firewall_rules|Zone / Zone WAF / Edit|firewall rules"
)

cf_api() { # cf_api <method> <path> [JSON body]: sets CF_STATUS, CF_BODY and CF_ERROR; fails unless Cloudflare reports success
    local out errors args=(-sS --fail-with-body --max-time 30 -X "$1" -H 'Content-Type: application/json' -w '\n%{http_code}')
    if [ -n "${3:-}" ]; then args+=(--data-binary "$3"); fi
    errors=$(mktemp)
    # The token reaches curl through a pipe, never on its command line or in a file.
    out=$(curl "${args[@]}" -H @<(printf 'Authorization: Bearer %s\n' "$CLOUDFLARE_TOKEN") "$CF_API$2" 2> "$errors") || true
    CF_STATUS=${out##*$'\n'}
    CF_BODY=${out%"$CF_STATUS"}
    CF_ERROR=$(jq -r '[.errors[]?.message] | join(" ")' <<< "$CF_BODY" 2> /dev/null || true)
    if [ -z "$CF_ERROR" ]; then CF_ERROR=$(head -c 300 "$errors"); fi
    rm -f "$errors"
    echo "Cloudflare: $1 $2 -> ${CF_STATUS:-no answer}"
    [[ $CF_STATUS == 2?? ]] && [ "$(jq -r '.success' <<< "$CF_BODY" 2> /dev/null)" = true ]
}

cloudflare_fail() { CF_STATUS=local CF_ERROR=$1; return 1; }

cloudflare_dns() {
    local names=("$DOMAIN" "www.$DOMAIN")
    if [ "$WS_HOST" != "$DOMAIN" ] && [ "$WS_HOST" != "www.$DOMAIN" ]; then names+=("$WS_HOST"); fi
    cloudflare_proxy_dns "${names[@]}" || return 1
    # Plus Manager needs only Zone Read and DNS Edit, so a later failed step must not cost it this working token.
    if [ "${INSTALL_MANAGER:-no}" = yes ]; then manager_token=$CLOUDFLARE_TOKEN; fi
    ok "DNS: ${names[*]} point to $SERVER_IP through Cloudflare (proxied)"
    if [ "${AIR_READY:-0}" = 1 ]; then cloudflare_game_dns || return 1; fi
}

# Registrars point a new domain's www at their parking page. Cloudflare copies that record when it scans the domain.
CLOUDFLARE_PARKING='["parkingpage.namecheap.com", "pixie.porkbun.com", "uixie.porkbun.com"]'

cloudflare_proxy_dns() {
    local host record records
    for host in "$@"; do
        cf_api GET "/zones/$CF_ZONE/dns_records?name=$host&per_page=100" || return 1
        if [ "$host" = "manager.$DOMAIN" ] && jq -e --arg ip "$SERVER_IP" '
            .result | any(.type == "AAAA" or .type == "CNAME" or (.type == "A" and .content != $ip))
        ' <<< "$CF_BODY" > /dev/null; then
            cloudflare_fail "Another address already uses $host. Check its Cloudflare records before you retry."
            return 1
        fi
        record=$(jq -c --arg domain "$DOMAIN" '[.result[] | select(.type == "CNAME" and ((.content | ascii_downcase | rtrimstr(".")) as $target |
            $target == $domain or any($parking[]; . == $target)))] | first // empty' --argjson parking "$CLOUDFLARE_PARKING" <<< "$CF_BODY")
        if [ -n "$record" ]; then
            records=$(jq -c --arg id "$(jq -r .id <<< "$record")" '.result |= map(select(.id != $id))' <<< "$CF_BODY")
            cf_api DELETE "/zones/$CF_ZONE/dns_records/$(jq -r .id <<< "$record")" || return 1
            ok "Replaced the CNAME record of $host ($(jq -r .content <<< "$record")) with an A record"
            CF_BODY=$records
        fi
        if jq -e '.result | any(.type == "CNAME")' <<< "$CF_BODY" > /dev/null; then
            cloudflare_fail "$host has a CNAME record. Delete it in Cloudflare (DNS > Records) and run the installer again."
            return 1
        fi
        if jq -e '.result | any(.type == "AAAA")' <<< "$CF_BODY" > /dev/null; then
            say "      ${yellow}$host also has an AAAA (IPv6) record. If it does not point to this server, delete it in Cloudflare (DNS > Records).${reset}"
        fi
        case $(jq '[.result[] | select(.type == "A")] | length' <<< "$CF_BODY") in
            0) cf_api POST "/zones/$CF_ZONE/dns_records" "$(jq -nc --arg name "$host" --arg ip "$SERVER_IP" '{type: "A", name: $name, content: $ip, proxied: true, ttl: 1}')" || return 1 ;;
            1)
                record=$(jq -c '.result[] | select(.type == "A")' <<< "$CF_BODY")
                if [ "$(jq -r '"\(.content) \(.proxied)"' <<< "$record")" != "$SERVER_IP true" ]; then
                    cf_api PATCH "/zones/$CF_ZONE/dns_records/$(jq -r .id <<< "$record")" "$(jq -nc --arg ip "$SERVER_IP" '{content: $ip, proxied: true}')" || return 1
                fi
                ;;
            *)
                cloudflare_fail "$host has more than one A record. Keep only one in Cloudflare (DNS > Records) and run the installer again."
                return 1
                ;;
        esac
    done
}

# The AIR client's game connection is plain TCP, which Cloudflare's proxy does not carry, so this record is DNS only.
cloudflare_game_dns() { # sets AIR_GAME_HOST to game.<domain> once its A record points to this server
    local host=game.$DOMAIN record
    if [ "${WS_HOST:-}" = "$host" ]; then
        AIR_GAME_HOST=''
        save_state
        say "  $host stays proxied for the WebSocket. AIR will use the server IP."
        return 0
    fi
    cf_api GET "/zones/$CF_ZONE/dns_records?name=$host&per_page=100" || return 1
    if jq -e '.result | any(.type == "CNAME")' <<< "$CF_BODY" > /dev/null; then
        cloudflare_fail "$host has a CNAME record. Delete it in Cloudflare (DNS > Records) and run the installer again."
        return 1
    fi
    case $(jq '[.result[] | select(.type == "A")] | length' <<< "$CF_BODY") in
        0) cf_api POST "/zones/$CF_ZONE/dns_records" "$(jq -nc --arg name "$host" --arg ip "$SERVER_IP" '{type: "A", name: $name, content: $ip, proxied: false, ttl: 1}')" || return 1 ;;
        1)
            record=$(jq -c '.result[] | select(.type == "A")' <<< "$CF_BODY")
            if [ "$(jq -r '"\(.content) \(.proxied)"' <<< "$record")" != "$SERVER_IP false" ]; then
                cf_api PATCH "/zones/$CF_ZONE/dns_records/$(jq -r .id <<< "$record")" "$(jq -nc --arg ip "$SERVER_IP" '{content: $ip, proxied: false}')" || return 1
            fi
            ;;
        *)
            cloudflare_fail "$host has more than one A record. Keep only one in Cloudflare (DNS > Records) and run the installer again."
            return 1
            ;;
    esac
    AIR_GAME_HOST=$host
    save_state
    ok "DNS: $host points to $SERVER_IP without Cloudflare's proxy (the AIR client's game port)"
}

origin_certificate_valid() { # origin_certificate_valid <cert> <key> <Origin CA root>: signed by Cloudflare, for every hotel name, valid 30 more days
    local host
    [ -s "$1" ] && [ -s "$2" ] || return 1
    openssl x509 -in "$1" -noout -checkend 2592000 > /dev/null || return 1
    for host in "$DOMAIN" "www.$DOMAIN" "$WS_HOST"; do
        openssl verify -CAfile "$3" -purpose sslserver -verify_hostname "$host" "$1" > /dev/null 2>&1 || return 1
    done
    [ "$(openssl pkey -in "$2" -pubout 2> /dev/null)" = "$(openssl x509 -in "$1" -pubkey -noout)" ]
}

certificate_expiry() { date -u -d "$(openssl x509 -in "$1" -noout -enddate | cut -d= -f2)" +%Y-%m-%d; }

cloudflare_certificate() {
    local work backup hosts=("$DOMAIN" "*.$DOMAIN")
    # The wildcard covers one level below the domain only.
    if [[ $WS_HOST == *."$DOMAIN" && ${WS_HOST%."$DOMAIN"} == *.* ]]; then hosts+=("$WS_HOST"); fi
    work=$(mktemp -d)
    if ! curl -fsS --max-time 20 "$ORIGIN_CA_ROOT_URL" -o "$work/root.pem" || ! openssl x509 -in "$work/root.pem" -noout 2> /dev/null; then
        rm -rf "$work"
        cloudflare_fail "Could not download Cloudflare's Origin CA root certificate. Try again later."
        return 1
    fi
    if origin_certificate_valid "$SSL_DIR/cert.pem" "$SSL_DIR/key.pem" "$work/root.pem"; then
        rm -rf "$work"
        CLOUDFLARE_CERT_EXPIRES=$(certificate_expiry "$SSL_DIR/cert.pem")
        ok "Origin certificate: already installed, valid until $CLOUDFLARE_CERT_EXPIRES"
        return 0
    fi
    # The private key is made here and never leaves the server; Cloudflare only signs the request.
    if ! openssl req -new -newkey rsa:2048 -nodes -keyout "$work/key.pem" -out "$work/request.csr" -subj "/CN=$DOMAIN" 2> /dev/null; then
        rm -rf "$work"
        cloudflare_fail "openssl could not create the certificate request."
        return 1
    fi
    if ! cf_api POST /certificates "$(jq -nc --rawfile csr "$work/request.csr" '{hostnames: $ARGS.positional, requested_validity: 5475, request_type: "origin-rsa", csr: $csr}' --args "${hosts[@]}")"; then
        rm -rf "$work"
        return 1
    fi
    jq -r '.result.certificate' <<< "$CF_BODY" > "$work/cert.pem"
    if ! origin_certificate_valid "$work/cert.pem" "$work/key.pem" "$work/root.pem"; then
        rm -rf "$work"
        cloudflare_fail "The certificate from Cloudflare did not pass the checks, so the current certificate stays."
        return 1
    fi
    backup=$(mktemp -d "$SSL_DIR/backup.XXXXXX")
    cp -p "$SSL_DIR/cert.pem" "$SSL_DIR/key.pem" "$backup/"
    if install -m 600 "$work/key.pem" "$SSL_DIR/key.pem" && install -m 644 "$work/cert.pem" "$SSL_DIR/cert.pem" &&
        nginx -t && systemctl reload nginx; then
        rm -rf "$work"
        CLOUDFLARE_CERT_EXPIRES=$(certificate_expiry "$SSL_DIR/cert.pem")
        ok "Origin certificate installed, valid until $CLOUDFLARE_CERT_EXPIRES (previous one saved in $backup)"
        return 0
    fi
    cp -p "$backup/cert.pem" "$backup/key.pem" "$SSL_DIR/"
    nginx -t && systemctl reload nginx
    rm -rf "$work"
    cloudflare_fail "nginx did not accept the new certificate, so the previous one is back. See $LOG."
}

cloudflare_settings() {
    local setting
    # Full (strict) comes after the certificate step, so Cloudflare never meets the self-signed one.
    for setting in ssl=strict always_use_https=on websockets=on min_tls_version=1.2 browser_check=on; do
        cf_api PATCH "/zones/$CF_ZONE/settings/${setting%%=*}" "$(jq -nc --arg value "${setting#*=}" '{value: $value}')" || return 1
    done
    # The security level also switches Under Attack mode, which the owner may have turned on.
    cf_api GET "/zones/$CF_ZONE/settings/security_level" || return 1
    if [ "$(jq -r .result.value <<< "$CF_BODY")" != under_attack ]; then
        cf_api PATCH "/zones/$CF_ZONE/settings/security_level" '{"value":"medium"}' || return 1
    fi
    ok "SSL/TLS: Full (strict), Always Use HTTPS, TLS 1.2 or newer, WebSockets, Browser Integrity Check, security level medium"
}

cloudflare_bot_fight_mode() {
    cf_api PUT "/zones/$CF_ZONE/bot_management" '{"fight_mode":true}' || return 1
    ok "Bot Fight Mode on"
}

cloudflare_rules() { # cloudflare_rules <phase> <rule JSON>...: adds each rule, or updates the rule with the same description
    local phase=$1 ruleset rule id
    shift
    if ! cf_api GET "/zones/$CF_ZONE/rulesets/phases/$phase/entrypoint"; then
        [ "$CF_STATUS" = 404 ] || return 1
        cf_api PUT "/zones/$CF_ZONE/rulesets/phases/$phase/entrypoint" "$(printf '%s\n' "$@" | jq -s '{rules: .}')"
        return
    fi
    ruleset=$(jq -r .result.id <<< "$CF_BODY")
    local rules=$CF_BODY
    for rule in "$@"; do
        id=$(jq -r --arg description "$(jq -r .description <<< "$rule")" 'first(.result.rules[]? | select(.description == $description) | .id) // empty' <<< "$rules")
        if [ -n "$id" ]; then
            cf_api PATCH "/zones/$CF_ZONE/rulesets/$ruleset/rules/$id" "$rule" || return 1
        else
            cf_api POST "/zones/$CF_ZONE/rulesets/$ruleset/rules" "$rule" || return 1
        fi
    done
}

cloudflare_rate_limit() {
    # The Free plan counts by path and IP only, over 10 seconds, so opening these pages counts too.
    local expression='(http.request.uri.path in {"/login" "/register" "/forgot-password" "/two-factor-challenge" "/housekeeping/login"} or http.request.uri.path wildcard "/reset-password/*")'
    cloudflare_rules http_ratelimit "$(jq -nc --arg expression "$expression" '{description: "PlusEMU: limit sign-in and registration", expression: $expression, action: "block", enabled: true,
        ratelimit: {characteristics: ["cf.colo.id", "ip.src"], period: 10, requests_per_period: 10, mitigation_timeout: 10}}')" || return 1
    ok "Rate limit: 10 sign-in, registration and password reset requests per 10 seconds per visitor"
}

cloudflare_firewall_rules() {
    local game housekeeping
    game="(http.host eq \"$WS_HOST\" and http.request.uri.path eq \"$WS_PATH\" and not any(http.request.headers[\"origin\"][*] eq \"https://$DOMAIN\"))"
    housekeeping="(http.host eq \"$DOMAIN\" and (http.request.uri.path eq \"/housekeeping\" or http.request.uri.path wildcard \"/housekeeping/*\"))"
    cloudflare_rules http_request_firewall_custom \
        "$(jq -nc --arg expression "$game" '{description: "PlusEMU: game connection only from the hotel website", expression: $expression, action: "block", enabled: true}')" \
        "$(jq -nc --arg expression "$housekeeping" '{description: "PlusEMU: check visitors before housekeeping", expression: $expression, action: "managed_challenge", enabled: true}')" || return 1
    ok "Firewall rules: the game connects only from https://$DOMAIN, and housekeeping visitors get a Cloudflare check first"
}

cloudflare_setup() { # runs every step with CLOUDFLARE_TOKEN; on failure CLOUDFLARE_ERROR says what failed
    local entry name permission label
    if [ "$WS_HOST" != "$DOMAIN" ] && [[ $WS_HOST != *."$DOMAIN" ]]; then
        CLOUDFLARE_ERROR="The game connection uses another domain ($WS_HOST), so the installer cannot set it up. Follow the manual steps in the guide."
        return 1
    fi
    if ! cf_api GET /user/tokens/verify; then
        CLOUDFLARE_ERROR="Cloudflare did not accept the token. Copy it again from My Profile > API Tokens. Cloudflare said: $CF_ERROR"
        return 1
    fi
    if ! cf_api GET "/zones?name=$DOMAIN"; then
        CLOUDFLARE_ERROR="Could not look up $DOMAIN. The token needs the permission Zone / Zone / Read. Cloudflare said: $CF_ERROR"
        return 1
    fi
    CF_ACCOUNT=$(jq -r '.result[0].account.id // empty' <<< "$CF_BODY")
    CF_ZONE=$(jq -r '.result[0].id // empty' <<< "$CF_BODY")
    if [ -z "$CF_ZONE" ]; then
        CLOUDFLARE_ERROR="Cloudflare has no site $DOMAIN that this token can use. Add the site to Cloudflare and change the nameservers (guide steps 1 and 2). Check that the token's Zone Resources include $DOMAIN."
        return 1
    fi
    if [ "$(jq -r '.result[0].status' <<< "$CF_BODY")" != active ]; then
        say "      ${yellow}Cloudflare still waits for the nameserver change of $DOMAIN. The settings work as soon as Cloudflare shows the site as Active.${reset}"
    fi
    for entry in "${CLOUDFLARE_STEPS[@]}"; do
        IFS='|' read -r name permission label <<< "$entry"
        if ! "$name"; then
            case $CF_STATUS in
                401 | 403) CLOUDFLARE_ERROR="The $label step failed: the token lacks the permission $permission. Add it in My Profile > API Tokens > Edit, then try again. Cloudflare said: $CF_ERROR" ;;
                local) CLOUDFLARE_ERROR="The $label step failed: $CF_ERROR" ;;
                *) CLOUDFLARE_ERROR="The $label step failed. Cloudflare said: ${CF_ERROR:-no answer}" ;;
            esac
            return 1
        fi
    done
}

read_secret() { # read_secret <variable> <question>: a hidden answer from the terminal; fails without one
    local answer
    [ "${PLUSEMU_YES:-0}" != 1 ] || return 1
    activity_pause
    printf '  %s: ' "$2" >&3
    if ! IFS= read -rs answer < "$TTY" 2> /dev/null; then
        activity_resume
        return 1
    fi
    printf '\n' >&3
    printf -v "$1" '%s' "${answer//[[:space:]]/}"
    activity_resume
}

open_guide() {
    say "  Your setup guide: ${bold}${cyan}$1${reset}"
    if [ "${PLUSEMU_YES:-0}" != 1 ] && [ -z "${SSH_CONNECTION:-}" ] && [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ] &&
        [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != root ] && command -v xdg-open >/dev/null; then
        runuser -u "$SUDO_USER" -- xdg-open "$1" </dev/null >/dev/null 2>&1 3>&- 9>&- &
    fi
}

connect_cloudflare() {
    step "Connecting your hotel to Cloudflare"
    # A trace (bash -x) would print the token, so it stays off until the token is gone.
    local trace=${-//[^x]/} token question retry
    { set +x; } 2> /dev/null
    token=${PLUSEMU_CLOUDFLARE_TOKEN:-}
    unset PLUSEMU_CLOUDFLARE_TOKEN
    CLOUDFLARE_ERROR=
    open_guide "http://$SERVER_IP/$GUIDE_TOKEN/"
    say "  To let the installer set up Cloudflare for you, follow the guide's section \"Connect Cloudflare automatically\"."
    local use_r2=no
    if [ "${1:-no}" = yes ]; then choose_backups; fi
    question="Paste your Cloudflare API token, or press Enter to skip and follow the manual steps in the guide"
    if [ "${CLOUDFLARE_SETUP:-}" = "done" ]; then
        say "  Cloudflare is already connected."
        question="Press Enter to keep it, or paste a token to run it again"
    fi
    while [ -n "$token" ] || read_secret token "$question"; do
        [ -n "$token" ] || break
        CLOUDFLARE_TOKEN=$token
        CLOUDFLARE_ERROR=
        if cloudflare_setup; then
            if [ "${INSTALL_MANAGER:-no}" = yes ]; then manager_token=$CLOUDFLARE_TOKEN; fi
            CLOUDFLARE_SETUP="done"
            save_state
            if [ "$use_r2" = yes ] && [ -n "$CF_ACCOUNT" ]; then
                provision_r2 "$CF_ACCOUNT" || say "  R2 setup failed."
            fi
            ok "Cloudflare is connected. Reload the setup guide to see what was set up."
            break
        fi
        say "      ${yellow}$CLOUDFLARE_ERROR${reset}"
        token=
        question="Fix it and press Enter to try again, paste a new token, or type skip"
        read_secret retry "$question" || break
        case $retry in
            skip) break ;;
            '') token=$CLOUDFLARE_TOKEN ;;
            *) token=$retry ;;
        esac
    done
    unset CLOUDFLARE_TOKEN token retry
    if [ "$use_r2" = yes ] && [ ! -f "${STATE_FILE%/*}/r2.conf" ]; then
        say "  Backups stay local. Retry with: sudo plusemu-update --setup-backups"
    fi
    if [ -n "$trace" ]; then set -x; fi
    if [ -n "$CLOUDFLARE_ERROR" ] && [ "${CLOUDFLARE_SETUP:-}" = "done" ]; then
        say "      ${yellow}The earlier Cloudflare setup stays as it was.${reset}"
    elif [ -n "$CLOUDFLARE_ERROR" ]; then
        say "      ${yellow}The installer did not finish the Cloudflare setup. Follow the manual steps in the guide.${reset}"
    elif [ "${CLOUDFLARE_SETUP:-}" != "done" ]; then
        say "      Skipped. Follow the manual steps in the guide."
    fi
    render_guide
}

html_escape() { local text=${1//&/&amp;}; text=${text//</&lt;}; text=${text//>/&gt;}; printf '%s' "${text//\"/&quot;}"; }

start_all_command() { # the command that starts every service of the hotel by hand
    local services="mariadb nginx php$PHP-fpm plusemu"
    if [ -f "$UNIT_DIR/plusemu-camera.service" ]; then services+=" plusemu-camera"; fi
    if rust_on; then services+=" redis-server atom-rust atom-nuxt"; fi
    if [ -f "$UNIT_DIR/plus-manager.service" ] || [ "${INSTALL_MANAGER:-no}" = yes ]; then services+=" plus-manager"; fi
    printf 'sudo systemctl start %s' "$services"
}

write_guide() {
    step "Writing your setup guide"
    render_guide
    ok "Guide written"
}

# shellcheck disable=SC2034 # the {{KEY}} values are read by render() through ${!key}
render_guide() { # the guide in its manual form, or in its connected form after the Cloudflare step
    mkdir -p "$HOTEL_ROOT/setup-guide"
    CREDENTIALS_FILE=$STATE_FILE
    RESTART_COMMAND="sudo systemctl restart plusemu"
    LOG_COMMAND="sudo journalctl -u plusemu -f"
    START_ALL_COMMAND=$(start_all_command)
    if is_local; then
        CREDENTIALS_COMMAND="sudo cat $STATE_FILE"
        START_COMMAND="sudo systemctl start plusemu" STOP_COMMAND="sudo systemctl stop plusemu"
        STOP_ALL_COMMAND=${START_ALL_COMMAND/systemctl start/systemctl stop}
        HEALTH_RUN="sudo plusemu-health" UPDATE_RUN="sudo plusemu-update" BACKUP_RUN="sudo plusemu-backup" BACKUP_DIR=$NIGHTLY_ROOT
        SERVER_INSTALL="curl -fsSL https://raw.githubusercontent.com/$INSTALLER_REPO/main/install.sh | sudo bash" LOCAL_FLAG=--local
        render "$TEMPLATES/guide-local.html" "$HOTEL_ROOT/setup-guide/index.html"
        return
    fi
    CLOUDFLARE_STATUS="" MANUAL_START="" MANUAL_END="" CLOUDFLARE_ERROR_HTML="" GAME_ADDRESS_ITEM=""
    GUIDE_INTRO='Now connect <b>{{DOMAIN}}</b> through Cloudflare and install its origin certificate.'
    if [ "${CLOUDFLARE_SETUP:-}" = "done" ]; then
        GUIDE_INTRO='Cloudflare is connected. Check your hotel below.'
        CLOUDFLARE_STATUS=$(< "$TEMPLATES/cloudflare-connected.html")
        MANUAL_START='<details class="card manual"><summary>If you need to do this by hand</summary>'
        MANUAL_END='</details>'
    fi
    if [ -n "${CLOUDFLARE_ERROR:-}" ]; then
        CLOUDFLARE_STATUS+=$(< "$TEMPLATES/cloudflare-failed.html")
        CLOUDFLARE_ERROR_HTML=$(html_escape "$CLOUDFLARE_ERROR")
    fi
    CERTIFICATE_EXPIRES=${CLOUDFLARE_CERT_EXPIRES:-}
    GUIDE_MODE_TITLE=${GUIDE_MODE^}
    GUIDE_MODE_DETAILS=$(< "$TEMPLATES/guide-$GUIDE_MODE.html")
    if [ "$WS_HOST" != "$DOMAIN" ] && [ "$WS_HOST" != "www.$DOMAIN" ]; then
        GAME_ADDRESS_ITEM=", the game address <code>$WS_HOST</code>"
    fi
    WS_DNS_ROW=""
    if [ "$WS_HOST" != "$DOMAIN" ] && [ "$WS_HOST" != "www.$DOMAIN" ]; then
        WS_DNS_ROW="<tr><td>A</td><td><code>${WS_HOST%."$DOMAIN"}</code></td><td><code>$SERVER_IP</code></td><td>Proxied (orange cloud)</td></tr>"
    fi
    render "$TEMPLATES/setup-guide.html" "$HOTEL_ROOT/setup-guide/index.html" "$TEMPLATES/certificate-linux.html"
}

run_health_check() {
    local result
    [ -x "$HEALTH_COMMAND" ] || return 0
    # The health check skips its run while the installer holds the lock.
    flock -u 9 2> /dev/null || true
    if result=$("$HEALTH_COMMAND"); then
        say "  Health check: all checks passed."
    else
        say "  ${yellow}Health check: something does not work yet:${reset}"
        { grep ' PROBLEM: ' <<< "$result" || true; } | sed 's/^[0-9-]* [0-9:]* PROBLEM: /    /' | while IFS= read -r line; do say "$line"; done
    fi
}

finish() {
    if ! systemctl is-active --quiet plusemu; then
        systemctl restart plusemu
        wait_for_emulator || true
    fi
    say ""
    say "${green}${bold}🎉 Your hotel is installed!${reset}"
    say ""
    run_health_check
    say ""
    local guide=http://$SERVER_IP/$GUIDE_TOKEN/ where="on this server, or through an SSH tunnel"
    if is_local; then
        guide=http://localhost/$GUIDE_TOKEN/ where="on this PC"
        say "  Open your hotel on this PC: ${bold}http://localhost${reset} (housekeeping: http://localhost/housekeeping)."
        say "  Your guide explains how to start, stop, update and back up the hotel:"
    elif [ "${CLOUDFLARE_SETUP:-}" = "done" ]; then
        say "  Cloudflare is connected. Open https://$DOMAIN, log in and enter the hotel to check it."
        say "  The setup guide shows what the installer set up and what to check:"
    else
        say "  One last part: connect your domain and install your Cloudflare origin certificate."
        say "  Open this page in your browser for easy step-by-step instructions:"
    fi
    say ""
    say "      ${bold}${cyan}$guide${reset}"
    say ""
    say "  Your admin login for $(site_url) (also saved in $STATE_FILE):"
    say "      Username: ${bold}$ADMIN_USER${reset}"
    # Passwords go to the operator's terminal, not the log they may share for help.
    printf '      Password: %s\n' "$ADMIN_PASSWORD" >&3
    say ""
    say "  MariaDB connection ($where):"
    say "      Host: 127.0.0.1    Port: 3306    Database: plus    Username: hotel"
    printf '      Password: %s\n' "$DB_PASSWORD" >&3
    say "      Connect locally: mariadb --host=127.0.0.1 --port=3306 --user=hotel --password plus"
    say "      Database root uses local socket authentication: sudo mariadb (no generated root password)."
    if [ -n "${REMOTE_DATABASE:-}" ]; then remote_database_summary; fi
    if [ "${AIR_READY:-0}" = 1 ]; then air_summary; fi
    say ""
    say "  Retrieve saved passwords: sudo cat $STATE_FILE"
    say "  Update the emulator and the client later with: sudo plusemu-update"
    if [ -n "$(client_theme_ids "$HOTEL_ROOT/client-themes")" ]; then say "  Choose other client themes later with: sudo plusemu-update --themes"; fi
    say "  Backups every six hours: $NIGHTLY_ROOT"
    say "  Check the hotel now: sudo plusemu-health (it runs every 5 minutes; log: $HEALTH_LOG)"
    say "  Everything starts by itself when the $(if is_local; then printf PC; else printf server; fi) starts. Start it all again with: $(start_all_command)"
    if [ "${SSH_PASSWORDS:-}" = on ]; then
        say "  ${yellow}SSH password login is still on.${reset} To turn it off, add your SSH key, log in with it and run the installer again."
    fi
    if is_local; then
        say "  This hotel works on this PC only. For a public hotel, run the installer without --local on a server."
    fi
    say "  Store passwords somewhere safe. Change the initial admin password after logging in;"
    say "  the saved file retains the initial password. Keep passwords out of shared logs and screenshots."
    say ""
}

# ---------------------------------------------------------------- update

carry_over() { # carry_over <installed dir> <new dir> [skipped path regex]: copy the files the new release lacks
    local old=$1 new=$2 skip=${3:-} file
    while IFS= read -r -d '' file; do
        file=${file#./}
        if [ -n "$skip" ] && [[ $file =~ $skip ]]; then continue; fi
        if [ ! -e "$new/$file" ] && [ ! -L "$new/$file" ]; then
            mkdir -p "$new/$(dirname "$file")"
            cp -a "$old/$file" "$new/$file"
        fi
    done < <(cd "$old" && find . \( -type f -o -type l \) -print0)
}

keep_emulator_files() { # keep_emulator_files <installed dir> <new dir>
    local old=$1 new=$2 defaults
    defaults=$(sed '1s/^\xEF\xBB\xBF//' "$new/Config/config.json")
    # The release's own libraries replace the old ones; the other files it lacks are the hotel's.
    # The emulator's backups and the owner's plugins move over after the emulator stops.
    carry_over "$old" "$new" '^([^/]+\.(dll|so|pdb|json)|(backups|plugins)/.*)$'
    cp -a "$old/Config/." "$new/Config/"
    # Keep every installed setting and add the settings this release introduced.
    jq -s '.[0] * .[1]' <(printf '%s' "$defaults") <(sed '1s/^\xEF\xBB\xBF//' "$old/Config/config.json") > "$new/Config/config.json.new" ||
        die "Could not read $old/Config/config.json. Fix the file, then run the update again. Nothing was changed."
    mv "$new/Config/config.json.new" "$new/Config/config.json"
    chmod 600 "$new/Config/config.json"
    chown -R plusemu:plusemu "$new"
}

keep_client_files() { # keep_client_files <installed dir> <new dir>
    local old=$1 new=$2 rendered file example
    # Hashed bundles belong to one release; the other files the release lacks are the hotel's.
    # The owner's plugins and themes move over as whole folders when the client is installed.
    carry_over "$old" "$new" '^((src/)?assets|plugins|themes)/'
    rendered=$(mktemp -d)
    # The release ships the defaults of every setting it knows; the hotel's own files replace them below.
    mkdir -p "$rendered/shipped"
    for file in renderer-config.json:renderer-config.json.example.json ui-config.json:ui-config.example; do
        example=$new/configuration/${file#*:}
        if [ -f "$example" ] && jq empty "$example" 2> /dev/null; then cp "$example" "$rendered/shipped/${file%%:*}"; fi
    done
    if [ -d "$old/configuration" ]; then
        mkdir -p "$new/configuration"
        cp -a "$old/configuration/." "$new/configuration/"
    fi
    write_client_config "$rendered"
    for file in renderer-config.json ui-config.json client-mode.json; do
        if [ -f "$rendered/shipped/$file" ]; then
            jq -s '.[0] * .[1]' "$rendered/shipped/$file" "$rendered/$file" > "$rendered/$file.defaults"
            mv "$rendered/$file.defaults" "$rendered/$file"
        fi
        if [ ! -f "$new/configuration/$file" ]; then
            cp "$rendered/$file" "$new/configuration/$file"
        elif [ "$file" = renderer-config.json ] && [ "$(renderer_habbicons "$new/configuration/$file")" = invalid ]; then
            say "      ${yellow}Kept configuration/$file as it is: it is not plain JSON, so no new settings were added.${reset}"
        elif jq -s '.[0] * .[1]' "$rendered/$file" "$new/configuration/$file" > "$rendered/$file.new" 2> /dev/null; then
            if [ "$file" = renderer-config.json ]; then
                cp --attributes-only --preserve=mode,ownership "$new/configuration/$file" "$rendered/$file.new"
            fi
            mv "$rendered/$file.new" "$new/configuration/$file"
        else
            say "      ${yellow}Kept configuration/$file as it is: it is not plain JSON, so no new settings were added.${reset}"
        fi
    done
    rm -rf "$rendered"
    use_current_habbicons "$new"
}

renderer_habbicons() { # renderer_habbicons <config> [set]: without a set, only validate the JSON
    node - "$@" <<'JS'
const fs = require('node:fs');
const [file, set] = process.argv.slice(2);
const bytes = fs.readFileSync(file);
let settings;
try {
    const text = new TextDecoder('utf-8', { fatal: true }).decode(bytes);
    settings = JSON.parse(text, (key, value, context) =>
        typeof value === 'number' ? JSON.rawJSON(context.source) : value);
} catch (error) {
    if (!(error instanceof SyntaxError) && error.code !== 'ERR_ENCODING_INVALID_ENCODED_DATA') throw error;
    console.log('invalid');
    process.exit(0);
}
if (set && settings?.['habbicons.asset.hash'] === 'default') {
    settings['habbicons.asset.hash'] = set;
    fs.writeFileSync(file, JSON.stringify(settings, null, 4) + '\n');
    console.log('updated');
}
JS
}

use_current_habbicons() {
    local config=$1/configuration/renderer-config.json set=habbo-225e1f8a result
    [ -d "$1/habbicons/$set" ] && [ -f "$config" ] || return 0
    result=$(renderer_habbicons "$config" "$set") || return 0
    case "$result" in
        invalid) say "      ${yellow}Kept configuration/renderer-config.json as it is: it is not plain JSON, so the habbicon set was not checked.${reset}" ;;
        updated) say "  Habbicons now use the $set set, which has the zombie icons." ;;
    esac
}

# An update can fail or be killed at every moment. One record, written before anything stops and before every change, says how
# far it got, so this run or the next one can undo or finish it. The hotel's own services stay stopped while the database can
# still go back to the backup by itself. Only the run that changes the database may take it back without a question, because
# the hotel can have been started by hand before the next run.

# UPDATE_STEP is stopping (nothing changed yet), changing (a recovery puts the backup back), checking (the emulator was started,
# so players can be in and only the owner may choose the backup) or starting (only the services in the record have to start).
# UPDATE_WORK is the only folder that a recovery uses and removes.
# UPDATE_TARGET is the backup that a rollback restores.
RECORD=(UPDATE_STEP UPDATE_STARTED UPDATE_BACKUP UPDATE_TARGET UPDATE_WORK UPDATE_PAUSED UPDATE_RAN UPDATE_ENABLED UPDATE_PARTS UPDATE_DATABASE)
WRITERS=(plus-manager plusemu atom-nuxt atom-rust) # the services that write to the hotel database

record_file() { printf '%s/update-record' "${STATE_FILE%/*}"; }

save_record() {
    local name
    for name in "${RECORD[@]}"; do printf "%s='%s'\n" "$name" "${!name:-}"; done | replace_file "$(record_file)"
}

begin_record() { # before the first service stops. What an earlier update could not start or open again stays in the record.
    if [ -n "${UPDATE_WORK:-}" ]; then rm -rf "$UPDATE_WORK"; fi
    UPDATE_STEP=stopping UPDATE_BACKUP='' UPDATE_TARGET='' UPDATE_WORK=${WORK:-} UPDATE_PAUSED=${UPDATE_PAUSED:-0} UPDATE_PARTS='' UPDATE_DATABASE=0 NOT_STARTED=''
    UPDATE_RAN=${UPDATE_RAN:-} UPDATE_ENABLED=${UPDATE_ENABLED:-}
    UPDATE_STARTED=$(date -u '+%Y-%m-%d %H:%M UTC')
    save_record || die "Could not write to $(record_file). Nothing was changed. Free some disk space, then try again."
}

record_step() {
    local before=$UPDATE_STEP
    UPDATE_STEP=$1
    save_record || { UPDATE_STEP=$before; return 1; }
}

record_change() { # record_change <part or database>...: what the next commands change, so a recovery puts back just that
    local part
    for part in "$@"; do
        if [ "$part" = database ]; then UPDATE_DATABASE=1; elif ! listed "$part" "$UPDATE_PARTS"; then UPDATE_PARTS+=" $part"; fi
    done
    record_step changing
}

listed() { [[ " $2 " == *" $1 "* ]]; } # listed <word> <words>

without() { # without <word> <words>
    local word
    for word in $2; do if [ "$word" != "$1" ]; then printf ' %s' "$word"; fi; done
}

service_state() { systemctl is-active "$1" 2> /dev/null || true; }

service_enabled() { [ "$(systemctl is-enabled "$1" 2> /dev/null || true)" = enabled ]; }

service_installed() { [ "$1" = plusemu ] || [ -f "$UNIT_DIR/$1.service" ]; }

record_services() { # record_services <service>...: which of them run and which start with the server
    local service state
    for service in "$@"; do
        if ! service_installed "$service" || listed "$service" "$UPDATE_RAN"; then continue; fi
        state=$(service_state "$service")
        case $state in
            inactive) ;;
            # A new emulator can repair one that crashed. Nothing in an update repairs the others.
            failed) if [ "$service" = plusemu ]; then UPDATE_RAN+=" $service"; fi ;;
            active | activating | reloading | refreshing | deactivating) UPDATE_RAN+=" $service" ;;
            *) PAUSE_PROBLEM="The state of the $service service could not be read."; return 1 ;;
        esac
        if service_enabled "$service" && ! listed "$service" "$UPDATE_ENABLED"; then UPDATE_ENABLED+=" $service"; fi
    done
    save_record
}

stop_services() { # stop_services <service>...: they also stay stopped when the server restarts
    local service
    for service in "$@"; do
        service_installed "$service" || continue
        if listed "$service" "$UPDATE_ENABLED"; then systemctl disable "$service" || return 1; fi
        if [ "$(service_state "$service")" != inactive ]; then systemctl stop "$service" || true; fi
        case $(service_state "$service") in
            inactive | failed) ;;
            *) PAUSE_PROBLEM="The $service service did not stop."; return 1 ;;
        esac
    done
}

pause_hotel() { # stop everything that writes to the hotel database; PAUSE_PROBLEM says why that failed
    wait_for_website_tasks || return 1
    PAUSE_PROBLEM='The hotel could not be paused.'
    UPDATE_PAUSED=1
    # The website's jobs can take too long, so players stay in the hotel until they are done.
    record_services "${WRITERS[@]}" && pause_website "$HOTEL_ROOT/cms" && finish_website_work && stop_services "${WRITERS[@]}"
}

start_service() { # start_service <service>: it runs and answers
    case $1 in atom-*) remove_atom_check || return 1 ;; esac
    systemctl start "$1" || return 1
    case $1 in
        plusemu) wait_for_emulator ;;
        atom-rust) wait_for_port 8100 atom-rust ;;
        atom-nuxt) wait_for_port 3100 atom-nuxt ;;
        plus-manager) manager_wait ;;
    esac
}

start_updated_emulator() { # when it never answers, nobody could play, so the caller may still undo everything
    record_step checking || return 1
    if start_service plusemu; then return 0; fi
    if stop_services plusemu; then record_step changing || true; fi
    return 1
}

resume_hotel() { # start what the update stopped, the emulator first. What does not start stays in the record, and the next run tries it again.
    local service
    NOT_STARTED=''
    [ -n "${UPDATE_STEP:-}" ] || return 0
    # The backup is back. When the record cannot say so, the next run restores it again, so nothing may write until then.
    if [ "$UPDATE_STEP" = changing ] && ! record_step starting; then
        NOT_STARTED="the hotel, because $(record_file) could not be written"
        return 1
    fi
    for service in $UPDATE_ENABLED; do
        if systemctl enable "$service" && service_enabled "$service"; then
            UPDATE_ENABLED=$(without "$service" "$UPDATE_ENABLED")
        else
            NOT_STARTED+=" $service (when the server starts)"
            say "      ${yellow}The $service service could not be set to start with the server.${reset}"
        fi
    done
    for service in plusemu atom-rust atom-nuxt website plus-manager; do
        if [ "$service" = website ]; then
            if [ "$UPDATE_PAUSED" = 1 ]; then resume_website; UPDATE_PAUSED=0; fi
        elif ! listed "$service" "$UPDATE_RAN"; then
            continue
        elif start_service "$service"; then
            UPDATE_RAN=$(without "$service" "$UPDATE_RAN")
        else
            NOT_STARTED+=" $service"
            say "      ${yellow}The $service service did not start. See: journalctl -u $service -n 100${reset}"
        fi
    done
    NOT_STARTED=${NOT_STARTED# }
    if [ -n "$NOT_STARTED" ]; then
        # When this cannot be saved, the older record still names these services.
        record_step starting || true
        return 1
    fi
    rm -f "$(record_file)"
    UPDATE_STEP=''
}

pause_website() { # pause_website <website dir>: every request gets a short notice, and Laravel's scheduler and queue wait. The owner's own maintenance mode moves aside.
    local dir=$1/storage/framework file
    [ -d "$dir" ] || return 0
    for file in maintenance.php down; do
        if [ -e "$dir/$file" ] && ! grep -q plusemu-update "$dir/$file"; then mv "$dir/$file" "$dir/$file.owner" || return 1; fi
    done
    # Laravel's own maintenance page still lets payment messages through, so this one stops every request.
    cat > "$dir/maintenance.php" <<'PHP' || return 1
<?php // plusemu-update
http_response_code(503);
header('Content-Type: text/html; charset=utf-8');
header('Cache-Control: no-store');
header('Retry-After: 60');
exit('<!doctype html><title>Update</title><p>The hotel is being updated. Please try again in a few minutes.</p>');
PHP
    echo '{"status": 503, "updater": "plusemu-update"}' > "$dir/down" || return 1
    chmod 644 "$dir/maintenance.php" "$dir/down"
}

resume_website() {
    local dir=$HOTEL_ROOT/cms/storage/framework file
    for file in maintenance.php down; do
        if grep -qs plusemu-update "$dir/$file"; then rm -f "$dir/$file"; fi
        if [ -e "$dir/$file.owner" ]; then mv "$dir/$file.owner" "$dir/$file"; fi
    done
}

process_folder() { readlink "/proc/$1/cwd" 2> /dev/null; } # process_folder <pid>: nothing when the process ended

process_start() { # process_start <pid>: when it started, so a new process with the same number is not taken for the old one
    local stat fields
    stat=$(cat "/proc/$1/stat" 2> /dev/null) || return 0
    read -ra fields <<< "${stat##*) }"
    echo "${fields[19]}"
}

website_commands() { # the artisan commands of this hotel's website that run now, as <pid> <command>
    local pid command program list code=0 artisan word words
    artisan=$(realpath -m "$HOTEL_ROOT/cms/artisan") || return 1
    list=$(pgrep -af artisan) || code=$?
    [ "$code" -le 1 ] || return 1
    while read -r pid command; do
        read -ra words <<< "$command"
        program=${words[0]:-}
        if [[ ${program##*/} != php* ]]; then continue; fi # the shell or tool that started it
        for word in "${words[@]:1}"; do
            if [ "${word##*/}" != artisan ]; then continue; fi
            if [[ $word != /* ]]; then word=$(process_folder "$pid")/$word; fi
            if [ "$(realpath -m "$word")" = "$artisan" ]; then printf '%s %s\n' "$pid" "$command"; fi
            break
        done
    done <<< "$list"
}

website_task() { # website_task <website commands>: the first one that is a task. Queue workers and the programs that only start others are not.
    local command
    while read -r _ command; do
        case $command in
            '' | *queue:work* | *horizon:work* | *queue:listen* | *' horizon' | *' horizon --'* | *horizon:supervisor* | *schedule:work*) ;;
            *) printf '%s\n' "$command"; return ;;
        esac
    done <<< "$1"
}

wait_for_website_tasks() { # a task can take long, so the hotel and the website stay open until it is done
    local commands task try
    PAUSE_PROBLEM='The running work of the website could not be read.'
    for try in $(seq 0 180); do
        commands=$(website_commands) || return 1
        task=$(website_task "$commands")
        [ -n "$task" ] || return 0
        if [ "$try" = 0 ]; then say "      A task of the website still runs: $task. The hotel stays open until it is done, for at most 15 minutes."; fi
        sleep 5
    done
    PAUSE_PROBLEM="A task of the website still runs after 15 minutes: $task. Wait until it is done, or stop it."
    return 1
}

finish_website_work() { # wait until the paused website is done with its open pages, tasks and jobs
    local fpm=php$PHP-fpm main pid start command commands pages='' workers='' busy
    [ -d "$HOTEL_ROOT/cms" ] || return 0
    if [[ $(service_state "$fpm") != @(inactive|failed) ]]; then
        main=$(systemctl show -p MainPID --value "$fpm") && [[ $main =~ ^[1-9][0-9]*$ ]] && pages=$(pgrep -P "$main" || [ "$?" = 1 ]) && systemctl reload "$fpm" ||
            { PAUSE_PROBLEM="The website could not be paused, because $fpm did not reload."; return 1; }
    fi
    PAUSE_PROBLEM='The running work of the website could not be read.'
    commands=$(website_commands) || return 1
    while read -r pid command; do
        if [[ $command == *@(queue|horizon):work* ]]; then workers+="$pid $(process_start "$pid") $command"$'\n'; fi
    done <<< "$commands"
    if [ -n "$workers" ]; then
        # A worker takes no new job while the website is paused, and after a restart request it ends as soon as its job is done.
        say "      The queue workers of the website end after their job. Start a worker again yourself when nothing on the server does that."
        runuser -u www-data -- env -C "$HOTEL_ROOT/cms" php artisan queue:restart < /dev/null || true
    fi
    for _ in $(seq 1 60); do
        busy=''
        for pid in $pages; do if [ -n "$(process_folder "$pid")" ]; then busy='a page that still loads'; fi; done
        while read -r pid start command; do
            if [ -n "$pid" ] && [ "$(process_start "$pid")" = "$start" ]; then busy=$command; fi
        done <<< "$workers"
        commands=$(website_commands) || return 1
        while read -r pid command; do
            # A worker that started later waits, except with --force.
            if [[ $command == *@(queue|horizon):work*--force* ]]; then busy=$command; fi
        done <<< "$commands"
        command=$(website_task "$commands")
        busy=${command:-$busy}
        [ -n "$busy" ] || return 0
        sleep 1
    done
    PAUSE_PROBLEM="The website did not finish its work within a minute: $busy. Wait until it is done, or stop it."
    return 1
}

check_archive() { # check_archive <archive> [entry]...: the archive can be read to its end and holds these files and folders
    local list entry result=0
    list=$(mktemp) || return 1
    tar -tf "$1" > "$list" || result=1
    for entry in "${@:2}"; do
        if ! grep -qxF -e "$entry" -e "$entry/" "$list"; then
            echo "$1 misses $entry"
            result=1
        fi
    done
    rm -f "$list"
    return "$result"
}

write_archive() { # write_archive <archive> <tar option>...: exit code 1 means that a file changed while it was read, which only a running program may do
    local code=0
    tar -C "$HOTEL_ROOT" --warning=no-file-changed -cf "$1" "${@:2}" || code=$?
    [ "$code" = 0 ] || { [ "$code" = 1 ] && [ "$UPDATE_PAUSED" = 0 ]; }
}

snapshot_parts() { cat "$1/parts.txt" 2> /dev/null || true; } # snapshot_parts <backup dir>: the folders of a backup that has only some of them, without the database

create_snapshot() { # create_snapshot [with the hotel files: 0|1] [with the website: 0|1] [folders]: sets SNAPSHOT to a new backup, of only these folders when they are given
    SNAPSHOT=$BACKUP_ROOT/$(date -u +%Y%m%d-%H%M%S-%N)
    local partial=$SNAPSHOT.partial sums
    install -d -m 700 "$BACKUP_ROOT"
    install -d -m 700 "$partial"
    local parts=() part all=${3:-emulator client client-themes atom-rust atom-nuxt cms/.env}
    if [ -n "${3:-}" ]; then
        echo "$3" > "$partial/parts.txt"
    else
        mariadb-dump --protocol=socket -uroot --single-transaction --comments --routines --triggers --events plus | gzip > "$partial/database.sql.gz"
    fi
    for part in $all; do
        if [ -e "$HOTEL_ROOT/$part" ]; then parts+=("$part"); fi
    done
    # The emulator's own database backups stay in place and are not copied again.
    write_archive "$partial/files.tar.gz" -z --exclude=emulator/backups "${parts[@]}" || die "The backup of the program files failed. Nothing was changed. Details: $LOG"
    if [ "${1:-0}" = 1 ]; then
        write_archive "$partial/hotel-files.tar" hotel-files || die "The backup of the hotel files failed. Nothing was changed. Details: $LOG"
    fi
    # node_modules is only needed to build the website again. The files of the pause must not come back with a restore.
    if [ "${2:-0}" = 1 ]; then
        write_archive "$partial/cms.tar.gz" -z --exclude=cms/node_modules --exclude=cms/storage/framework/down --exclude=cms/storage/framework/maintenance.php cms ||
            die "The backup of the website failed. Nothing was changed. Details: $LOG"
    fi
    if [ -f "$VERSIONS_FILE" ]; then cp "$VERSIONS_FILE" "$partial/versions.env"; fi
    if [ -d "$HOTEL_ROOT/atom-nuxt" ]; then echo "${HOTEL_THEME:-dusk}" > "$partial/theme.txt"; fi
    sums=$(cd "$partial" && sha256sum -- *)
    printf '%s\n' "$sums" > "$partial/SHA256SUMS"
    check_snapshot "$partial" || die "The backup is not complete. Nothing was changed. Details: $LOG"
    # After a power cut, the next run needs this backup.
    sync -f "$partial"
    mv "$partial" "$SNAPSHOT"
}

check_dump() { # check_dump <file>: it has the tables that every hotel has, and its last line
    [ "$(gunzip -c "$1" | LC_ALL=C grep -aoE '^CREATE TABLE `(users|rooms|items|furniture)`|^-- Dump completed' | sort -u | wc -l)" = 5 ]
}

check_snapshot() { # check_snapshot <backup dir>: every file of the backup is there and complete; says which one is not
    local dir=$1 file saved needed=(files.tar.gz database.sql.gz) programs=('emulator/Plus Emulator' client) website=(cms/artisan cms/.env)
    if [ -f "$dir/parts.txt" ]; then needed=(files.tar.gz) programs=(); fi
    if [ ! -f "$dir/SHA256SUMS" ]; then
        # Older backups have no list of their files, so the most important files must be in them.
        programs+=(client/index.html)
        if grep -qs "^ATOM_RUST='[^']" "$dir/versions.env"; then programs+=(atom-rust/atom-rust atom-nuxt/.output/server/index.mjs); fi
        website+=(cms/public/index.php cms/vendor/autoload.php cms/storage)
        # When Atom CMS changed after the backup, the backup must hold the previous one.
        saved=$(sed -n "s/^ATOM_CMS='\(.*\)'$/\1/p" "$dir/versions.env" 2> /dev/null) || saved=
        if [ -n "$saved" ] && [ "$saved" != "${ATOM_CMS:-}" ]; then needed+=(cms.tar.gz); fi
    fi
    for file in hotel-files.tar cms.tar.gz; do if [ -e "$dir/$file" ]; then needed+=("$file"); fi; done
    for file in "${needed[@]}"; do
        if [ ! -s "$dir/$file" ]; then
            say "  ${red}The backup misses $dir/$file.${reset}"
            return 1
        fi
        case $file in
            database.sql.gz) check_dump "$dir/$file" ;;
            files.tar.gz) check_archive "$dir/$file" "${programs[@]}" ;;
            hotel-files.tar) check_archive "$dir/$file" hotel-files ;;
            cms.tar.gz) check_archive "$dir/$file" "${website[@]}" ;;
        esac || { say "  ${red}$dir/$file is damaged or not complete.${reset}"; return 1; }
    done
    if [ -f "$dir/SHA256SUMS" ] && ! saved=$(cd "$dir" && sha256sum --check --strict --quiet SHA256SUMS); then
        say "  ${red}The backup in $dir changed after it was made: ${saved%%:*}${reset}"
        return 1
    fi
}

merge_folder() { # merge_folder <from> <to>: nothing in the target is replaced
    if [ ! -d "$1" ]; then return 0; fi
    if [ -e "$2" ]; then
        tar -C "$1" -cf - . | tar -C "$2" --skip-old-files -xpf - && rm -rf "$1"
    else
        mkdir -p "${2%/*}" && mv "$1" "$2"
    fi
}

restore_snapshot() { # restore_snapshot <backup dir> <restore the database: 0|1> <part>...: only these parts go back, and what is paused stays paused
    local snapshot=$1 database=$2 staging=$UPDATE_WORK/restore kept=$UPDATE_WORK/emulator-backups uploads part place parts saved
    shift 2
    parts=$*
    # Everything is unpacked before the first change, so a damaged backup leaves the hotel as it is.
    rm -rf "$staging" && install -d -m 700 "$staging" || return 1
    tar xzf "$snapshot/files.tar.gz" -C "$staging" || return 1
    if listed hotel-files "$parts"; then tar xf "$snapshot/hotel-files.tar" -C "$staging" || return 1; fi
    if listed cms "$parts"; then tar xzf "$snapshot/cms.tar.gz" -C "$staging" || return 1; fi
    if [ "$UPDATE_PAUSED" = 1 ]; then
        stop_services "${WRITERS[@]}" && pause_website "$HOTEL_ROOT/cms" || return 1
    else
        # shellcheck disable=SC2086 # a list of services
        stop_services $UPDATE_RAN || return 1
    fi
    if listed emulator "$parts"; then
        # The emulator's own database backups are not in the backup. A stopped update can have left them in its work folder.
        for place in "$HOTEL_ROOT/emulator" "$UPDATE_WORK/emulator.old" "$UPDATE_WORK/emulator"; do merge_folder "$place/backups" "$kept" || return 1; done
    fi
    for part in "$@"; do
        case $part in
            emulator | client | client-themes | atom-rust | atom-nuxt | hotel-files)
                rm -rf "${HOTEL_ROOT:?}/$part" || return 1
                if [ -d "$staging/$part" ]; then mv "$staging/$part" "$HOTEL_ROOT/" || return 1; fi ;;
            cms)
                if [ ! -f "$snapshot/SHA256SUMS" ] && [ -d "$HOTEL_ROOT/cms/storage/app" ]; then
                    uploads=$HOTEL_ROOT/cms-uploads-$(date -u +%Y%m%d-%H%M%S)
                    mv "$HOTEL_ROOT/cms/storage/app" "$uploads" || return 1
                    say "  ${yellow}This backup is from an older installer, so it can miss uploads of the website. The uploads from before the restore are in $uploads${reset}"
                fi
                pause_website "$staging/cms" && rm -rf "$HOTEL_ROOT/cms" && mv "$staging/cms" "$HOTEL_ROOT/" && optimize_cms || return 1 ;;
            cms/.env)
                # The website's settings are cached, so changed ones are cached again.
                if [ -f "$staging/$part" ] && ! cmp -s "$staging/$part" "$HOTEL_ROOT/$part"; then
                    cat "$staging/$part" > "$HOTEL_ROOT/$part" && optimize_cms || return 1
                fi ;;
            nginx)
                if [ "$(cat "$UPDATE_WORK/hotel.conf")" != "$(cat "$NGINX_DIR/sites-available/hotel.conf")" ]; then
                    cp "$UPDATE_WORK/hotel.conf" "$NGINX_DIR/sites-available/hotel.conf" && nginx -t && systemctl reload nginx || return 1
                fi ;;
        esac
    done
    if listed emulator "$parts"; then
        merge_folder "$kept" "$HOTEL_ROOT/emulator/backups" && chown -R plusemu:plusemu "$HOTEL_ROOT/emulator" || return 1
    fi
    rm -rf "$staging" || return 1
    if [ "$database" = 1 ]; then
        record_change database || return 1
        sql -e "DROP DATABASE IF EXISTS plus; CREATE DATABASE plus CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;" || return 1
        gunzip -c "$snapshot/database.sql.gz" | sql plus || return 1
    fi
    if [ -n "$(snapshot_parts "$snapshot")" ]; then
        # The other parts of the hotel can have changed after this backup.
        saved=$(read_versions "$snapshot/versions.env"; echo "$CLIENT_VERSION $ATOM_NUXT")
        if listed client "$parts"; then CLIENT_VERSION=${saved%% *}; fi
        if listed atom-nuxt "$parts"; then ATOM_NUXT=${saved#* }; fi
        save_versions || return 1
    elif [ -f "$snapshot/versions.env" ]; then
        replace_file "$VERSIONS_FILE" < "$snapshot/versions.env" || return 1
    else
        rm -f "$VERSIONS_FILE"
    fi
    # The pages of Atom Nuxt are built for one theme, so the saved theme goes back with them.
    if listed atom-nuxt "$parts" && [ -f "$snapshot/theme.txt" ]; then
        HOTEL_THEME=$(cat "$snapshot/theme.txt")
        sed -i "s/^HOTEL_THEME=.*/HOTEL_THEME='$HOTEL_THEME'/" "$STATE_FILE" || return 1
    fi
    if [ ! -d "$HOTEL_ROOT/atom-rust" ] && [ -f "$UNIT_DIR/atom-rust.service" ]; then
        systemctl disable --now atom-rust atom-nuxt || true
        for part in atom-rust atom-nuxt; do
            UPDATE_RAN=$(without "$part" "$UPDATE_RAN")
            UPDATE_ENABLED=$(without "$part" "$UPDATE_ENABLED")
        done
        # The restore undid the switch to the Rust website.
        BACKEND=php
        sed -i "s/^BACKEND=.*/BACKEND='php'/" "$STATE_FILE" || return 1
    fi
}

prune_snapshots() {
    find "$BACKUP_ROOT" -mindepth 1 -maxdepth 1 -type d -name '*.partial' -exec rm -rf {} +
    # Snapshots are named by their time; the gamedata-* copies of the assets-only update are not snapshots.
    # The ones without the database count apart, so small updates never push out a backup of the whole hotel.
    local dir whole=() some=()
    while read -r dir; do
        if [ -f "$dir/parts.txt" ]; then some+=("$dir"); else whole+=("$dir"); fi
    done < <(find "$BACKUP_ROOT" -mindepth 1 -maxdepth 1 -type d -name '[0-9]*' | sort)
    if [ "${#whole[@]}" -gt "$KEEP_BACKUPS" ]; then rm -rf "${whole[@]:0:${#whole[@]}-KEEP_BACKUPS}"; fi
    if [ "${#some[@]}" -gt "$KEEP_BACKUPS" ]; then rm -rf "${some[@]:0:${#some[@]}-KEEP_BACKUPS}"; fi
}

# After this run only the owner may choose to take the database back.
retry_command() { printf 'sudo plusemu-update%s' "$(if [ "$UPDATE_DATABASE" = 1 ]; then printf ' --rollback'; fi)"; }

recover_update() { # after a failed or killed update: undo it, or keep it when players can have been in, then start the hotel again
    local step=$UPDATE_STEP
    if [ "$step" = changing ]; then
        say ""
        say "  Restoring the previous version from $UPDATE_BACKUP ..."
        # shellcheck disable=SC2086 # a list of parts
        if ! check_snapshot "$UPDATE_BACKUP" || ! restore_snapshot "$UPDATE_BACKUP" "$UPDATE_DATABASE" $UPDATE_PARTS; then
            RECOVERY_FAILED=1
            rm -rf "$UPDATE_WORK/restore"
            say "  ${red}${bold}The automatic restore failed.${reset} Your backup is in $UPDATE_BACKUP"
            say "  (files.tar.gz$(if [ -z "$(snapshot_parts "$UPDATE_BACKUP")" ]; then printf ' and database.sql.gz'; fi)). The previous files are also in $UPDATE_WORK."
            if [ "$UPDATE_PAUSED" = 1 ]; then
                say "  ${red}The hotel stays stopped, because its files or its database are not complete.${reset} Do not start it by hand."
            else
                say "  The emulator was not touched. Some other files of the hotel are not complete."
            fi
            say "  Solve the problem that the log shows, then try the restore again with: $(retry_command)"
            say "  Ask for help on DevBest with the log: $LOG"
            return 1
        fi
        say "  ${green}Your hotel was restored to the version it had before this update.${reset}"
    elif [ "$step" = checking ]; then
        say "  The installed version stays, because players can have been in the hotel already."
        say "  Go back to the backup from before it with: sudo plusemu-update --rollback"
        if [ "$UPDATE_PAUSED" = 1 ]; then say "  ${yellow}What players did since $UPDATE_STARTED is lost then.${reset}"; fi
    fi
    resume_hotel || not_started || true
    [ "$UPDATE_STEP" != changing ] || return 1
    # The last steps of the update or the rollback did not run.
    if [ "$step" = checking ] || [ "${ROLLED_BACK:-0}" = 1 ]; then
        if listed emulator "$UPDATE_PARTS"; then refresh_camera; fi
        if [ -n "$UPDATE_TARGET" ]; then
            restored_client_themes
        elif [ "${HOTEL_LANGUAGE:-en}" != en ] || [ "${FURNI_LANGUAGE:-en}" != en ]; then
            (language_apply 1) || true
        fi
    fi
    return 0
}

not_started() { # says what does not run; fails when the emulator is part of it, except after a rollback, which stays whatever happens
    local command='sudo plusemu-update'
    [ -n "${NOT_STARTED:-}" ] || return 0
    if [ "$UPDATE_STEP" = changing ]; then command=$(retry_command); fi
    say "  ${yellow}${bold}Not everything runs: $NOT_STARTED.${reset} Solve the problem that $LOG shows, then run: $command"
    [ "$UPDATE_STEP" != changing ] || return 1
    [ "${ROLLED_BACK:-0}" = 1 ] || ! listed plusemu "$UPDATE_RAN"
}

finish_update() { # the EXIT trap: undo an unfinished update, start the hotel again and remove temporary files
    local status=$?
    # A second Ctrl+C must not stop the restore halfway.
    trap '' INT TERM
    rm -rf "${INSTALLER_TMP:-}"
    # The work folder can hold the only copy of a file until the hotel is whole again.
    [ "${RECOVERY_FAILED:-0}" = 0 ] || return 0
    if [ -n "${UPDATE_STEP:-}" ] && [ -z "${NOT_STARTED:-}" ]; then recover_update || return 0; fi
    rm -rf "${WORK:-}"
    if [ "$status" != 0 ]; then restore_manager_files; fi
}

unfinished_update() { # an update was killed or could not be undone. A service that did not start blocks nothing.
    [ -f "$(record_file)" ] && ! grep -qx "UPDATE_STEP='starting'" "$(record_file)"
}

require_finished_update() { ! unfinished_update || die "An update did not finish. Run this first: sudo plusemu-update"; }

finish_earlier_update() { # finish_earlier_update [action]: undo or finish an update that was killed, could not be undone or did not start everything
    local step backup
    [ -f "$(record_file)" ] || return 0
    # shellcheck disable=SC1090
    . "$(record_file)"
    # The exit handler acts on UPDATE_STEP, so it stays empty until the owner agrees.
    step=$UPDATE_STEP UPDATE_STEP=''
    read_versions "$VERSIONS_FILE"
    say ""
    if [ "$step" = starting ]; then
        say "  ${yellow}Not everything started after the update from $UPDATE_STARTED.${reset}"
    else
        say "  ${yellow}The update from $UPDATE_STARTED did not finish.${reset}"
    fi
    if [ "${1:-}" = --rollback ] && [ "$step" != changing ]; then
        # The rollback takes over the services of the record.
        say "  To keep the installed version and start what is stopped, run instead: sudo plusemu-update"
        return 0
    fi
    if [ "${1:-}" = --rollback ]; then
        # A killed rollback goes on.
        if [ -n "$UPDATE_TARGET" ] && [ -z "$(snapshot_parts "$UPDATE_TARGET")" ]; then UPDATE_DATABASE=1; fi
        UPDATE_BACKUP=${UPDATE_TARGET:-$UPDATE_BACKUP} ROLLED_BACK=1
    fi
    if [ "$step" = changing ] && [ "$UPDATE_DATABASE" = 1 ]; then
        backup=${UPDATE_TARGET:-$UPDATE_BACKUP} backup=${backup##*/}
        say "  ${yellow}The database can be incomplete. Going back to the backup makes it complete again, but what players did since ${backup:0:4}-${backup:4:2}-${backup:6:2} ${backup:9:2}:${backup:11:2} UTC is lost.${reset}"
        if [ "${1:-}" != --rollback ]; then die "Nothing was changed, and what is stopped stays stopped. Go back to that backup with: sudo plusemu-update --rollback"; fi
        confirm_update "Go back to the backup?"
    fi
    UPDATE_STEP=$step
    # What the owner started by hand runs again after the files are back.
    if [ "$step" = changing ] && [ "$UPDATE_PAUSED" = 1 ]; then record_services "${WRITERS[@]}" || true; fi
    recover_update || exit 1
    rm -rf "${UPDATE_WORK:-}"
}

require_update_space() { # require_update_space [with the hotel files: 0|1] [with the website: 0|1]
    # Staged copies and the backup of the files, plus two dumps of the database: the backup's and the emulator's own.
    local files_mb database_mb hotel_files_mb=0 cms_mb=0
    files_mb=$(du -smc --exclude=emulator/backups "$HOTEL_ROOT/emulator" "$HOTEL_ROOT/client" | tail -1 | cut -f1)
    database_mb=$(sql -N -e "SELECT COALESCE(ROUND(SUM(data_length + index_length) / 1048576), 0) FROM information_schema.tables WHERE table_schema = 'plus'" < /dev/null)
    # Their backup, the downloaded pack and the files it adds.
    if [ "${1:-0}" = 1 ] && [ -d "$HOTEL_ROOT/hotel-files" ]; then hotel_files_mb=$(du -sm "$HOTEL_ROOT/hotel-files" | cut -f1); fi
    # The website's staged copy and its backup, plus about 1 GB for its new build tools.
    if [ "${2:-0}" = 1 ]; then cms_mb=$(($(du -sm --exclude=node_modules "$HOTEL_ROOT/cms" | cut -f1) * 2 + 1024)); fi
    require_free_space $(((files_mb * 3 + ${database_mb:-0} * 2 + hotel_files_mb * 3 + cms_mb) / 1024 + 1)) "$HOTEL_ROOT"
}

confirm_update() { # confirm_update <question>
    [ "${PLUSEMU_YES:-0}" != 1 ] || return 0
    local go
    ask go "$1 (y/n)" "y"
    [[ $go =~ ^[Yy] ]] || die "Cancelled. Nothing was changed."
}

add_hotel_files() { # add_hotel_files <check: 0|1>: the stock files the hotel lacks, without stopping the emulator
    local files=$HOTEL_ROOT/hotel-files latest
    latest=$(pack_version) || die "Could not find the latest hotel files. Check the server's internet connection."
    say ""
    say "${bold}PlusEMU hotel files update${reset}"
    if [ "$ASSETS_VERSION" = "$latest" ]; then
        say "  Hotel files:        $ASSETS_VERSION (up to date)"
        return
    fi
    say "  Hotel files:        $ASSETS_VERSION -> ${bold}$latest${reset} (about 720 MB)"
    if [ "$1" = 1 ]; then
        say ""
        say "  Install them with: sudo plusemu-update --assets"
        return
    fi
    say "  Stock files the hotel lacks are added; files it already has stay as they are."
    say "  The gamedata index (clothing, effects, products, texts) is replaced; the old one is kept in $BACKUP_ROOT."
    require_free_space 3 "$HOTEL_ROOT"
    TOTAL_STEPS=2
    step "Downloading the hotel files"
    WORK=$(mktemp -d "$HOTEL_ROOT/.update.XXXXXX")
    fetch_checked "${ASSET_PACK_URL%/*}" "${ASSET_PACK_URL##*/}" "$WORK/hotel-files.tar.gz" || die "Could not download the hotel files. Nothing was changed. Try again later."
    step "Installing the hotel files"
    mkdir -p "$files"
    local old_gamedata=
    if [ -d "$files/gamedata" ]; then
        install -d -m 700 "$BACKUP_ROOT"
        old_gamedata=$BACKUP_ROOT/gamedata-$ASSETS_VERSION
        rm -rf "$old_gamedata"
        mv "$files/gamedata" "$old_gamedata"
    fi
    if ! tar xzf "$WORK/hotel-files.tar.gz" --no-same-owner --skip-old-files -C "$files"; then
        # The installed index goes back, so the hotel keeps working.
        if [ -n "$old_gamedata" ]; then rm -rf "$files/gamedata" && mv "$old_gamedata" "$files/gamedata"; fi
        die "Unpacking the hotel files failed. The hotel files were not changed. Try again later."
    fi
    rm -f "$files/.complete"
    ASSETS_VERSION=$latest
    save_versions
    say ""
    say "${green}${bold}✓ Hotel files $latest installed.${reset} The emulator kept running."
    say "  Your previous gamedata files: $BACKUP_ROOT/gamedata-* (copy edited texts back by hand if you need them)."
    say "  New clothing also needs the emulator's Config/figuredata.xml, which comes with the full update: sudo plusemu-update"
    say ""
}

rollback_update() {
    local target name versions="unknown versions" with_hotel_files=0 with_cms=0 scope database=1 parts
    target=$(find "$BACKUP_ROOT" -mindepth 1 -maxdepth 1 -type d -name '[0-9]*' ! -name '*.partial' 2> /dev/null | sort | tail -1)
    [ -n "$target" ] || die "No backup found in $BACKUP_ROOT. Nothing was changed."
    if rust_on && ! grep -q "^ATOM_RUST='[^']" "$target/versions.env" 2> /dev/null; then
        die "The newest backup is from before the switch to the Rust website, and a rollback cannot take the website back to PHP. Nothing was changed."
    fi
    check_snapshot "$target" || die "The newest backup cannot be restored. Nothing was changed."
    name=${target##*/}
    if [ -f "$target/versions.env" ]; then
        versions=$(read_versions "$target/versions.env"
            printf 'emulator %s, client %s' "$EMULATOR_VERSION" "$CLIENT_VERSION")
    fi
    say ""
    say "${bold}Restore the backup from ${name:0:4}-${name:4:2}-${name:6:2} ${name:9:2}:${name:11:2} UTC${reset} ($versions)."
    scope=$(snapshot_parts "$target")
    if [ -n "$scope" ]; then
        database=0
        say "  This backup is from an update that changed only files, so only these folders go back: $scope."
        say "  The database and everything else stay as they are, and players stay in the hotel."
    else
        say "  ${yellow}The database goes back to that moment too: game changes made since then are lost.${reset}"
        say "  Players are disconnected, and the website is offline until the restore is done."
    fi
    if [ -f "$target/hotel-files.tar" ]; then
        with_hotel_files=1
        say "  ${yellow}The hotel files go back to that moment as well.${reset}"
    fi
    if [ -f "$target/cms.tar.gz" ]; then
        with_cms=1
        say "  ${yellow}The website (Atom CMS) and its uploads go back to that moment as well.${reset}"
    fi
    confirm_update "Restore this backup?"

    require_update_space "$with_hotel_files" "$with_cms"
    TOTAL_STEPS=2
    step "Backing up the current state"
    WORK=$(mktemp -d "$HOTEL_ROOT/.update.XXXXXX")
    begin_record
    if [ "$database" = 1 ]; then
        pause_hotel || die "$PAUSE_PROBLEM Nothing was changed. Try again later. Details: $LOG"
    elif listed atom-nuxt "$scope"; then
        record_services atom-nuxt || die "$PAUSE_PROBLEM Nothing was changed. Try again later. Details: $LOG"
    fi
    create_snapshot "$with_hotel_files" "$with_cms" "$scope"
    ok "Saved in $SNAPSHOT"
    step "Restoring the backup"
    if [ -n "$scope" ]; then
        read -ra parts <<< "$scope"
    else
        parts=(emulator client client-themes atom-rust atom-nuxt)
        if [ "$with_hotel_files" = 1 ]; then parts+=(hotel-files); fi
        if [ "$with_cms" = 1 ]; then parts+=(cms); else parts+=(cms/.env); fi
    fi
    UPDATE_BACKUP=$SNAPSHOT UPDATE_TARGET=$target
    record_change "${parts[@]}"
    restore_snapshot "$target" "$database" "${parts[@]}" || die "Could not restore $target."
    # From here the rollback stays, whatever happens.
    record_step checking
    ROLLED_BACK=1
    resume_hotel || true
    prune_snapshots
    ok "Restored $target"
    restored_client_themes
    if [ -z "$scope" ]; then refresh_camera; elif listed client "$scope"; then systemctl try-restart plusemu-camera; fi
    say ""
    not_started || exit 1
    say "  ${green}${bold}Done.${reset} To undo this, run the same command again: sudo plusemu-update --rollback"
}

restored_client_themes() { # after a restore: the saved choice of client looks is what the restored client has
    local id
    local -a ids
    mapfile -t ids < <(client_theme_ids "$HOTEL_ROOT/client-themes")
    [ "${#ids[@]}" -gt 0 ] || return 0
    PICKED=()
    if [ "$(jq -r '."theme.standard"' "$HOTEL_ROOT/client/configuration/ui-config.json" 2> /dev/null)" != false ]; then PICKED+=(standard); fi
    for id in "${ids[@]}"; do
        if [ -d "$HOTEL_ROOT/client/themes/$id" ]; then PICKED+=("$id"); fi
    done
    client_themes_off standard "${ids[@]}"
    remember_client_themes
}

emulator_memory_policy() { # The emulator restarts its own processes. By default systemd stops the whole service when Linux ends one of them to free memory.
    local unit=$UNIT_DIR/plusemu.service
    if [ ! -f "$unit" ] || grep -q '^OOMPolicy=' "$unit"; then return 0; fi
    sed -i '/^\[Service\]$/a OOMPolicy=continue' "$unit" && grep -q '^OOMPolicy=' "$unit" && systemctl daemon-reload
}

refresh_installed_hotel() {
    local site=$NGINX_DIR/sites-available/hotel.conf result=0
    add_client_fresh_rule || result=$?
    if [ "$result" = 3 ]; then
        say "      ${yellow}The /client/ rules in $site were changed by hand, so they were left as they are.${reset}"
    elif [ "$result" != 0 ]; then
        say "      ${yellow}Could not add a rule to $site. Nothing was changed there. See $LOG${reset}"
    fi
    if [ "$result" != 0 ]; then
        say "      ${yellow}Players get changed plugin and theme files only when their browser asks again. Add this line to the /client/ block:${reset}"
        say "      ${yellow}$CLIENT_FRESH_RULE${reset}"
        say "      ${yellow}Then reload nginx: sudo nginx -t && sudo systemctl reload nginx${reset}"
    fi
    if ! add_website_cache_rule; then
        say "      ${yellow}Could not add the website cache rules to $site. Nothing was changed there. See $LOG${reset}"
    fi
    website_logo_folder
    if ! emulator_memory_policy; then
        say "      ${yellow}Could not add OOMPolicy=continue to $UNIT_DIR/plusemu.service. See $LOG${reset}"
    fi
    if ! (manager_refresh_services); then
        say "      ${yellow}Plus Manager could not get the hotel's services. Run: sudo plusemu-update --update-manager${reset}"
    fi
    if [ -f "$BACKUP_COMMAND" ]; then write_backup_command; fi
    if [ -f "$HEALTH_COMMAND" ]; then write_health_command; fi
}

switch_to_rust() { # --rust on an installed PHP hotel: the website moves to Atom Nuxt and atom-rust; housekeeping stays on Atom CMS
    local latest_rust latest_nuxt
    say ""
    if rust_on; then
        say "  ${green}This hotel already has the Rust website.${reset} Update it with: sudo plusemu-update"
        return
    fi
    BACKEND=rust
    [ "$ARCH" = x64 ] || die "The Rust website needs an x86_64 server. Nothing was changed."
    latest_rust=$(release_version "$ATOM_RUST_REPO" '') || die "Could not find the latest atom-rust release. Check the server's internet connection."
    latest_nuxt=$(release_version "$ATOM_NUXT_REPO" '') || die "Could not find the latest Atom Nuxt release. Check the server's internet connection."
    say "${bold}Switch the website to Rust${reset}"
    say "  The website changes to Atom Nuxt $latest_nuxt (the pages) and atom-rust $latest_rust (the API)."
    say "  Housekeeping stays at $(site_url)/housekeeping. Accounts, rooms and all other data stay."
    say "  A backup is made first. If a step fails, the hotel goes back to the PHP website."
    say "  Players are disconnected, and the website is offline for a few minutes."
    confirm_update "Switch the website now?"
    if is_local; then check_local_ports; fi
    require_update_space
    WORK=$(mktemp -d "$HOTEL_ROOT/.update.XXXXXX")
    TOTAL_STEPS=5

    step "Downloading the Rust website"
    stage_atom_rust "$latest_rust" "$WORK/atom-rust"
    stage_atom_nuxt "$latest_nuxt" "${HOTEL_THEME:-dusk}" "$WORK/atom-nuxt"
    install_redis
    build_housekeeping
    ok "atom-rust $latest_rust and Atom Nuxt $latest_nuxt (${HOTEL_THEME:-dusk} theme)"

    step "Backing up your hotel"
    cp "$NGINX_DIR/sites-available/hotel.conf" "$WORK/hotel.conf"
    begin_record
    pause_hotel || die "$PAUSE_PROBLEM Nothing was changed. Try again later. Details: $LOG"
    create_snapshot
    ok "Your hotel is saved in $SNAPSHOT"
    UPDATE_BACKUP=$SNAPSHOT
    record_change database atom-rust atom-nuxt cms/.env

    step "Installing the Rust website"
    install_atom_rust "$WORK/atom-rust"
    headless_cms
    optimize_cms
    install_atom_nuxt "$WORK/atom-nuxt"
    check_atom_services
    ok "atom-rust and Atom Nuxt work (services atom-rust and atom-nuxt); Atom CMS serves housekeeping only"

    step "Pointing the web server to the Rust website"
    record_change nginx
    use_rust_website || die "Could not change the website part of $NGINX_DIR/sites-available/hotel.conf: it was changed by hand, or nginx refused the change. See $LOG"
    UPDATE_RAN+=" atom-rust atom-nuxt" UPDATE_ENABLED+=" atom-rust atom-nuxt"
    ATOM_RUST=$latest_rust ATOM_NUXT=$latest_nuxt
    save_state
    save_versions
    record_step checking
    resume_hotel || true
    ok "nginx serves the Rust website at $(site_url)"

    step "Checking the hotel"
    get_website_source
    remove_website_builds
    prune_snapshots
    refresh_installed_hotel
    HEALTH_ALERTS=off DISCORD_WEBHOOK_NEW=0
    if [ -n "${DISCORD_WEBHOOK:-}" ]; then HEALTH_ALERTS=on; fi
    install_health_check
    load_installer_files
    derive_settings
    render_guide
    run_health_check
    say ""
    not_started || exit 1
    say "${green}${bold}✓ Your website now runs on Atom Nuxt and atom-rust.${reset}"
    say "  Website: $(site_url)    Housekeeping (Atom CMS): $(site_url)/housekeeping"
    say "  The services atom-rust (port 8100) and atom-nuxt (port 3100) start by themselves when the $(if is_local; then printf PC; else printf server; fi) starts."
    say "  Start everything again with: $(start_all_command)"
    say "  The PHP website themes are removed. Backup from before the switch: $SNAPSHOT"
    say "  Updates bring new atom-rust and Atom Nuxt releases too: sudo plusemu-update"
    say ""
}

php_website_theme() { # php_website_theme <theme>: Atom CMS shows this theme. It is built first when the website does not have it yet.
    local theme=$1 cms=$HOTEL_ROOT/cms
    TOTAL_STEPS=1
    step "Changing the website theme to $theme"
    if [ ! -f "$cms/public/build/$theme/manifest.json" ]; then
        # Without its own build folder, the build would replace the theme that visitors see now.
        grep -qs buildDirectory "$cms/resources/themes/$theme/vite.config.js" ||
            die "Your Atom CMS is too old to change to the $theme theme. Nothing was changed. Update Atom CMS first: sudo plusemu-update --update-cms"
        (cd "$cms" && { [ -f node_modules/.package-lock.json ] || npm ci --no-audit --no-fund; } && npm run "build:$theme") ||
            die "The $theme website theme did not build. The website keeps its theme. Details: $LOG"
    fi
    sql plus -e "UPDATE website_settings SET value = '$theme' WHERE \`key\` = 'theme'" < /dev/null
    HOTEL_THEME=$theme
    save_state
    (cd "$cms" && php artisan optimize:clear)
    optimize_cms
    website_theme_changed "$theme"
}

rust_website_theme() { # rust_website_theme <theme>: the pages of the installed Atom Nuxt release that are built for this theme
    say ""
    say "${bold}Change the website theme to $1${reset}"
    say "  The pages of the website (Atom Nuxt $ATOM_NUXT) are replaced by the ones with this theme."
    say "  ${yellow}Pages that you built yourself are replaced too.${reset} A backup of the pages is made first."
    say "  The website is offline for a few seconds. Players stay in the hotel."
    confirm_update "Change the theme now?"
    WORK=$(mktemp -d "$HOTEL_ROOT/.update.XXXXXX")
    TOTAL_STEPS=3

    step "Downloading the $1 theme"
    stage_atom_nuxt "$ATOM_NUXT" "$1" "$WORK/atom-nuxt"

    step "Backing up the website"
    begin_record
    record_services atom-nuxt || die "$PAUSE_PROBLEM Nothing was changed. Try again later. Details: $LOG"
    create_snapshot 0 0 atom-nuxt
    ok "Saved in $SNAPSHOT"
    UPDATE_BACKUP=$SNAPSHOT

    step "Installing the $1 theme"
    record_change atom-nuxt
    stop_services atom-nuxt || die "$PAUSE_PROBLEM"
    install_atom_nuxt "$WORK/atom-nuxt"
    HOTEL_THEME=$1
    save_state
    if listed atom-nuxt "$UPDATE_RAN"; then start_service atom-nuxt || die "Atom Nuxt didn't start. See: journalctl -u atom-nuxt -n 100"; fi
    # From here the new theme stays, whatever happens.
    record_step checking
    resume_hotel || true
    prune_snapshots
    not_started || exit 1
    website_theme_changed "$1"
}

website_theme_changed() { # website_theme_changed <theme>
    say ""
    say "${green}${bold}✓ Your website now has the $1 theme.${reset} Visitors see it when they reload the page. Updates keep it."
    say "  Change it again at any time with: sudo plusemu-update --website-theme <theme>, with theme one of: atom dusk official"
    say ""
}

find_latest_cms() { # find_latest_cms [emulator dir]: sets latest_cms, and cms_state to new, current, kept (the emulator is too old for a new one) or unknown (could not check)
    local commit
    cms_state=unknown
    latest_cms=$(atom_cms_ref "$@") || return 0
    if [ "$ATOM_REF" != auto ]; then
        # A branch keeps its name when it moves, so the commits decide.
        commit=$(atom_ref_commit "$ATOM_REF") || return 0
        if [ "$commit" = "$(cms_base_commit)" ]; then cms_state=current; else cms_state=new; fi
    elif [ "$latest_cms" = "$ATOM_CMS_PIN" ]; then
        cms_state=kept
    elif [ "$ATOM_CMS" = "$latest_cms" ]; then
        cms_state=current
    else
        cms_state=new
    fi
}

update_main() {
    local check=0 action='' arg theme='' folder latest_emulator latest_client latest_assets latest_rust='' latest_nuxt='' latest_cms=''
    local update_emulator=0 update_client=0 update_assets=0 update_rust=0 update_nuxt=0 update_cms=0 with_cms=0
    local update_database=0 cms_state='' cms_changes=0 cms_commits=0 cms_command='sudo plusemu-update --update-cms' scope=''
    while [ "$#" -gt 0 ]; do
        arg=$1
        shift
        case "$arg" in
            --check) check=1 ;;
            --yes) PLUSEMU_YES=1 ;;
            --update-cms) with_cms=1 ;;
            --with-assets) ;; # the hotel files are always updated now; older guides still name this option
            --setup-backups) die "Run --setup-backups on its own." ;;
            --assets | --rollback | --rust | --install-camera | --with-air | --themes | --language | --language=* | --website-theme | --website-theme=*)
                [ -z "$action" ] || die "Run $action and ${arg%%=*} separately."
                action=${arg%%=*}
                if [ "$action" = --language ]; then
                    if [ "$arg" = --language ]; then
                        LANGUAGE_OPTION=${1:-}
                        if [ "$#" -gt 0 ]; then shift; fi
                    else
                        LANGUAGE_OPTION=${arg#*=}
                    fi
                    if [[ -z $LANGUAGE_OPTION || $LANGUAGE_OPTION == -* ]]; then
                        die "Usage: plusemu-update --language <code>, with code one of: $LANGUAGES"
                    fi
                elif [ "$action" = --website-theme ]; then
                    if [ "$arg" = --website-theme ]; then
                        theme=${1:-}
                        if [ "$#" -gt 0 ]; then shift; fi
                    else
                        theme=${arg#*=}
                    fi
                    theme=${theme,,}
                    [[ $theme == @(atom|dusk|official) ]] || die "Usage: plusemu-update --website-theme <theme>, with theme one of: atom dusk official"
                fi
                ;;
            *) die "Unknown option: $arg. Usage: plusemu-update [--check] [--yes] [--assets] [--rollback] [--setup-backups] [--install-camera] [--install-manager] [--update-manager] [--update-cms] [--with-air] [--language <code>] [--themes] [--website-theme <theme>] [--rust]" ;;
        esac
    done
    if [[ $check == 1 && -n $action && $action != --assets ]]; then
        die "Run --check without $action. Use --check alone or with --assets."
    fi
    case "$action" in
        --install-camera) camera_main; return ;;
        --with-air) air_main; return ;;
        --themes) client_themes_main; return ;;
        --language) language_main; return ;;
    esac
    MODE=update
    LOG=$UPDATE_LOG
    trap 'on_error $LINENO' ERR
    preflight 1
    [ -f "$STATE_FILE" ] || die "No hotel from the PlusEMU installer was found on this server. Install one first."
    exec 9> "$LOCK_FILE"
    flock -n 9 || die "Another update is already running."
    : > "$LOG"
    chmod 600 "$LOG"
    exec >> "$LOG" 2>&1
    # An older state file has no value for these.
    HOTEL_LANGUAGE=en FURNI_LANGUAGE=en CLIENT_THEMES_OFF='' BACKEND=php HOTEL_THEME='' GUIDE_MODE=simple GUIDE_TOKEN=''
    # shellcheck disable=SC1090
    . "$STATE_FILE"
    if is_local; then export PATH=/opt/plusemu-node/bin:$PATH; fi
    # A closed SSH session does not stop the update; other stop signals restore the previous version.
    trap '' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM
    trap 'finish_update; activity_stop' EXIT

    if [ "$check" = 1 ] && unfinished_update; then
        say ""
        say "  ${yellow}An update did not finish. The next update finishes it, undoes it or says what to do.${reset}"
        say "  Install the update with: sudo plusemu-update"
        return
    fi
    if [ "$check" = 0 ]; then
        finish_earlier_update "$action"
    elif [ -f "$(record_file)" ]; then
        say ""
        # shellcheck disable=SC1090,SC2086 # lists of services
        say "  ${yellow}This did not start after the last update: $(. "$(record_file)" && printf '%s\n' $UPDATE_RAN $UPDATE_ENABLED | sort -u | paste -sd ' '). Try again with: sudo plusemu-update${reset}"
    fi
    read_versions "$VERSIONS_FILE"
    [ -x "$HOTEL_ROOT/emulator/Plus Emulator" ] || die "No hotel from the PlusEMU installer was found on this server. Install one first."

    if [ "$action" = --rust ]; then
        switch_to_rust
        return
    fi
    if [ "$action" = --website-theme ]; then
        if rust_on; then rust_website_theme "$theme"; else php_website_theme "$theme"; fi
        return
    fi
    if [ "$action" = --rollback ]; then
        if [ "${ROLLED_BACK:-0}" = 1 ]; then not_started || exit 1; else rollback_update; fi
        return
    fi
    if [ "$action" = --assets ]; then
        add_hotel_files "$check"
        if [ "$check" = 0 ]; then
            use_current_habbicons "$HOTEL_ROOT/client"
            if [ "$HOTEL_LANGUAGE" != en ] || [ "$FURNI_LANGUAGE" != en ]; then language_apply 1; fi
        fi
        return
    fi

    latest_emulator=$(release_version "$EMULATOR_REPO" "$EMULATOR_URL") || die "Could not find the latest PlusEMU release. Check the server's internet connection."
    latest_client=$(release_version "$CLIENT_REPO" "$CLIENT_URL") || die "Could not find the latest Volt release. Check the server's internet connection."
    if [ "$EMULATOR_VERSION" != "$latest_emulator" ]; then update_emulator=1; fi
    if [ "$CLIENT_VERSION" != "$latest_client" ]; then update_client=1; fi
    latest_assets=$(pack_version) || die "Could not find the latest hotel files. Check the server's internet connection."
    if [ "$ASSETS_VERSION" != "$latest_assets" ]; then update_assets=1; fi
    if rust_on; then
        latest_rust=$(release_version "$ATOM_RUST_REPO" '') || die "Could not find the latest atom-rust release. Check the server's internet connection."
        latest_nuxt=$(release_version "$ATOM_NUXT_REPO" '') || die "Could not find the latest Atom Nuxt release. Check the server's internet connection."
        if [ "$ATOM_RUST" != "$latest_rust" ]; then update_rust=1; fi
        if [ "$ATOM_NUXT" != "$latest_nuxt" ]; then update_nuxt=1; fi
    fi
    if [ -d "$HOTEL_ROOT/cms/.git" ]; then
        if [ "$ATOM_REF" != auto ]; then cms_command="sudo ATOM_REF=$ATOM_REF plusemu-update --update-cms"; fi
        # The emulator that this run installs decides which Atom CMS fits, not the one it replaces.
        if [ "$update_emulator" = 1 ] || [ "$update_assets" = 1 ]; then find_latest_cms; else find_latest_cms "$HOTEL_ROOT/emulator"; fi
        if [ "$cms_state" = unknown ] && [ "$with_cms" = 1 ]; then
            die "Could not find the latest Atom CMS release. Check the server's internet connection and ATOM_REF. Nothing was changed."
        fi
        # Atom CMS updates only on request, because owners often change its files.
        if [ "$with_cms" = 1 ] && [ "$cms_state" = new ]; then
            update_cms=1
            cms_changes=$(cms_changed_files | wc -l)
            cms_commits=$(cms_own_commits | wc -l)
        fi
    fi
    say ""
    say "${bold}PlusEMU hotel update${reset}"
    if [ "$update_emulator" = 1 ]; then
        say "  Emulator (PlusEMU): $EMULATOR_VERSION -> ${bold}$latest_emulator${reset}"
    elif [ "$update_assets" = 1 ]; then
        # The emulator release carries the clothing data (Config/figuredata.xml) that matches the stock hotel files.
        update_emulator=1
        say "  Emulator (PlusEMU): $EMULATOR_VERSION (reinstalled to load the new clothing data)"
    else
        say "  Emulator (PlusEMU): $EMULATOR_VERSION (up to date)"
    fi
    if [ "$update_client" = 1 ]; then
        say "  Client (Volt):      $CLIENT_VERSION -> ${bold}$latest_client${reset}"
    else
        say "  Client (Volt):      $CLIENT_VERSION (up to date)"
    fi
    if [ "$update_assets" = 1 ]; then
        say "  Hotel files:        $ASSETS_VERSION -> ${bold}$latest_assets${reset} (about 720 MB)"
    else
        say "  Hotel files:        $ASSETS_VERSION (up to date)"
    fi
    if [ "$update_rust" = 1 ]; then
        say "  atom-rust:          $ATOM_RUST -> ${bold}$latest_rust${reset}"
    elif rust_on; then
        say "  atom-rust:          $ATOM_RUST (up to date)"
    fi
    if [ "$update_nuxt" = 1 ]; then
        say "  Atom Nuxt:          $ATOM_NUXT -> ${bold}$latest_nuxt${reset}"
    elif rust_on; then
        say "  Atom Nuxt:          $ATOM_NUXT (up to date)"
    fi
    if [ "$update_cms" = 1 ]; then
        say "  Atom CMS:           ${ATOM_CMS:-unknown} -> ${bold}$latest_cms${reset}"
        if [ "$cms_changes" -gt 0 ]; then
            say "  ${yellow}You changed $cms_changes Atom CMS file(s). The update replaces them with the new release's files.${reset}"
            say "  ${yellow}The backup keeps your versions. See them with: sudo git -C $HOTEL_ROOT/cms status${reset}"
        fi
        if [ "$cms_commits" -gt 0 ]; then
            say "  ${yellow}You made $cms_commits commit(s) of your own in Atom CMS. The new version does not have them.${reset}"
            say "  ${yellow}The backup keeps them. See them with: sudo git -C $HOTEL_ROOT/cms log${reset}"
        elif ! cms_base_known; then
            say "  ${yellow}The installer cannot tell whether you made commits of your own in Atom CMS, because it does not know which commit was installed.${reset}"
            say "  ${yellow}The new version does not have them, but the backup keeps them. Look with: sudo git -C $HOTEL_ROOT/cms log${reset}"
        fi
    elif [ "$cms_state" = kept ]; then
        say "  Atom CMS:           ${ATOM_CMS:-unknown} (kept: a newer Atom CMS needs a newer emulator)"
    elif [ "$cms_state" = new ]; then
        say "  Atom CMS:           ${ATOM_CMS:-unknown} -> $latest_cms available (update with: $cms_command)"
    elif [ "$cms_state" = current ]; then
        say "  Atom CMS:           ${ATOM_CMS:-$latest_cms} (up to date)"
    elif [ "$cms_state" = unknown ]; then
        say "  Atom CMS:           ${ATOM_CMS:-unknown} (could not check for a new version; it stays as it is)"
    fi
    manager_update_hint
    if [ "$update_emulator" = 0 ] && [ "$update_client" = 0 ] && [ "$update_assets" = 0 ] && [ "$update_rust" = 0 ] && [ "$update_nuxt" = 0 ] && [ "$update_cms" = 0 ]; then
        say ""
        if [ "$check" = 0 ]; then
            use_current_habbicons "$HOTEL_ROOT/client"
            refresh_installed_hotel
            select_client_themes "$HOTEL_ROOT/client-themes"
            if [ "${THEMES_SELECTED:-0}" = 1 ]; then
                apply_client_themes "$HOTEL_ROOT/client-themes" "$HOTEL_ROOT/client"
                remember_client_themes
            fi
        fi
        say "  ${green}Everything is up to date.${reset}"
        if [ "$check" = 0 ]; then not_started || exit 1; fi
        return
    fi
    if [ "$check" = 1 ]; then
        say ""
        if [ "$update_cms" = 1 ]; then say "  Install the update with: $cms_command"; else say "  Install the update with: sudo plusemu-update"; fi
        return
    fi
    if [ "$update_emulator" = 1 ]; then require_processor; fi
    say ""
    say "  Your settings and added files are kept, and a backup is made first."
    if [ "$update_assets" = 1 ]; then
        say "  Stock hotel files are replaced by the new ones. Files you added to hotel-files are kept."
    fi
    if [ "$update_emulator" = 1 ] || [ "$update_cms" = 1 ] || [ "$update_rust" = 1 ]; then
        update_database=1
        say "  Players are disconnected, and the website is offline for a few minutes while the new versions are installed."
    fi
    confirm_update "Update now?"
    # The installed client keeps its release's themes; a new client brings its own, so the question waits for its download.
    if [ "$update_client" = 0 ]; then select_client_themes "$HOTEL_ROOT/client-themes"; fi

    require_update_space "$update_assets" "$update_cms"
    WORK=$(mktemp -d "$HOTEL_ROOT/.update.XXXXXX")
    TOTAL_STEPS=4

    step "Downloading the new versions"
    if [ "$update_emulator" = 1 ]; then
        stage_emulator "$latest_emulator" "$WORK/emulator"
        if [ "$update_assets" = 1 ]; then cp "$WORK/emulator/Config/figuredata.xml" "$WORK/figuredata.xml"; fi
        keep_emulator_files "$HOTEL_ROOT/emulator" "$WORK/emulator"
        camera_settings "$WORK/emulator/Config/config.json"
        if air_on; then air_refresh "$WORK/emulator"; fi
        if [ "$update_assets" = 1 ]; then
            mv "$WORK/figuredata.xml" "$WORK/emulator/Config/figuredata.xml"
            chown plusemu:plusemu "$WORK/emulator/Config/figuredata.xml"
        fi
        ok "PlusEMU $latest_emulator (your settings and added files are kept)"
    fi
    if [ "$update_client" = 1 ]; then
        load_installer_files
        derive_settings
        stage_client "$latest_client" "$WORK/client" "$WORK/client-themes"
        keep_client_files "$HOTEL_ROOT/client" "$WORK/client"
        ok "Volt $latest_client (your configuration and added files are kept)"
    fi
    if [ "$update_assets" = 1 ]; then
        fetch_checked "${ASSET_PACK_URL%/*}" "${ASSET_PACK_URL##*/}" "$WORK/hotel-files.tar.gz" || die "Could not download the hotel files. Nothing was changed. Try again later."
        ok "Hotel files $latest_assets"
    fi
    if [ "$update_rust" = 1 ]; then
        stage_atom_rust "$latest_rust" "$WORK/atom-rust"
        ok "atom-rust $latest_rust"
    fi
    if [ "$update_nuxt" = 1 ]; then
        stage_atom_nuxt "$latest_nuxt" "${HOTEL_THEME:-dusk}" "$WORK/atom-nuxt"
        ok "Atom Nuxt $latest_nuxt"
    fi
    if [ "$update_cms" = 1 ] && [ "$ATOM_REF" = auto ] && [ "$update_emulator" = 1 ] && ! has_user_currencies "$WORK/emulator"; then
        update_cms=0
        say "      ${yellow}Atom CMS stays at ${ATOM_CMS:-its version}: a newer Atom CMS needs a newer emulator than $latest_emulator.${reset}"
    fi
    if [ "$update_cms" = 1 ]; then
        stage_cms "$latest_cms" "$WORK/cms"
        ok "Atom CMS $latest_cms (your settings and uploads are kept)"
    fi
    if [ "$update_client" = 1 ]; then select_client_themes "$WORK/client-themes"; fi

    step "Backing up your hotel"
    begin_record
    if [ "$update_database" = 1 ]; then
        pause_hotel || die "$PAUSE_PROBLEM Nothing was changed. Try again later. Details: $LOG"
    elif [ "$update_nuxt" = 1 ]; then
        record_services atom-nuxt || die "$PAUSE_PROBLEM Nothing was changed. Try again later. Details: $LOG"
    fi
    if [ "$update_assets" = 1 ]; then mkdir -p "$HOTEL_ROOT/hotel-files"; fi
    # An update of only files leaves the database and the running emulator alone, so its backup has only what it changes.
    if [ "$update_database" = 0 ]; then
        if [ "$update_client" = 1 ]; then scope='client client-themes'; elif [ "${THEMES_SELECTED:-0}" = 1 ]; then scope=client; fi
        if [ "$update_nuxt" = 1 ]; then scope+="${scope:+ }atom-nuxt"; fi
    fi
    create_snapshot "$update_assets" "$update_cms" "$scope"
    ok "$(if [ -n "$scope" ]; then printf 'The files that change are'; else printf 'Your hotel is'; fi) saved in $SNAPSHOT"
    UPDATE_BACKUP=$SNAPSHOT

    step "Installing the new versions"
    if [ "$update_emulator" = 1 ]; then
        record_change emulator
        mv "$HOTEL_ROOT/emulator" "$WORK/emulator.old"
        mv "$WORK/emulator" "$HOTEL_ROOT/emulator"
        for folder in backups plugins; do
            if [ -d "$WORK/emulator.old/$folder" ]; then mv "$WORK/emulator.old/$folder" "$HOTEL_ROOT/emulator/$folder"; fi
        done
        owner_folders "$HOTEL_ROOT/emulator" plugins
        chown plusemu:plusemu "$HOTEL_ROOT/emulator/plugins"
        record_change database
        runuser -u plusemu -- env -C "$HOTEL_ROOT/emulator" "./Plus Emulator" --migrate < /dev/null
        ok "PlusEMU $latest_emulator installed and the database updated"
    fi
    if [ "$update_client" = 1 ]; then
        record_change client client-themes
        for folder in plugins themes; do
            if [ -d "$HOTEL_ROOT/client/$folder" ]; then mv "$HOTEL_ROOT/client/$folder" "$WORK/client/$folder"; fi
        done
        owner_folders "$WORK/client" plugins themes
        if [ -n "$(client_theme_ids "$WORK/client-themes")" ]; then
            apply_client_themes "$WORK/client-themes" "$WORK/client" "$HOTEL_ROOT/client-themes"
            if [ -d "$HOTEL_ROOT/client-themes" ]; then mv "$HOTEL_ROOT/client-themes" "$WORK/client-themes.old"; fi
            mv "$WORK/client-themes" "$HOTEL_ROOT/client-themes"
        fi
        mv "$HOTEL_ROOT/client" "$WORK/client.old"
        mv "$WORK/client" "$HOTEL_ROOT/client"
        ok "Volt $latest_client installed"
    elif [ "${THEMES_SELECTED:-0}" = 1 ]; then
        record_change client
        apply_client_themes "$HOTEL_ROOT/client-themes" "$HOTEL_ROOT/client"
    fi
    if [ "$update_assets" = 1 ]; then
        record_change hotel-files
        tar xzf "$WORK/hotel-files.tar.gz" --no-same-owner -C "$HOTEL_ROOT/hotel-files"
        rm -f "$HOTEL_ROOT/hotel-files/.complete" # the marker of installers that never refreshed the pack
        ok "Hotel files $latest_assets installed"
    fi
    if [ "$update_cms" = 1 ]; then
        record_change cms database
        install_staged_cms "$WORK/cms" "$WORK/cms.old"
        ok "Atom CMS $latest_cms installed and the database updated"
    fi
    if [ "$update_rust" = 1 ]; then
        record_change atom-rust database
        install_atom_rust "$WORK/atom-rust"
    fi
    if [ "$update_nuxt" = 1 ]; then
        record_change atom-nuxt
        if [ "$update_database" = 0 ]; then stop_services atom-nuxt || die "$PAUSE_PROBLEM"; fi
        install_atom_nuxt "$WORK/atom-nuxt"
    fi
    if [ "$update_database" = 0 ]; then
        # Atom Nuxt alone changes nothing in the database, so it starts again at once.
        if [ "$update_nuxt" = 1 ]; then write_atom_units; fi
        if listed atom-nuxt "$UPDATE_RAN"; then start_service atom-nuxt || die "Atom Nuxt didn't start. See: journalctl -u atom-nuxt -n 100"; fi
    elif [ "$update_rust" = 1 ] || [ "$update_nuxt" = 1 ]; then
        check_atom_services
    fi
    if [ "$update_rust" = 1 ] || [ "$update_nuxt" = 1 ]; then ok "atom-rust $latest_rust and Atom Nuxt $latest_nuxt are installed (your .env and sessions are kept)"; fi
    EMULATOR_VERSION=$latest_emulator CLIENT_VERSION=$latest_client
    if rust_on; then ATOM_RUST=$latest_rust ATOM_NUXT=$latest_nuxt; fi
    if [ "$update_assets" = 1 ]; then ASSETS_VERSION=$latest_assets; fi
    if [ "$update_cms" = 1 ]; then ATOM_CMS=$latest_cms ATOM_CMS_COMMIT=$(cms_git rev-parse HEAD); fi
    save_versions

    step "Starting the hotel"
    if [ "$update_emulator" = 1 ]; then mkdir -p "$HOTEL_ROOT/camera" && chown plusemu:plusemu "$HOTEL_ROOT/camera"; fi
    if [ "$update_client" = 0 ]; then use_current_habbicons "$HOTEL_ROOT/client"; fi
    if [ "$update_database" = 0 ]; then
        ok "The emulator kept running"
    elif listed plusemu "$UPDATE_RAN"; then
        start_updated_emulator || die "The new emulator didn't start. See: journalctl -u plusemu -n 100"
        ok "The emulator is running"
    else
        ok "The emulator was stopped before the update, so it stays stopped. Start it with: sudo systemctl start plusemu"
    fi
    # From here the update stays, whatever happens.
    record_step checking
    resume_hotel || true
    if [ "$update_emulator" = 1 ]; then
        refresh_camera
    # The camera draws photos with the client, so it loads the new one.
    elif [ "$update_client" = 1 ]; then
        systemctl try-restart plusemu-camera
    fi
    if [ "${THEMES_SELECTED:-0}" = 1 ]; then remember_client_themes; fi
    # The update is done here, so a problem with the language pack never restores the previous version.
    if [ "$HOTEL_LANGUAGE" != en ] || [ "$FURNI_LANGUAGE" != en ]; then language_apply 1; fi
    # The update is done here, so a problem with the AIR client warns and never restores the previous version.
    if [ "${AIR_READY:-0}" = 1 ]; then
        if ! air_server; then say "      ${yellow}$AIR_ERROR${reset}"; fi
        if air_check; then ok "The AIR client works"; else say "      ${yellow}The AIR client does not work yet: $AIR_ERROR See: journalctl -u plusemu -n 100${reset}"; fi
    fi
    if rust_on; then get_website_source; fi
    prune_snapshots
    install_update_command
    refresh_installed_hotel

    say ""
    not_started || exit 1
    say "${green}${bold}✓ Your hotel is up to date.${reset}"
    say "  Emulator: $EMULATOR_VERSION    Client: $CLIENT_VERSION    Hotel files: $ASSETS_VERSION"
    if rust_on; then say "  atom-rust: $ATOM_RUST    Atom Nuxt: $ATOM_NUXT"; fi
    if [ -n "$latest_cms" ]; then say "  Atom CMS: ${ATOM_CMS:-unknown}"; fi
    say "  Players get the new client when they reload the hotel page."
    say "  Backup of the previous version: $SNAPSHOT"
    say "  Undo this update: sudo plusemu-update --rollback"
    say "  Next time, update with: sudo plusemu-update"
    say ""
}

main() {
    local use_r2=no
    trap activity_stop EXIT
    export -n PLUSEMU_CLOUDFLARE_TOKEN
    if [ "${1:-}" = update ] && [ "${2:-}" = --setup-backups ]; then shift; fi
    if [ "${1:-}" = --setup-backups ]; then
        [ "$#" = 1 ] || die "Run --setup-backups on its own."
        preflight 1
        [ -f "$STATE_FILE" ] || die "Install the hotel before running --setup-backups."
        exec 9> "$LOCK_FILE"
        flock -n 9 || die "An update or a backup is running. Try again in a few minutes."
        TOTAL_STEPS=1
        { set +x; } 2> /dev/null
        # shellcheck disable=SC1090
        . "$STATE_FILE"
        step "Setting up backups" > /dev/null
        choose_backups
        if [ "$use_r2" = yes ]; then
            provision_r2 || die "Backup settings unchanged. Retry with: sudo plusemu-update --setup-backups"
        fi
        sync_manager_r2
        install_backup_command
        if [ -f "$HEALTH_COMMAND" ]; then install_health_check; fi
        return
    fi
    local option option_count=$#
    for option in "$@"; do
        if [ "$option" = --install-manager ] || [ "$option" = --update-manager ]; then
            if [ "$#" != 1 ] && ! { [ "$#" = 2 ] && [ "$1" = update ]; }; then
                die "Run $option on its own."
            fi
            if [ "$option" = --update-manager ]; then manager_main update; else manager_main; fi
            return
        fi
    done
    if [ "${1:-}" = update ]; then
        shift
        update_main "$@"
        if [[ " $* " != *" --check "* ]]; then restore_manager_files; fi
        return
    fi
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --guide-mode)
                if [ "$#" -lt 2 ] || [ -z "${2:-}" ]; then
                    die "Usage: install.sh [--local] [--guide-mode simple|advanced] [--remote-database <addresses>|off] [--setup-ssh] [--setup-backups] [--install-camera] [--install-manager] [--update-manager] [--with-air] [--language <code>] [--rust]"
                fi
                GUIDE_MODE_OPTION=$2
                shift 2
                ;;
            --local)
                LOCAL_OPTION=1
                shift
                ;;
            --setup-ssh)
                SETUP_SSH_OPTION=1
                shift
                ;;
            --with-air)
                AIR_OPTION=1
                shift
                ;;
            --rust)
                BACKEND_OPTION=rust
                shift
                ;;
            --language=*)
                LANGUAGE_OPTION=${1#*=}
                shift
                ;;
            --language)
                if [ "$#" -lt 2 ] || [ -z "${2:-}" ]; then die "Usage: install.sh --language <code>, with code one of: $LANGUAGES"; fi
                LANGUAGE_OPTION=$2
                shift 2
                ;;
            --install-camera)
                [ "$option_count" = 1 ] || die "Run --install-camera on its own."
                camera_main
                return
                ;;
            --remote-database)
                if [ "$#" -lt 2 ] || [ -z "${2:-}" ]; then
                    die "Usage: install.sh --remote-database <your PC's IPv4 address>[,<more addresses>] or --remote-database off"
                fi
                REMOTE_DATABASE_OPTION=$2
                shift 2
                ;;
            *) die "Unknown option: $1. Usage: install.sh [--local] [--guide-mode simple|advanced] [--remote-database <addresses>|off] [--setup-ssh] [--setup-backups] [--install-camera] [--install-manager] [--update-manager] [--with-air] [--language <code>] [--rust]" ;;
        esac
    done
    if [ -n "${REMOTE_DATABASE_OPTION:-}" ] && [ -f "$STATE_FILE" ]; then
        [ "$option_count" = 2 ] || die "On an installed hotel, run --remote-database on its own."
        remote_database_main
        return
    fi
    select_guide_mode
    trap 'on_error $LINENO' ERR
    preflight
    require_processor
    # Updates, backups and the health check wait for the installer.
    exec 9> "$LOCK_FILE"
    flock -n 9 || die "An update or a backup is running. Try again in a few minutes."
    : > "$LOG"
    chmod 600 "$LOG"
    exec >> "$LOG" 2>&1
    load_installer_files
    if [ -f "$(record_file)" ]; then
        # shellcheck disable=SC1090
        (
            trap '' INT TERM
            . "$STATE_FILE"
            if is_local; then export PATH=/opt/plusemu-node/bin:$PATH; fi
            finish_earlier_update
        ) || exit 1
    fi
    local first=0 INSTALL_MANAGER=no manager_token=
    if [ ! -f "$STATE_FILE" ]; then first=1; fi
    ask_questions
    if is_local; then
        TOTAL_STEPS=11
        # A first run that stops here keeps no settings, so this PC can still get a server install.
        if ! (check_local_ports); then
            if [ "$first" = 1 ]; then rm -f "$STATE_FILE"; fi
            exit 1
        fi
    fi
    say "  Admin and database passwords are saved in $STATE_FILE. Retrieve them with: sudo cat $STATE_FILE"
    derive_settings
    if air_on; then TOTAL_STEPS=$((TOTAL_STEPS + 2)); fi
    if rust_on; then TOTAL_STEPS=$((TOTAL_STEPS + 1)); fi
    if [ "$INSTALL_MANAGER" = yes ]; then TOTAL_STEPS=$((TOTAL_STEPS + 1)); fi
    if [ "$SETUP_SSH" = yes ]; then
        TOTAL_STEPS=$((TOTAL_STEPS + 1))
        setup_ssh_key
    fi
    install_packages
    install_toolchains
    download_releases
    setup_database
    download_hotel_files
    if air_on; then prepare_air; fi
    start_emulator
    write_client_config
    apply_client_themes "$HOTEL_ROOT/client-themes" "$HOTEL_ROOT/client"
    install_camera
    install_cms
    if rust_on; then install_rust_website; fi
    # A rerun without a chosen language keeps the website language that the owner set.
    if [ -n "${LANGUAGE_OPTION:-${PLUSEMU_LANGUAGE:-}}" ]; then language_website; fi
    language_apply 1
    configure_web
    local offer_r2=no
    if [ ! -f "$BACKUP_COMMAND" ] && [ ! -f "${STATE_FILE%/*}/r2.conf" ] && [ "${PLUSEMU_YES:-0}" != 1 ]; then offer_r2=yes; fi
    secure_server
    write_guide
    install_update_command
    if ! is_local; then
        connect_cloudflare "$offer_r2"
    else
        open_guide "http://localhost/$GUIDE_TOKEN/"
        if [ "$offer_r2" = yes ]; then choose_backups; fi
        if [ "$use_r2" = yes ]; then
            provision_r2 || say "  Backups stay local. Retry with: sudo plusemu-update --setup-backups"
        fi
    fi
    if air_on; then check_air; fi
    if [ "$INSTALL_MANAGER" = yes ]; then
        install_manager optional
        INSTALL_MANAGER=no manager_token=
        save_state
    fi
    restore_manager_files
    finish
}

main "$@"
