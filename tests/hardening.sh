#!/usr/bin/env bash
# shellcheck disable=SC2034 # the overrides are read by the sourced install.sh functions
# Exercise the server hardening steps against fake sshd and session logs, without services or packages.
set -Eeuo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
TEST_DIR=$(mktemp -d)
trap 'code=$?; if ((code)); then cat "$TEST_DIR/log" "$TEST_DIR/terminal" >&4 2> /dev/null; fi; rm -rf "$TEST_DIR"' EXIT
trap 'printf "Failed at line %s\n" "$LINENO" >&2' ERR
# shellcheck disable=SC1090
source <(sed '/^main "\$@"$/d' "$ROOT/install.sh")
exec 4>&1
exec 3> "$TEST_DIR/terminal"
exec > "$TEST_DIR/log" 2>&1

# ---------------------------------------------------------------- SSH

SSHD_DROPIN=$TEST_DIR/sshd_config.d/10-plusemu.conf
SESSION_LOG=''     # what the log says about the sshd process this run descends from
SSHD_VALID=1
HOMES=$TEST_DIR/home
sshd() {
    printf 'sshd %s\n' "$*" >> "$TEST_DIR/calls"
    if [ "$1" = -t ]; then [ "$SSHD_VALID" = 1 ]; return; fi
    if [ -f "$SSHD_DROPIN" ] && grep -q 'PasswordAuthentication no' "$SSHD_DROPIN"; then echo 'passwordauthentication no'; else echo 'passwordauthentication yes'; fi
}
systemctl() { printf 'systemctl %s\n' "$*" >> "$TEST_DIR/calls"; }
session_sshd_pids() { echo 4242; }
sshd_session_log() { [ "$1" = 4242 ] && printf '%s\n' "$SESSION_LOG"; }
getent() { [ "$1" = passwd ] && printf '%s:x:1000:1000::%s:/bin/bash\n' "$2" "$HOMES/$2"; }

run_ssh() { : > "$TEST_DIR/calls"; : > "$TEST_DIR/terminal"; harden_ssh; }
expect_setting() { grep -qx "$1" "$SSHD_DROPIN" || { echo "expected setting: $1"; cat "$SSHD_DROPIN"; exit 1; }; }
expect_no_setting() { if [ -f "$SSHD_DROPIN" ] && grep -q "$1" "$SSHD_DROPIN"; then echo "unexpected setting: $1"; exit 1; fi; }
expect_call() { grep -qx -- "$1" "$TEST_DIR/calls" || { echo "expected call: $1"; cat "$TEST_DIR/calls"; exit 1; }; }
expect_no_call() { if grep -qx -- "$1" "$TEST_DIR/calls"; then echo "unexpected call: $1"; exit 1; fi; }

# This session logged in with a key: password login goes off.
unset SUDO_USER SSH_AUTH_INFO_0
SESSION_LOG='Accepted publickey for root from 192.0.2.7 port 51000 ssh2: ED25519 SHA256:abc'
run_ssh
expect_setting 'PermitRootLogin prohibit-password'
expect_setting 'PasswordAuthentication no'
expect_setting 'KbdInteractiveAuthentication no'
expect_call 'sshd -t'
expect_call 'systemctl try-reload-or-restart ssh.service'
[ "$SSH_PASSWORDS" = off ]

# A rerun from a session that used a password keeps password login off.
SESSION_LOG='Accepted password for root from 192.0.2.7 port 51000 ssh2'
run_ssh
expect_setting 'PasswordAuthentication no'

# Root logged in with a password and has no other way in: nothing changes.
rm -f "$SSHD_DROPIN"
run_ssh
[ ! -e "$SSHD_DROPIN" ]
expect_no_call 'systemctl try-reload-or-restart ssh.service'
[ "$SSH_PASSWORDS" = on ]
grep -q 'password login stays on' "$TEST_DIR/terminal"

# A sudo user without SSH keys logs in as itself: root may only use a key, passwords stay on.
SUDO_USER=alice
mkdir -p "$HOMES/alice/.ssh"
printf '# no keys yet\n\n' > "$HOMES/alice/.ssh/authorized_keys"
run_ssh
expect_setting 'PermitRootLogin prohibit-password'
expect_no_setting 'PasswordAuthentication'
[ "$SSH_PASSWORDS" = on ]
grep -q 'password login stays on' "$TEST_DIR/terminal"

# The sudo user has an SSH key: password login goes off, even when this session used a password.
printf 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExample alice@laptop\n' >> "$HOMES/alice/.ssh/authorized_keys"
run_ssh
expect_setting 'PasswordAuthentication no'
[ "$SSH_PASSWORDS" = off ]

# A key login exposed by sshd (ExposeAuthInfo) counts as well.
unset SUDO_USER
rm -f "$SSHD_DROPIN"
SESSION_LOG=''
SSH_AUTH_INFO_0='publickey ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExample'
run_ssh
expect_setting 'PasswordAuthentication no'
unset SSH_AUTH_INFO_0

# sshd rejects the settings: the previous file comes back and sshd is not reloaded.
before=$(< "$SSHD_DROPIN")
SESSION_LOG='Accepted publickey for root from 192.0.2.7 port 51000 ssh2: ED25519 SHA256:abc'
SSHD_VALID=0
run_ssh
[ "$(< "$SSHD_DROPIN")" = "$before" ]
expect_no_call 'systemctl try-reload-or-restart ssh.service'
SSHD_VALID=1

# No SSH server: nothing is written.
rm -f "$SSHD_DROPIN"
(
    sshd_installed() { false; }
    run_ssh
    [ ! -e "$SSHD_DROPIN" ] && [ "$SSH_PASSWORDS" = none ]
)

# ---------------------------------------------------------------- logs

LOGROTATE_CONF=$TEST_DIR/logrotate.d/plusemu
JOURNALD_DROPIN=$TEST_DIR/journald.conf.d/90-plusemu.conf
HOTEL_ROOT=$TEST_DIR/hotel
mkdir -p "$(dirname "$LOGROTATE_CONF")"

# The first run writes the journal limits and restarts the journal.
: > "$TEST_DIR/calls"
rotate_logs
grep -qx 'SystemMaxUse=1G' "$JOURNALD_DROPIN"
grep -q '/var/log/plusemu-\*.log' "$LOGROTATE_CONF"
expect_call 'systemctl restart systemd-journald'

# A rerun leaves the journal running under the emulator.
: > "$TEST_DIR/calls"
rotate_logs
expect_no_call 'systemctl restart systemd-journald'

# Changed limits are written again and the journal restarts.
echo 'SystemMaxUse=4G' >> "$JOURNALD_DROPIN"
rotate_logs
expect_call 'systemctl restart systemd-journald'
[ "$(grep -c SystemMaxUse "$JOURNALD_DROPIN")" = 1 ]

# ---------------------------------------------------------------- nightly backups

HOTEL_ROOT=$TEST_DIR/hotel
STATE_FILE=$TEST_DIR/etc/plusemu/hotel.env
VERSIONS_FILE=$TEST_DIR/etc/plusemu/versions.env
SSL_DIR=$TEST_DIR/etc/ssl/plusemu
BACKUP_ROOT=$TEST_DIR/backups
NIGHTLY_ROOT=$BACKUP_ROOT/nightly
BACKUP_COMMAND=$TEST_DIR/sbin/plusemu-backup
BACKUP_CRON=$TEST_DIR/cron.d/plusemu-backup
BACKUP_LOG=$TEST_DIR/plusemu-backup.log
HEALTH_COMMAND=$TEST_DIR/sbin/plusemu-health
LOCK_FILE=$TEST_DIR/update.lock
KEEP_BACKUPS=3
mkdir -p "$HOTEL_ROOT"/{emulator/Config,emulator/backups,client/configuration,client/assets,cms/storage/app/public,cms/storage/logs,hotel-files/gamedata,hotel-files/assets} \
    "$(dirname "$STATE_FILE")" "$SSL_DIR" "$TEST_DIR/fakebin"
echo '{"Database": {}}' > "$HOTEL_ROOT/emulator/Config/config.json"
echo 'binary' > "$HOTEL_ROOT/emulator/Plus Emulator"
echo 'old dump' > "$HOTEL_ROOT/emulator/backups/old.sql"
echo '{}' > "$HOTEL_ROOT/client/configuration/ui-config.json"
echo 'bundle' > "$HOTEL_ROOT/client/assets/index.js"
echo 'APP_KEY=secret' > "$HOTEL_ROOT/cms/.env"
echo 'avatar' > "$HOTEL_ROOT/cms/storage/app/public/avatar.png"
echo 'log' > "$HOTEL_ROOT/cms/storage/logs/laravel.log"
echo 'texts' > "$HOTEL_ROOT/hotel-files/gamedata/ExternalTexts.json"
echo 'furni' > "$HOTEL_ROOT/hotel-files/assets/chair.hab"
mkdir -p "$HOTEL_ROOT"/{emulator/plugins/.data/levels,emulator/plugins/.staging/levels,client/plugins/battlepass,client/themes/neon}
echo 'plugin' > "$HOTEL_ROOT/emulator/plugins/levels.dll"
echo '{"xp": 5}' > "$HOTEL_ROOT/emulator/plugins/.data/levels/state.json"
echo 'staged copy' > "$HOTEL_ROOT/emulator/plugins/.staging/levels/levels.dll"
echo '{"id": "battlepass"}' > "$HOTEL_ROOT/client/plugins/battlepass/plugin.json"
echo '{"id": "neon"}' > "$HOTEL_ROOT/client/themes/neon/theme.json"
echo "DB_PASSWORD='x'" > "$STATE_FILE"
echo "EMULATOR_VERSION='v1'" > "$VERSIONS_FILE"
echo 'certificate' > "$SSL_DIR/cert.pem"
# The update's own snapshots and gamedata copies share the backup folder.
mkdir -p "$BACKUP_ROOT/20260101-000000-000000000" "$BACKUP_ROOT/gamedata-abc"
cat > "$TEST_DIR/fakebin/mariadb-dump" <<'FAKE'
#!/usr/bin/env bash
echo 'CREATE TABLE users (id INT);'
FAKE
cat > "$TEST_DIR/fakebin/mariadb" <<'FAKE'
#!/usr/bin/env bash
echo 1
FAKE
printf '#!/usr/bin/env bash\necho header\necho fs 50000 100 49900\n' > "$TEST_DIR/fakebin/df"
chmod +x "$TEST_DIR/fakebin/"*
export PATH=$TEST_DIR/fakebin:$PATH

backups() { find "$NIGHTLY_ROOT" -mindepth 1 -maxdepth 1 -type d | sort; }

# The installed command runs on its own, as cron runs it.
MANAGER_DIR=$TEST_DIR/manager
mkdir -p "$MANAGER_DIR/storage/app"
touch "$MANAGER_DIR/.plusemu-installer"
echo APP_KEY=test > "$MANAGER_DIR/.env"
python3 - "$MANAGER_DIR/storage/app/manager.sqlite" <<'PYTHON'
import sqlite3, sys
with sqlite3.connect(sys.argv[1]) as db:
    db.execute('create table users (name text)')
    db.execute("insert into users values ('admin')")
PYTHON
install_backup_command
[ -x "$BACKUP_COMMAND" ]
grep -Fq "0 4,10,16,22 * * * root $BACKUP_COMMAND" "$BACKUP_CRON"
mkdir -p "$NIGHTLY_ROOT/20200101-040000-000000000"
touch -d '8 days ago' "$NIGHTLY_ROOT/20200101-040000-000000000"
for ((i = 0; i < 9; i++)); do "$BACKUP_COMMAND" >> "$BACKUP_LOG" 2>&1; done
[ "$(backups | wc -l)" = 9 ]
latest=$(backups | tail -1)
[[ ${latest##*/} =~ ^[0-9]{8}-[0-9]{6}-[0-9]+$ ]]
[ "$(gunzip -c "$latest/database.sql.gz")" = 'CREATE TABLE users (id INT);' ]
files=$(tar -tzf "$latest/hotel.tar.gz")
for kept in emulator/Config/config.json client/configuration/ui-config.json cms/.env cms/storage/app/public/avatar.png hotel-files/gamedata/ExternalTexts.json \
    emulator/plugins/levels.dll emulator/plugins/.data/levels/state.json client/plugins/battlepass/plugin.json client/themes/neon/theme.json; do
    grep -qx "$kept" <<< "$files" || { echo "missing from the backup: $kept"; exit 1; }
done
# Files that come back with a download or an update are left out, and so are the emulator's staged plugin copies.
for left in 'emulator/Plus Emulator' emulator/backups/old.sql client/assets/index.js hotel-files/assets/chair.hab cms/storage/logs/laravel.log \
    emulator/plugins/.staging/levels/levels.dll; do
    if grep -qx "$left" <<< "$files"; then echo "backed up a downloadable file: $left"; exit 1; fi
done
settings=$(tar -tzf "$latest/settings.tar.gz")
[ "$(tar -xOf "$latest/settings.tar.gz" manager/.env)" = APP_KEY=test ]
tar -xOf "$latest/settings.tar.gz" manager/manager.sqlite > "$TEST_DIR/restore.db"
python3 - "$TEST_DIR/restore.db" <<'PYTHON'
import sqlite3, sys
assert sqlite3.connect(sys.argv[1]).execute('select name from users').fetchone() == ('admin',)
PYTHON
for kept in "${STATE_FILE#/}" "${VERSIONS_FILE#/}" "${SSL_DIR#/}/cert.pem"; do
    grep -qx "$kept" <<< "$settings" || { echo "missing from the settings backup: $kept"; exit 1; }
done
[ "$(stat -c %a "$NIGHTLY_ROOT")" = 700 ]

# Pruning keeps the update's snapshots, and the update's pruning keeps the nightly backups.
[ -d "$BACKUP_ROOT/20260101-000000-000000000" ] && [ -d "$BACKUP_ROOT/gamedata-abc" ]
prune_snapshots
[ "$(backups | wc -l)" = 9 ]

# Updates of only the client never push out the backups that hold the database.
for number in 1 2 3 4; do
    mkdir "$BACKUP_ROOT/2026010$number-000000-000000001" "$BACKUP_ROOT/2026020$number-000000-000000001"
    echo client > "$BACKUP_ROOT/2026020$number-000000-000000001/parts.txt"
done
prune_snapshots
[ "$(cd "$BACKUP_ROOT" && echo 2026*-000000001)" = "$(printf '2026%s-000000-000000001 ' 0102 0103 0104 0202 0203 0204 | sed 's/ $//')" ]
mkdir -p "$BACKUP_ROOT/20260101-000000-000000000"

# An unfinished backup is removed by the next one.
mkdir "$NIGHTLY_ROOT/20260102-000000-000000000.partial"
"$BACKUP_COMMAND" >> "$BACKUP_LOG" 2>&1
[ ! -e "$NIGHTLY_ROOT/20260102-000000-000000000.partial" ]
[ "$(backups | wc -l)" = 10 ]

# Configure R2 on the installed hotel without running the rest of the installer.
export UPLOAD_DIR=$TEST_DIR/upload
mkdir "$UPLOAD_DIR"
cat > "$TEST_DIR/fakebin/rclone" <<'FAKE'
#!/usr/bin/env bash
set -eu
echo "$*" >> "$UPLOAD_DIR/calls"
[ "$1" = --config ] && [ "$(stat -c %a "$2")" = 600 ] || exit 1
[ ! -e "$UPLOAD_DIR/fail" ] || exit 1
case "$3" in
    lsf) exit 0 ;;
    copyto) cp "$4" "$UPLOAD_DIR/archive.tar"; cp "$4" "$UPLOAD_DIR/${5##*/}" ;;
    *) exit 1 ;;
esac
FAKE
chmod +x "$TEST_DIR/fakebin/rclone"
RCLONE=$TEST_DIR/sbin/rclone
install_rclone() { cp "$TEST_DIR/fakebin/rclone" "$RCLONE"; }
preflight() { :; }
FAKE_ACCOUNT=0123456789abcdef0123456789abcdef
FAKE_KEY=1123456789abcdef0123456789abcdef
FAKE_GROUP=2123456789abcdef0123456789abcdef
cf_api() {
    [ "$CLOUDFLARE_TOKEN" = temporary-setup-token ] || return 1
    echo "$1 $2" >> "$UPLOAD_DIR/api"
    case "$1 $2" in
        'GET /accounts?per_page=2')
            CF_BODY=$(jq -nc --arg id "$FAKE_ACCOUNT" '{result:[{id:$id}]}')
            if [ -e "$UPLOAD_DIR/many" ]; then CF_BODY='{"result":[{},{}]}'; fi ;;
        "GET /accounts/$FAKE_ACCOUNT/tokens/permission_groups?name=Workers%20R2%20Storage%20Bucket%20Item%20Write")
            CF_BODY=$(jq -nc --arg id "$FAKE_GROUP" '{result:[{name:"Workers R2 Storage Bucket Item Write",id:$id}]}') ;;
        "POST /accounts/$FAKE_ACCOUNT/r2/buckets")
            jq -er '.name | select(test("^plusemu-backups-[0-9a-f]{12}$"))' <<< "$3" > "$UPLOAD_DIR/bucket" || return 1
            CF_BODY="{\"result\":$3}" ;;
        "PUT /accounts/$FAKE_ACCOUNT/r2/buckets/"*/lock)
            [ "$2" = "/accounts/$FAKE_ACCOUNT/r2/buckets/$(cat "$UPLOAD_DIR/bucket")/lock" ] || return 1
            jq -e '.rules[0] | .enabled and .prefix == "plusemu/" and .condition == {type:"Age",maxAgeSeconds:604800}' <<< "$3" > /dev/null || return 1
            [ ! -e "$UPLOAD_DIR/deny-lock" ] || return 1
            touch "$UPLOAD_DIR/locked" ;;
        "POST /accounts/$FAKE_ACCOUNT/tokens")
            [ -e "$UPLOAD_DIR/locked" ] || return 1
            jq -e --arg resource "com.cloudflare.edge.r2.bucket.${FAKE_ACCOUNT}_default_$(cat "$UPLOAD_DIR/bucket")" --arg group "$FAKE_GROUP" \
                '.policies == [{effect:"allow",resources:{($resource):"*"},permission_groups:[{id:$group}]}]' <<< "$3" > /dev/null || return 1
            CF_BODY=$(jq -nc --arg id "$FAKE_KEY" '{result:{id:$id,value:"backup-only-token"}}') ;;
        "DELETE /accounts/$FAKE_ACCOUNT/r2/buckets/"*)
            [ "$2" = "/accounts/$FAKE_ACCOUNT/r2/buckets/$(cat "$UPLOAD_DIR/bucket")" ] || return 1
            touch "$UPLOAD_DIR/removed" ;;
        "DELETE /accounts/$FAKE_ACCOUNT/tokens/$FAKE_KEY") touch "$UPLOAD_DIR/revoked" ;;
        *) return 1 ;;
    esac
}
ask() {
    if [ "$1" = link ]; then printf -v "$1" no; else printf -v "$1" '%s' "${CHOICE:-yes}"; fi
}
unset PLUSEMU_YES
export PLUSEMU_CLOUDFLARE_TOKEN=temporary-setup-token
config=$(dirname "$STATE_FILE")/r2.conf
touch "$UPLOAD_DIR/many"
(main --setup-backups) || true
[ ! -e "$UPLOAD_DIR/bucket" ] && [ ! -e "$config" ] || exit 1
rm "$UPLOAD_DIR/many"
touch "$UPLOAD_DIR/deny-lock"
(main --setup-backups) || true
[ ! -e "$config" ] || exit 1
if grep -q "POST /accounts/$FAKE_ACCOUNT/tokens" "$UPLOAD_DIR/api"; then exit 1; fi
[ -f "$UPLOAD_DIR/removed" ]
rm "$UPLOAD_DIR/deny-lock" "$UPLOAD_DIR/removed"
(set -x; main update --setup-backups) 2>> "$TEST_DIR/trace"
[ -x "$RCLONE" ]
grep -qx "endpoint = https://$FAKE_ACCOUNT.r2.cloudflarestorage.com" "$config"
grep -qx "access_key_id = $FAKE_KEY" "$config"
hash=$(printf %s backup-only-token | sha256sum | cut -d' ' -f1)
grep -qx "secret_access_key = $hash" "$config"
saved=$(sha256sum "$config")
(CHOICE=keep; main --setup-backups)
[ "$(sha256sum "$config")" = "$saved" ]
"$BACKUP_COMMAND" >> "$BACKUP_LOG" 2>&1
grep -Fq "r2:$(cat "$UPLOAD_DIR/bucket")/plusemu/$(basename "$(backups | tail -1)").tar" "$UPLOAD_DIR/calls"
if grep -Eq "temporary-setup-token|backup-only-token|$hash" "$UPLOAD_DIR/calls" "$BACKUP_COMMAND" "$BACKUP_LOG" "$TEST_DIR/terminal" "$TEST_DIR/trace" "$STATE_FILE"; then
    echo 'R2 secret exposed'
    exit 1
fi
tar -xOf "$UPLOAD_DIR/archive.tar" database.sql.gz | gzip -dc | grep -q 'CREATE TABLE'
touch "$UPLOAD_DIR/fail"
if "$BACKUP_COMMAND" >> "$BACKUP_LOG" 2>&1; then echo 'upload failure ignored'; exit 1; fi
[ "$(backups | wc -l)" = 12 ]
missed=$(basename "$(backups | tail -1)")
[ -s "$(backups | tail -1)/database.sql.gz" ]
(CHOICE=new; main --setup-backups) || true
[ -f "$UPLOAD_DIR/revoked" ]
[ -f "$UPLOAD_DIR/removed" ]
[ "$(sha256sum "$config")" = "$saved" ]
rm "$UPLOAD_DIR/fail"
stage=$(mktemp -d "$BACKUP_ROOT/manager-XXXXXXXX")
echo assets > "$stage/manager-assets.zip"
uploads=$(grep -c ' copyto ' "$UPLOAD_DIR/calls")
"$BACKUP_COMMAND" --manager-assets "${stage##*/}" >> "$BACKUP_LOG" 2>&1
[ -s "$UPLOAD_DIR/$missed.tar" ]
if [ "$(tar -xOf "$UPLOAD_DIR/$(basename "$(backups | tail -1)").tar" manager-assets.zip)" != assets ]; then
    echo 'R2 archive missing Manager assets'
    exit 1
fi
[ "$(grep -c ' copyto ' "$UPLOAD_DIR/calls")" = "$((uploads + 2))" ]
[ "$(cat "$(backups | tail -1)/manager-assets.zip")" = assets ]
[ ! -e "$stage/manager-assets.zip" ]
if "$BACKUP_COMMAND" --manager-assets 'manager-../other' 2> "$TEST_DIR/asset-error"; then
    echo 'Accepted an unsafe Manager asset source'
    exit 1
fi
grep -Fq 'Invalid Manager asset directory' "$TEST_DIR/asset-error" || { echo 'Missing Manager directory diagnostic'; exit 1; }
if "$BACKUP_COMMAND" --manager-assets "${stage##*/}" 2> "$TEST_DIR/asset-error"; then
    echo 'Accepted a missing Manager asset archive'
    exit 1
fi
grep -Fq 'Missing or unsafe Manager asset archive' "$TEST_DIR/asset-error"

if ! "$BACKUP_COMMAND" --manager-scope database >> "$BACKUP_LOG" 2>&1; then
    echo 'Database-only backup failed'
    exit 1
fi
latest=$(backups | tail -1)
[ -s "$latest/database.sql.gz" ] && [ ! -e "$latest/hotel.tar.gz" ] && [ ! -e "$latest/settings.tar.gz" ] || exit 1
[ "$(tar -tf "$UPLOAD_DIR/archive.tar")" = database.sql.gz ]
grep -Fq "/plusemu/${latest##*/}-database.tar" "$UPLOAD_DIR/calls"

echo files > "$stage/manager-assets.zip"
mkdir "$TEST_DIR/offline"
for program in mariadb mariadb-dump; do
    printf '#!/usr/bin/env bash\nexit 1\n' > "$TEST_DIR/offline/$program"
    chmod +x "$TEST_DIR/offline/$program"
done
PATH="$TEST_DIR/offline:$PATH" "$BACKUP_COMMAND" --manager-scope files --manager-assets "${stage##*/}" >> "$BACKUP_LOG" 2>&1
latest=$(backups | tail -1)
[ ! -e "$latest/database.sql.gz" ]
[ "$(tar -tf "$UPLOAD_DIR/archive.tar" | sort)" = $'hotel.tar.gz\nmanager-assets.zip\nsettings.tar.gz' ]
grep -Fq "/plusemu/${latest##*/}-files.tar" "$UPLOAD_DIR/calls"

touch "$UPLOAD_DIR/fail"
echo retry-assets > "$stage/manager-assets.zip"
if "$BACKUP_COMMAND" --manager-assets "${stage##*/}" >> "$BACKUP_LOG" 2>&1; then
    echo 'Manager upload failure ignored'
    exit 1
else
    [ "$?" = 74 ]
fi
[ "$(cat "$(backups | tail -1)/manager-assets.zip")" = retry-assets ]
pending=$(backups | tail -1)
rm "$UPLOAD_DIR/fail"
"$BACKUP_COMMAND" >> "$BACKUP_LOG" 2>&1
[ "$(grep -cF "/plusemu/${pending##*/}.tar" "$UPLOAD_DIR/calls")" = 2 ]
CHOICE=local
(main --setup-backups)
[ ! -e "$config" ]
grep -qi 'revoke' "$TEST_DIR/terminal"
"$BACKUP_COMMAND" >> "$BACKUP_LOG" 2>&1

# A failed database dump keeps the previous backups and reports the failure.
printf '#!/usr/bin/env bash\nexit 2\n' > "$TEST_DIR/fakebin/mariadb-dump"
before=$(backups)
if "$BACKUP_COMMAND" >> "$BACKUP_LOG" 2>&1; then echo 'a failed dump was reported as a backup'; exit 1; fi
[ "$(backups | grep -v '\.partial$')" = "$before" ]

# A running update holds the lock: the backup waits, then gives up without a new backup.
printf '#!/usr/bin/env bash\necho dump\n' > "$TEST_DIR/fakebin/mariadb-dump"
flock "$LOCK_FILE" sleep 3 &
sleep 0.5
before=$(backups | grep -v '\.partial$')
if BACKUP_LOCK_WAIT=1 "$BACKUP_COMMAND" >> "$BACKUP_LOG" 2>&1; then echo 'backed up during an update'; exit 1; fi
[ "$(backups | grep -v '\.partial$')" = "$before" ]
wait

printf 'Bash hardening checks passed\n' >&4
