#!/usr/bin/env bash
# shellcheck disable=SC2034 # the overrides are read by the sourced install.sh functions
# Exercise the real update mode against fake releases, without services, packages or network.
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

HOTEL_ROOT=$TEST_DIR/hotel
STATE_FILE=$TEST_DIR/etc/hotel.env
VERSIONS_FILE=$TEST_DIR/etc/versions.env
BACKUP_ROOT=$TEST_DIR/backups
NIGHTLY_ROOT=$BACKUP_ROOT/nightly
BACKUP_COMMAND=$TEST_DIR/bin/plusemu-backup
BACKUP_CRON=$TEST_DIR/cron.d/plusemu-backup
NGINX_DIR=$TEST_DIR/nginx
UPDATE_COMMAND=$TEST_DIR/bin/plusemu-update
UPDATE_LOG=$TEST_DIR/update.log
LOCK_FILE=$TEST_DIR/update.lock
RELEASES=$TEST_DIR/releases
UNIT_DIR=$TEST_DIR/systemd
MANAGER_DIR=$TEST_DIR/plus-manager
MIGRATION=ok
NGINX_TEST=ok
KILL_AT=''
ATOM_REPO=file://$TEST_DIR/atom-source
ATOM_MIGRATION=ok
ATOM_BUILD=ok

preflight() { ARCH=x64; }
uname() { echo x86_64; }
CPUINFO=$TEST_DIR/cpuinfo
printf 'flags\t\t: fpu sse2 pni cx16 ssse3 sse4_1 sse4_2 popcnt\n' > "$CPUINFO"
load_installer_files() { TEMPLATES=$ROOT/templates; }
chown() { printf '%s\n' "$*" >> "$TEST_DIR/chown"; }
pgrep() { return 1; }
sleep() { :; }
mkdir -p "$UNIT_DIR"
touch "$UNIT_DIR/plus-manager.service"
# shellcheck source=tests/services.sh
. "$ROOT/tests/services.sh"
# The database is a file. Whatever runs in the hotel writes to it at the moments below, as players and visitors do.
hotel_tables > "$TEST_DIR/database"
: > "$TEST_DIR/played"
website_runs() { [ -d "$HOTEL_ROOT/cms" ] && [ ! -e "$HOTEL_ROOT/cms/storage/framework/maintenance.php" ]; }
scheduler_runs() { [ -d "$HOTEL_ROOT/cms" ] && [ ! -e "$HOTEL_ROOT/cms/storage/framework/down" ]; }
players_play() {
    local writer
    for writer in plusemu plus-manager website scheduler; do
        case $writer in
            website | scheduler) "${writer}_runs" || continue ;;
            *) service_runs "$writer" || continue ;;
        esac
        printf '%s wrote %s\n' "$writer" "$(wc -l < "$TEST_DIR/played")" | tee -a "$TEST_DIR/database" >> "$TEST_DIR/played"
    done
}
hotel_runs() { # hotel_runs [service that stays stopped]: everything runs, and the database has everything that players did
    local lost
    if ! website_runs || ! scheduler_runs; then echo 'the website is still paused'; return 1; fi
    if [ "$(stopped_services)" != "${1:-}" ]; then echo "stopped: $(stopped_services)"; return 1; fi
    if [ -n "$(disabled_services)" ]; then echo "disabled: $(disabled_services)"; return 1; fi
    if [ -e "$TEST_DIR/etc/update-record" ]; then echo 'the record of the update was not removed'; return 1; fi
    if ls -d "$HOTEL_ROOT"/.[a-z]* 2> /dev/null; then echo 'temporary files were left'; return 1; fi
    lost=$(grep -vxFf "$TEST_DIR/database" "$TEST_DIR/played") || true
    if [ -n "$lost" ]; then echo "lost: $lost"; return 1; fi
}
kill_at() { if [ "$KILL_AT" = "$1" ]; then kill "-${KILL_WITH:-KILL}" "$UPDATE_PID" "$BASHPID"; fi; } # the update is killed at this moment
nginx() { printf 'nginx %s\n' "$*" >> "$TEST_DIR/calls"; [ "$NGINX_TEST" = ok ]; }
runuser() {
    printf 'runuser %s\n' "$*" >> "$TEST_DIR/calls"
    if [[ $* == *--migrate* ]]; then players_play; fi
    if [ "$MIGRATION" = interrupted ]; then kill -TERM "$BASHPID"; fi
    if [ "$MIGRATION" = ctrl-c ]; then kill -INT "$BASHPID"; fi
    [ "$MIGRATION" = ok ]
}
mariadb-dump() {
    echo dump >> "$TEST_DIR/calls"
    cat "$TEST_DIR/database"
    echo '-- Dump completed on 2026-12-21 10:00:00'
    players_play
}
sql() {
    printf 'sql %s\n' "$*" >> "$TEST_DIR/calls"
    if [[ $* == *"'theme'"* ]]; then echo dusk; fi
    if [[ $* == *'DROP DATABASE'* ]]; then : > "$TEST_DIR/database"; fi
    if [ "$*" = plus ]; then tee -a "$TEST_DIR/database" >> "$TEST_DIR/sql-input"; else cat >> "$TEST_DIR/sql-input"; fi
}
# The website's tools: each records where it ran, and the release's version.txt marks what it built.
composer() { printf 'composer %s in %s\n' "$*" "$PWD" >> "$TEST_DIR/calls"; mkdir -p vendor && cp version.txt vendor/autoload.php; }
npm() {
    printf 'npm %s in %s\n' "$*" "$PWD" >> "$TEST_DIR/calls"
    case $1 in
        ci) rm -rf node_modules && mkdir node_modules ;;
        run)
            [ "$ATOM_BUILD" = ok ] || return 1
            local out=public/build
            if [ "$2" = build:housekeeping ]; then out=public/build-housekeeping; fi
            mkdir -p "$out" && cp version.txt "$out/manifest.json" ;;
    esac
}
php() {
    printf 'php %s in %s\n' "$*" "$PWD" >> "$TEST_DIR/calls"
    if [ "$*" = 'artisan migrate --force' ]; then players_play; fi
    [[ $* != 'artisan migrate --force' || $ATOM_MIGRATION == ok ]]
}
curl() {
    local arg url='' out='' prev=''
    for arg in "$@"; do
        if [ "$prev" = -o ]; then out=$arg; fi
        if [[ $arg == http* ]]; then url=$arg; fi
        prev=$arg
    done
    if [[ ${GITHUB:-} == offline && $url == https://github.com/* ]]; then return 6; fi
    case $url in
        https://github.com/plus-emulator/PlusEMU/releases/latest)
            printf 'https://github.com/plus-emulator/PlusEMU/releases/tag/%s' "$LATEST_EMULATOR" ;;
        https://github.com/plus-emulator/Volt/releases/latest)
            printf 'https://github.com/plus-emulator/Volt/releases/tag/%s' "$LATEST_CLIENT" ;;
        https://github.com/atom-projects/atom-cms/releases/latest)
            [ "$LATEST_ATOM" != offline ] || return 6
            printf 'https://github.com/atom-projects/atom-cms/releases/tag/%s' "$LATEST_ATOM" ;;
        https://github.com/atom-projects/atom-rust/releases/latest)
            printf 'https://github.com/atom-projects/atom-rust/releases/tag/%s' "$LATEST_RUST" ;;
        https://github.com/atom-projects/atom-nuxt/releases/latest)
            printf 'https://github.com/atom-projects/atom-nuxt/releases/tag/%s' "$LATEST_NUXT" ;;
        https://github.com/*/releases/download/*)
            local file=$RELEASES/${url#https://github.com/*/releases/download/}
            if [ ! -f "$file" ]; then
                if [[ " $* " == *' -w '* ]]; then printf 404; return 0; fi
                return 22
            fi
            if [ -n "$out" ]; then cp "$file" "$out"; else cat "$file"; fi
            if [[ " $* " == *' -w '* ]]; then printf 200; fi ;;
        http://127.0.0.1:8080/*)
            if grep -qs "UPDATE_STEP='checking'" "$TEST_DIR/etc/update-record"; then kill_at start; fi
            if ! service_runs plusemu || [[ ${BROKEN_EMULATOR:-} && $(< "$emulator/Plus Emulator") == *"$BROKEN_EMULATOR" ]]; then
                if [[ " $* " == *' -w '* ]]; then printf 000; fi
                return 7
            fi
            if [[ " $* " == *' -w '* ]]; then printf 200; fi ;;
        http://127.0.0.1:8000/login) service_runs plus-manager ;;
        https://assets.test/air/*)
            [ -f "$RELEASES/air/${url##*/}" ] || return 22
            cp "$RELEASES/air/${url##*/}" "$out" ;;
        *) return 7 ;;
    esac
}

make_emulator_release() { # make_emulator_release <tag>
    local dir=$TEST_DIR/build/$1
    mkdir -p "$dir/Config" "$dir/Database" "$dir/plugins" "$RELEASES/$1"
    printf 'emulator %s\n' "$1" > "$dir/Plus Emulator"
    chmod 755 "$dir/Plus Emulator"
    printf '%s' "$1" > "$dir/new-$1.dll"
    # A release never brings files into the owner's plugins folder, even when it ships some.
    printf 'stock\n' > "$dir/plugins/stock.dll"
    printf '\xEF\xBB\xBF{"Database": {"Password": "", "Port": 3306, "Timeout": 30}, "NewSection": {"Enabled": true}}\n' > "$dir/Config/config.json"
    printf 'default nlog\n' > "$dir/Config/nlog.config"
    printf 'default figuredata\n' > "$dir/Config/figuredata.xml"
    # shellcheck disable=SC2016 # the backticks are SQL
    printf 'schema %s\nCREATE TABLE `user_currencies` (id INT);\n' "$1" > "$dir/Database/FreshInstall.sql"
    tar -C "$dir" -czf "$RELEASES/$1/plusemu-linux-x64.tar.gz" .
    (cd "$RELEASES/$1" && sha256sum plusemu-linux-x64.tar.gz > SHA256SUMS)
}

make_client_release() { # make_client_release <tag> [habbicon set the release ships]
    local dir=$TEST_DIR/build/$1
    mkdir -p "$dir/assets" "$dir/configuration" "$dir/plugins" "$dir/themes/demo" "$RELEASES/$1"
    if [ -n "${2:-}" ]; then mkdir -p "$dir/habbicons/$2" && printf 'icons\n' > "$dir/habbicons/$2/icons.png"; fi
    printf 'client %s\n' "$1" > "$dir/index.html"
    printf 'bundle\n' > "$dir/assets/index-$1.js"
    # The release ships its own default settings; the updater adds the ones a hotel lacks.
    printf '{"hotel.name": "Example Hotel", "collectibles.hub.enabled": true}\n' > "$dir/configuration/ui-config.example"
    printf '{"socket.url": "wss://example.invalid/game", "room.planes.direct": true}\n' > "$dir/configuration/renderer-config.json.example.json"
    printf '{"pets": []}\n' > "$dir/configuration/pets.json"
    printf 'builder\n' > "$dir/plugins/room-builder.js"
    printf '{"id": "demo"}\n' > "$dir/themes/demo/theme.json"
    (cd "$dir" && python3 -m zipfile -c "$RELEASES/$1/volt-client.zip" index.html assets configuration plugins themes ${2:+habbicons})
}

atom_source=$TEST_DIR/atom-source
make_atom_release() { # make_atom_release <tag>: a commit of the website with that tag; each release has its own migration
    mkdir -p "$atom_source/database/migrations" "$atom_source/resources/themes/dusk" "$atom_source/bootstrap/cache"
    if [ ! -d "$atom_source/.git" ]; then
        git init -q "$atom_source"
        printf '%s\n' /vendor /node_modules /public/build /public/build-housekeeping /public/storage \
            /public/assets/images/generated-logos '/storage/*' '/bootstrap/cache/*.php' .env > "$atom_source/.gitignore"
        printf '{"scripts": {"build:dusk": "vite", "build:housekeeping": "vite"}}\n' > "$atom_source/package.json"
        printf 'artisan\n' > "$atom_source/artisan"
        mkdir -p "$atom_source/public"
        printf 'index\n' > "$atom_source/public/index.php"
        printf 'old\n' > "$atom_source/database/migrations/old.php"
        touch "$atom_source/bootstrap/cache/.gitignore" "$atom_source/resources/themes/dusk/app.css"
    else
        # A release can remove an old migration; an update must not keep it.
        rm -f "$atom_source/database/migrations/old.php"
    fi
    printf '%s\n' "$1" > "$atom_source/version.txt"
    printf '%s\n' "$1" > "$atom_source/database/migrations/$1.php"
    git -C "$atom_source" add -A
    git -C "$atom_source" -c user.name=Atom -c user.email=atom@example.com commit -qm "$1"
    git -C "$atom_source" tag "$1"
}

# Each run gets its own process state; set -e is re-enabled because a negated subshell disables it.
run_update() { (set -e; update_main "$@") < /dev/null; }
fails() {
    set +e
    run_update "$@"
    local status=$?
    set -e
    [ "$status" -ne 0 ]
}
make_hotel_files() { # make_hotel_files <revision>: the stock hotel files pack on the latest installer release
    local dir=$TEST_DIR/build/hotel-files-$1
    mkdir -p "$dir/gamedata" "$dir/assets/furni" "$RELEASES/hotel-files"
    printf 'figuredata %s\n' "$1" > "$dir/gamedata/FigureData.json"
    printf 'furni %s\n' "$1" > "$dir/assets/furni/stock_$1.nitro"
    tar -C "$dir" -czf "$RELEASES/hotel-files/hotel-files.tar.gz" .
    (cd "$RELEASES/hotel-files" && sha256sum hotel-files.tar.gz > SHA256SUMS)
}

snapshots() { find "$BACKUP_ROOT" -mindepth 1 -maxdepth 1 -type d -name '[0-9]*' 2> /dev/null | wc -l; }

# An installation made before update mode existed: no versions file, user edits everywhere.
mkdir -p "$TEST_DIR/etc" "$HOTEL_ROOT/emulator/Config" "$HOTEL_ROOT/emulator/plugins/MyPlugin" \
    "$HOTEL_ROOT/emulator/backups" "$HOTEL_ROOT/client/assets" "$HOTEL_ROOT/client/configuration" \
    "$HOTEL_ROOT/client/plugins"
cat > "$STATE_FILE" <<'EOF'
DOMAIN='example.com'
WS_URL='wss://example.com/ws'
HOTEL_NAME='Example'
ADMIN_USER='admin'
ADMIN_EMAIL='admin@example.com'
ADMIN_PASSWORD='OriginalAlpha123!'
DB_PASSWORD='database-secret'
GUIDE_TOKEN='token'
GUIDE_MODE='simple'
EOF
emulator=$HOTEL_ROOT/emulator client=$HOTEL_ROOT/client
printf 'emulator old\n' > "$emulator/Plus Emulator"
chmod 755 "$emulator/Plus Emulator"
printf 'old\n' > "$emulator/old.dll"
printf '{"Database": {"Password": "database-secret", "Port": 3306}, "Custom": "kept"}\n' > "$emulator/Config/config.json"
printf 'my nlog\n' > "$emulator/Config/nlog.config"
mkdir -p "$emulator/Database"
# shellcheck disable=SC2016 # the backticks are SQL
printf 'schema old\nCREATE TABLE `user_currencies` (id INT);\n' > "$emulator/Database/FreshInstall.sql"
printf 'my custom clothes\n' > "$emulator/Config/figuredata.xml"
printf 'plugin\n' > "$emulator/plugins/MyPlugin/MyPlugin.dll"
printf 'dump\n' > "$emulator/backups/before-migration.sql"
printf 'client old\n' > "$client/index.html"
printf 'old bundle\n' > "$client/assets/index-old.js"
mkdir -p "$client/habbicons/habbo-225e1f8a"
touch "$client/habbicons/habbo-225e1f8a/icons.png"
printf '{"habbicons.asset.hash": "default", "socket.url": "wss://custom.example.com/game", "my.setting": 1}\n' > "$client/configuration/renderer-config.json"
printf '{"hotel.name": "Mine"}\n' > "$client/configuration/ui-config.json"
printf '{"apiBaseUrl": "https://example.com"}\n' > "$client/configuration/client-mode.json"
printf '{"text": "mine"}\n' > "$client/configuration/UITexts_en.jsonc"
printf 'ads\n' > "$client/ads.txt"
printf 'mine\n' > "$client/plugins/mine.js"
mkdir -p "$HOTEL_ROOT/hotel-files/gamedata"
printf 'figuredata 0\n' > "$HOTEL_ROOT/hotel-files/gamedata/FigureData.json"
touch "$HOTEL_ROOT/hotel-files/.complete"
# The website as an older installer left it: a checkout with its build, the owner's settings, uploads and logos.
make_atom_release v1.0.0
cms=$HOTEL_ROOT/cms
clone "$ATOM_REPO" v1.0.0 "$cms"
(cd "$cms" && composer install && npm ci && npm run build:dusk)
mkdir -p "$cms/storage/app/public" "$cms/storage/framework" "$cms/storage/logs" "$cms/public/assets/images/generated-logos"
printf 'APP_KEY="base64:mine"\n' > "$cms/.env"
printf 'upload\n' > "$cms/storage/app/public/photo.png"
printf 'logo\n' > "$cms/public/assets/images/generated-logos/logo.gif"
printf '<?php return [];\n' > "$cms/bootstrap/cache/config.php"
make_atom_release v1.1.0
LATEST_ATOM=v1.1.0
rm -f "$TEST_DIR/calls"
cp -a "$HOTEL_ROOT" "$TEST_DIR/original"

make_emulator_release v2.0.0
make_client_release client-v2.0.0
make_hotel_files 1
LATEST_EMULATOR=v2.0.0 LATEST_CLIENT=client-v2.0.0

# --check reports available updates and changes nothing.
run_update --check
grep -Fq v2.0.0 "$TEST_DIR/terminal"
grep -Fq client-v2.0.0 "$TEST_DIR/terminal"
# A website installed without a saved version counts as older than every release.
grep -Fq 'Atom CMS:           unknown -> ' "$TEST_DIR/terminal"
grep -Fq 'available (update with: sudo plusemu-update --update-cms)' "$TEST_DIR/terminal"
grep -Fq v1.1.0 "$TEST_DIR/terminal"
diff -r -x camera -x node_modules "$TEST_DIR/original" "$HOTEL_ROOT"
[[ $(snapshots) == 0 && ! -e "$TEST_DIR/calls" ]]

# A download that fails its checksum stops before the hotel is touched.
good_sums=$(< "$RELEASES/v2.0.0/SHA256SUMS")
printf '%064d  plusemu-linux-x64.tar.gz\n' 0 > "$RELEASES/v2.0.0/SHA256SUMS"
fails --yes
diff -r -x camera -x node_modules "$TEST_DIR/original" "$HOTEL_ROOT"
[[ $(snapshots) == 0 ]]
if grep -q 'systemctl stop' "$TEST_DIR/calls" 2> /dev/null; then exit 1; fi
printf '%s\n' "$good_sums" > "$RELEASES/v2.0.0/SHA256SUMS"

# A processor that cannot run the new emulator stops the update before the hotel is touched; --check still reports.
good_cpu=$(< "$CPUINFO")
printf 'flags\t\t: fpu sse2 pni cx16\n' > "$CPUINFO"
: > "$TEST_DIR/terminal"
fails --yes
grep -Fq 'popcnt ssse3 sse4_1 sse4_2' "$TEST_DIR/terminal"
diff -r -x camera -x node_modules "$TEST_DIR/original" "$HOTEL_ROOT"
[[ $(snapshots) == 0 ]]
if grep -q 'systemctl stop' "$TEST_DIR/calls" 2> /dev/null; then exit 1; fi
run_update --check
printf '%s\n' "$good_cpu" > "$CPUINFO"

# A failed migration restores the previous emulator, client, website and database.
# The restored website lacks node_modules, which only website builds need.
: > "$TEST_DIR/terminal"
MIGRATION=fail
fails --yes
diff -r -x camera -x node_modules "$TEST_DIR/original" "$HOTEL_ROOT"
[[ $(snapshots) == 1 ]]
grep -q 'DROP DATABASE' "$TEST_DIR/calls"
grep -Fq 'CREATE TABLE `users`' "$TEST_DIR/sql-input"
hotel_runs
[[ ! -e $VERSIONS_FILE ]]
grep -qi restored "$TEST_DIR/terminal"

# An update stopped by a signal (for example a closed SSH session or a reboot) also restores.
: > "$TEST_DIR/calls"
MIGRATION=interrupted
fails --yes
diff -r -x camera -x node_modules "$TEST_DIR/original" "$HOTEL_ROOT"
[[ $(snapshots) == 2 ]]
grep -q 'DROP DATABASE' "$TEST_DIR/calls"
hotel_runs
# So does Ctrl+C.
MIGRATION=ctrl-c
fails --yes
diff -r -x camera -x node_modules "$TEST_DIR/original" "$HOTEL_ROOT"
hotel_runs
find "$BACKUP_ROOT" -mindepth 1 -maxdepth 1 -type d | sort | tail -1 | xargs rm -r

# What the owner stopped before the update stays stopped after a failed update and after a rollback.
touch "$TEST_DIR/stopped/plusemu"
MIGRATION=fail
fails --yes
hotel_runs plusemu
rm "$TEST_DIR/stopped/plusemu"
find "$BACKUP_ROOT" -mindepth 1 -maxdepth 1 -type d | sort | tail -1 | xargs rm -r

# A successful update installs both releases and keeps every user file and setting.
MIGRATION=ok
: > "$TEST_DIR/calls"
: > "$TEST_DIR/sql-input"
run_update --yes --update-cms
hotel_runs
[[ $(< "$emulator/Plus Emulator") == 'emulator v2.0.0' && -x "$emulator/Plus Emulator" ]]
[[ -f "$emulator/new-v2.0.0.dll" && ! -e "$emulator/old.dll" ]]
[[ $(head -1 "$emulator/Database/FreshInstall.sql") == 'schema v2.0.0' ]]
config=$emulator/Config/config.json
[[ $(jq -r .Database.Password "$config") == database-secret ]]
[[ $(jq -r .Database.Timeout "$config") == 30 ]]
[[ $(jq -r .NewSection.Enabled "$config") == true ]]
[[ $(jq -r .Custom "$config") == kept ]]
[[ $(stat -c %a "$config") == 600 ]]
[[ $(< "$emulator/Config/nlog.config") == 'my nlog' ]]
# The stock pack came with this update, so the emulator's clothing data is the release's one that matches it.
[[ $(< "$emulator/Config/figuredata.xml") == 'default figuredata' ]]
[[ -f "$emulator/plugins/MyPlugin/MyPlugin.dll" && -f "$emulator/backups/before-migration.sql" ]]
grep -q 'runuser .*--migrate' "$TEST_DIR/calls"
[[ $(< "$client/index.html") == 'client client-v2.0.0' ]]
[[ -f "$client/assets/index-client-v2.0.0.js" && ! -e "$client/assets/index-old.js" ]]
[[ -f "$client/ads.txt" && -f "$client/plugins/mine.js" ]]
[[ ! -e "$emulator/plugins/stock.dll" && ! -e "$client/plugins/room-builder.js" ]]
# A hotel installed before themes existed gets a themes folder with the release's themes, all on.
[[ $(ls -A "$client/themes") == demo && -f "$client/themes/demo/theme.json" ]]
[[ -f "$client/configuration/pets.json" && -f "$client/configuration/UITexts_en.jsonc" ]]
renderer=$client/configuration/renderer-config.json
[[ $(jq -r '."socket.url"' "$renderer") == wss://custom.example.com/game ]]
[[ $(jq -r '."my.setting"' "$renderer") == 1 ]]
[[ $(jq -r '."asset.url"' "$renderer") == https://example.com/hotel-files/assets ]]
[[ $(jq -r '."room.planes.direct"' "$renderer") == true ]]
[[ $(jq -r '."hotel.name"' "$client/configuration/ui-config.json") == Mine ]]
[[ $(jq -r '."collectibles.hub.enabled"' "$client/configuration/ui-config.json") == true ]]
grep -qx "EMULATOR_VERSION='v2.0.0'" "$VERSIONS_FILE"
grep -qx "CLIENT_VERSION='client-v2.0.0'" "$VERSIONS_FILE"
grep -qx "ASSETS_VERSION='$(cut -c1-12 "$RELEASES/hotel-files/SHA256SUMS")'" "$VERSIONS_FILE"
[[ $(< "$HOTEL_ROOT/hotel-files/gamedata/FigureData.json") == 'figuredata 1' && ! -e "$HOTEL_ROOT/hotel-files/.complete" ]]
[[ $(snapshots) == 3 ]]
latest=$(find "$BACKUP_ROOT" -mindepth 1 -maxdepth 1 -type d | sort | tail -1)
gunzip -c "$latest/database.sql.gz" | grep -Fq 'CREATE TABLE `users`'
[[ -x $UPDATE_COMMAND ]]
grep -Fq 'update "$@"' "$UPDATE_COMMAND"
# The website is the new release, built, with the owner's settings, uploads and logos; the release's removed files are gone.
[[ $(< "$cms/version.txt") == v1.1.0 && -f "$cms/database/migrations/v1.1.0.php" && ! -e "$cms/database/migrations/old.php" ]]
[[ $(< "$cms/vendor/autoload.php") == v1.1.0 && $(< "$cms/public/build/manifest.json") == v1.1.0 && -d "$cms/node_modules" ]]
[[ $(< "$cms/.env") == 'APP_KEY="base64:mine"' && -f "$cms/storage/app/public/photo.png" ]]
[[ -f "$cms/public/assets/images/generated-logos/logo.gif" && ! -e "$cms/bootstrap/cache/config.php" ]]
grep -qx "ATOM_CMS='v1.1.0'" "$VERSIONS_FILE"
# The build and the migration run before the new website goes live; owner data and settings are never set up again.
grep -Eq "^composer install --no-dev --optimize-autoloader in $HOTEL_ROOT/\.update\.[^/]+/cms$" "$TEST_DIR/calls"
grep -Eq "^npm run build:dusk in $HOTEL_ROOT/\.update\.[^/]+/cms$" "$TEST_DIR/calls"
grep -Eq "^php artisan migrate --force in $HOTEL_ROOT/\.update\.[^/]+/cms$" "$TEST_DIR/calls"
grep -qx "php artisan optimize in $cms" "$TEST_DIR/calls"
if grep -Eq 'atom:(setup|install)|db:seed' "$TEST_DIR/calls"; then exit 1; fi
latest=$(find "$BACKUP_ROOT" -mindepth 1 -maxdepth 1 -type d | sort | tail -1)
tar tzf "$latest/cms.tar.gz" > "$TEST_DIR/cms-backup"
grep -qx 'cms/storage/app/public/photo.png' "$TEST_DIR/cms-backup"
if grep -q '^cms/node_modules/' "$TEST_DIR/cms-backup"; then exit 1; fi
cp -a "$HOTEL_ROOT" "$TEST_DIR/updated"

# Nothing to do when both components are current.
: > "$TEST_DIR/calls"
run_update --yes
[[ $(snapshots) == 3 ]]
if grep -q 'systemctl stop' "$TEST_DIR/calls"; then exit 1; fi
grep -qi 'up to date' "$TEST_DIR/terminal"

# --rollback returns to the state before the last update, database included.
: > "$TEST_DIR/sql-input"
run_update --yes --rollback
# A rollback takes the database back on purpose.
: > "$TEST_DIR/played"
hotel_runs
diff -r -x camera -x node_modules "$TEST_DIR/original" "$HOTEL_ROOT"
grep -Fq 'CREATE TABLE `users`' "$TEST_DIR/sql-input"
[[ ! -e $VERSIONS_FILE && $(snapshots) == 3 ]]
[[ $(< "$cms/version.txt") == v1.0.0 ]]
# The rollback saved the state it replaced, so a second rollback undoes it.
run_update --yes --rollback
diff -r -x camera -x node_modules "$TEST_DIR/updated" "$HOTEL_ROOT"
grep -qx "EMULATOR_VERSION='v2.0.0'" "$VERSIONS_FILE"

# Only the newest three backups are kept.
for tag in v2.1.0 v2.2.0; do
    make_emulator_release "$tag"
    LATEST_EMULATOR=$tag
    run_update --yes
done
[[ $(snapshots) == 3 && $(< "$emulator/Plus Emulator") == 'emulator v2.2.0' ]]
[[ $(< "$client/index.html") == 'client client-v2.0.0' ]]

# The stock hotel files are part of every update: a newer pack is installed without any option.
[[ $ASSET_PACK_URL == https://github.com/plus-emulator/plusemu-installer/releases/download/hotel-files/hotel-files.tar.gz ]]
hotel_files=$HOTEL_ROOT/hotel-files
mkdir -p "$hotel_files/gamedata" "$hotel_files/assets/custom"
printf 'figuredata 1\n' > "$hotel_files/gamedata/FigureData.json"
printf 'my furni\n' > "$hotel_files/assets/custom/my_furni.nitro"
make_hotel_files 2
pack_version=$(cut -c1-12 "$RELEASES/hotel-files/SHA256SUMS")
cp -a "$HOTEL_ROOT" "$TEST_DIR/before-assets"

# --check names the new pack and changes nothing, even though the emulator and client are current.
: > "$TEST_DIR/terminal"
run_update --check
grep -Fq "$pack_version" "$TEST_DIR/terminal"
if grep -qi 'everything is up to date' "$TEST_DIR/terminal"; then exit 1; fi
diff -r -x camera -x node_modules "$TEST_DIR/before-assets" "$HOTEL_ROOT"

# A damaged pack changes nothing.
good_sums=$(< "$RELEASES/hotel-files/SHA256SUMS")
printf '%064d  hotel-files.tar.gz\n' 0 > "$RELEASES/hotel-files/SHA256SUMS"
fails --yes
diff -r -x camera -x node_modules "$TEST_DIR/before-assets" "$HOTEL_ROOT"
printf '%s\n' "$good_sums" > "$RELEASES/hotel-files/SHA256SUMS"

# A failed update restores the hotel files too.
MIGRATION=fail
fails --yes
diff -r -x camera -x node_modules "$TEST_DIR/before-assets" "$HOTEL_ROOT"
MIGRATION=ok

# The update installs the stock pack over the hotel files and the emulator's matching clothing data.
# A hotel in another language gets its newest language pack after the update.
printf "HOTEL_LANGUAGE='de'\n" >> "$STATE_FILE"
language_apply() { echo "language_apply $HOTEL_LANGUAGE $1" >> "$TEST_DIR/calls"; }
: > "$TEST_DIR/terminal"
run_update --yes
grep -qx 'language_apply de 1' "$TEST_DIR/calls"
sed -i '/^HOTEL_LANGUAGE=/d' "$STATE_FILE"
unset -f language_apply
[[ $(< "$hotel_files/gamedata/FigureData.json") == 'figuredata 2' ]]
[[ -f "$hotel_files/assets/furni/stock_2.nitro" && -f "$hotel_files/assets/custom/my_furni.nitro" ]]
[[ ! -e "$hotel_files/.complete" ]]
[[ $(< "$emulator/Config/figuredata.xml") == 'default figuredata' ]]
[[ $(< "$emulator/Config/nlog.config") == 'my nlog' ]]
[[ $(jq -r .Custom "$emulator/Config/config.json") == kept ]]
[[ $(< "$emulator/Plus Emulator") == 'emulator v2.2.0' ]]
grep -qx "ASSETS_VERSION='$pack_version'" "$VERSIONS_FILE"
grep -qx "EMULATOR_VERSION='v2.2.0'" "$VERSIONS_FILE"
grep -Fq "$pack_version" "$TEST_DIR/terminal"
latest=$(find "$BACKUP_ROOT" -mindepth 1 -maxdepth 1 -type d | sort | tail -1)
[[ -f "$latest/hotel-files.tar" ]]

# Everything current, hotel files included: nothing happens. --with-assets is still accepted.
: > "$TEST_DIR/calls"
: > "$TEST_DIR/terminal"
run_update --yes
grep -qi 'everything is up to date' "$TEST_DIR/terminal"
if grep -q 'systemctl stop' "$TEST_DIR/calls"; then exit 1; fi
if grep -Fq -- '--with-assets' "$TEST_DIR/terminal"; then exit 1; fi
run_update --yes --with-assets
if grep -q 'systemctl stop' "$TEST_DIR/calls"; then exit 1; fi

# --rollback also returns the hotel files.
run_update --yes --rollback
diff -r -x camera -x node_modules "$TEST_DIR/before-assets" "$HOTEL_ROOT"

# A re-run of the installer refreshes the hotel files when the published pack changed, and keeps added files.
EMULATOR_VERSION=v2.2.0 CLIENT_VERSION=client-v2.0.0 ASSETS_VERSION=unknown
mkdir -p "$hotel_files" && touch "$hotel_files/.complete"
STEP=0 TOTAL_STEPS=9
download_hotel_files
[[ $(< "$hotel_files/gamedata/FigureData.json") == 'figuredata 2' ]]
[[ -f "$hotel_files/assets/custom/my_furni.nitro" && ! -e "$hotel_files/.complete" ]]
grep -qx "ASSETS_VERSION='$pack_version'" "$VERSIONS_FILE"
make_hotel_files 3
printf 'edited\n' > "$hotel_files/gamedata/FigureData.json"
: > "$TEST_DIR/terminal"
download_hotel_files
[[ $(< "$hotel_files/gamedata/FigureData.json") == 'figuredata 3' ]]
[[ -f "$hotel_files/assets/furni/stock_2.nitro" && -f "$hotel_files/assets/furni/stock_3.nitro" ]]
grep -qx "ASSETS_VERSION='$(cut -c1-12 "$RELEASES/hotel-files/SHA256SUMS")'" "$VERSIONS_FILE"
printf 'edited again\n' > "$hotel_files/gamedata/FigureData.json"
: > "$TEST_DIR/terminal"
download_hotel_files
[[ $(< "$hotel_files/gamedata/FigureData.json") == 'edited again' ]]
grep -qi 'already' "$TEST_DIR/terminal"

# --assets only adds the stock files the hotel lacks and refreshes gamedata; existing files stay, no downtime.
: > "$TEST_DIR/calls"
: > "$TEST_DIR/terminal"
run_update --assets
grep -qi 'up to date' "$TEST_DIR/terminal"
[[ ! -e "$TEST_DIR/calls" || ! -s "$TEST_DIR/calls" ]]
old_assets=$(cut -c1-12 "$RELEASES/hotel-files/SHA256SUMS")
make_hotel_files 4
printf 'edited by owner\n' > "$hotel_files/assets/furni/stock_3.nitro"
printf 'my texts\n' > "$hotel_files/gamedata/UITexts.jsonc"
printf 'stock_3 from pack 4\n' > "$TEST_DIR/build/hotel-files-4/assets/furni/stock_3.nitro"
tar -C "$TEST_DIR/build/hotel-files-4" -czf "$RELEASES/hotel-files/hotel-files.tar.gz" .
(cd "$RELEASES/hotel-files" && sha256sum hotel-files.tar.gz > SHA256SUMS)
pack_version=$(cut -c1-12 "$RELEASES/hotel-files/SHA256SUMS")
snapshots_before=$(snapshots)
: > "$TEST_DIR/terminal"
run_update --check --assets
grep -Fq "$pack_version" "$TEST_DIR/terminal"
[[ $(< "$hotel_files/gamedata/FigureData.json") == 'edited again' ]]
: > "$TEST_DIR/terminal"
run_update --assets
[[ -f "$hotel_files/assets/furni/stock_4.nitro" ]]
[[ $(< "$hotel_files/assets/furni/stock_3.nitro") == 'edited by owner' ]]
[[ $(< "$hotel_files/gamedata/FigureData.json") == 'figuredata 4' && ! -e "$hotel_files/gamedata/UITexts.jsonc" ]]
[[ $(< "$BACKUP_ROOT/gamedata-$old_assets/UITexts.jsonc") == 'my texts' ]]
[[ $(< "$emulator/Plus Emulator") == 'emulator v2.2.0' ]]
grep -qx "ASSETS_VERSION='$pack_version'" "$VERSIONS_FILE"
[[ $(snapshots) == "$snapshots_before" ]]
if grep -q 'systemctl' "$TEST_DIR/calls" 2> /dev/null; then exit 1; fi
grep -Fq "$pack_version" "$TEST_DIR/terminal"
grep -Fqi 'figuredata.xml' "$TEST_DIR/terminal"
: > "$TEST_DIR/terminal"
run_update --assets
grep -qi 'up to date' "$TEST_DIR/terminal"

# A new release with a lower or differently shaped tag still counts as new: any tag other than the installed one is installed.
make_client_release v1.0.0
LATEST_CLIENT=v1.0.0
: > "$TEST_DIR/terminal"
run_update --check
grep -Fq 'client-v2.0.0 -> ' "$TEST_DIR/terminal"
grep -Fq v1.0.0 "$TEST_DIR/terminal"
: > "$TEST_DIR/calls"
: > "$TEST_DIR/terminal"
run_update --yes
[[ $(< "$client/index.html") == 'client v1.0.0' && $(< "$emulator/Plus Emulator") == 'emulator v2.2.0' ]]
# The client is not in the database, so nothing stops.
if grep -q 'systemctl stop' "$TEST_DIR/calls"; then exit 1; fi
if grep -Fq 'disconnected' "$TEST_DIR/terminal"; then exit 1; fi
grep -qx "CLIENT_VERSION='v1.0.0'" "$VERSIONS_FILE"
: > "$TEST_DIR/terminal"
run_update --yes
grep -qi 'everything is up to date' "$TEST_DIR/terminal"

# The stock habbicon set "default" lacks the zombie icons, so every run moves a hotel on it to the set its client ships.
renderer=$client/configuration/renderer-config.json
set_habbicons() { jq --arg set "$1" '."habbicons.asset.hash" = $set' "$renderer" > "$TEST_DIR/renderer" && cat "$TEST_DIR/renderer" > "$renderer"; }
habbicons() { jq -r '."habbicons.asset.hash"' "$renderer"; }
rm -rf "$client/habbicons"
set_habbicons default
chmod 640 "$renderer"
metadata=$(stat -c %u:%g:%a "$renderer")
# A client without the new set keeps the old one.
run_update --yes
[[ $(habbicons) == default ]]
mkdir -p "$client/habbicons/habbo-225e1f8a"
cp "$renderer" "$TEST_DIR/renderer-before"
run_update --check
cmp "$renderer" "$TEST_DIR/renderer-before"
: > "$TEST_DIR/calls"
: > "$TEST_DIR/terminal"
run_update --yes
[[ $(habbicons) == habbo-225e1f8a ]]
[[ $(jq -r '."socket.url"' "$renderer") == wss://custom.example.com/game && $(jq -r '."my.setting"' "$renderer") == 1 ]]
[[ $(stat -c %u:%g:%a "$renderer") == "$metadata" ]]
grep -Fq habbo-225e1f8a "$TEST_DIR/terminal"
grep -qi 'everything is up to date' "$TEST_DIR/terminal"
if grep -q 'systemctl' "$TEST_DIR/calls"; then exit 1; fi
: > "$TEST_DIR/terminal"
run_update --yes
if grep -Fq habbo-225e1f8a "$TEST_DIR/terminal"; then exit 1; fi
# A set the owner chose stays.
set_habbicons my-icons
run_update --yes
run_update --assets
[[ $(habbicons) == my-icons ]]
set_habbicons $'default\n'
cp "$renderer" "$TEST_DIR/renderer-before"
run_update --yes --with-assets
cmp "$renderer" "$TEST_DIR/renderer-before"
# --assets moves the stock set too.
set_habbicons default
: > "$TEST_DIR/terminal"
run_update --assets
[[ $(habbicons) == habbo-225e1f8a ]]
grep -Fq habbo-225e1f8a "$TEST_DIR/terminal"
# A file that is not plain JSON is kept as it is, with a note.
cp "$renderer" "$TEST_DIR/renderer-json"
printf '{\n    // mine\n    "habbicons.asset.hash": "default"\n}\n' > "$renderer"
cp "$renderer" "$TEST_DIR/renderer-before"
: > "$TEST_DIR/terminal"
run_update --yes
cmp "$renderer" "$TEST_DIR/renderer-before"
grep -Fq 'not plain JSON' "$TEST_DIR/terminal"
# Without a working Node.js the update still finishes and leaves the setting alone.
cp "$TEST_DIR/renderer-json" "$renderer"
set_habbicons default
cp "$renderer" "$TEST_DIR/renderer-before"
node() { return 127; }
: > "$TEST_DIR/terminal"
run_update --yes
unset -f node
cmp "$renderer" "$TEST_DIR/renderer-before"
grep -qi 'everything is up to date' "$TEST_DIR/terminal"
# A client update gives the same result, also when the installed client lacks the new set.
cp "$TEST_DIR/renderer-json" "$renderer"
set_habbicons default
rm -rf "$client/habbicons"
make_client_release v1.1.0 habbo-225e1f8a
LATEST_CLIENT=v1.1.0
run_update --yes
[[ $(< "$client/index.html") == 'client v1.1.0' && -f "$client/habbicons/habbo-225e1f8a/icons.png" ]]
[[ $(habbicons) == habbo-225e1f8a && $(jq -r '."my.setting"' "$renderer") == 1 ]]

# A hotel with the AIR client keeps it on: an update brings the newest AIR texts and client, and keeps the handshake key.
AIR_MANIFEST_URL=https://assets.test/air/latest.json
publish_air() { # publish_air <version>
    mkdir -p "$RELEASES/air"
    printf 'flash.client.url=%s\n' "$1" > "$RELEASES/air/external_variables.txt"
    printf 'texts=%s\n' "$1" > "$RELEASES/air/external_flash_texts.txt"
    jq -n --arg version "$1" --arg variables "$(sha256sum "$RELEASES/air/external_variables.txt" | cut -d' ' -f1)" \
        --arg texts "$(sha256sum "$RELEASES/air/external_flash_texts.txt" | cut -d' ' -f1)" '{
        version: $version, client: {url: "https://assets.test/air/client/\($version)/HabboWin.zip"},
        externalVariables: {url: "https://assets.test/air/external_variables.txt", sha256: $variables},
        externalFlashTexts: {url: "https://assets.test/air/external_flash_texts.txt", sha256: $texts}}' > "$RELEASES/air/latest.json"
}
make_air_emulator_release() { # make_air_emulator_release <tag>: a release whose defaults have the AirClient settings
    make_emulator_release "$1"
    printf '{"Database": {"Password": ""}, "Flash": {"Hostname": "127.0.0.1", "Port": 1232}, "Encryption": {"RsaPrivateKeyFile": ""}, "AirClient": {"GameHost": "", "GamePorts": "30000"}}\n' \
        > "$TEST_DIR/build/$1/Config/config.json"
    tar -C "$TEST_DIR/build/$1" -czf "$RELEASES/$1/plusemu-linux-x64.tar.gz" .
    (cd "$RELEASES/$1" && sha256sum plusemu-linux-x64.tar.gz > SHA256SUMS)
}
for name in add_air_route air_firewall air_website; do eval "$name() { echo '$name' >> \"\$TEST_DIR/calls\"; }"; done
air_check() { echo air_check >> "$TEST_DIR/calls"; }
SERVER_IP=192.0.2.10
printf "AIR='yes'\nAIR_GAME_HOST='game.example.com'\n" >> "$STATE_FILE"
mkdir -p "$emulator/Config/air"
printf 'old texts\n' > "$emulator/Config/air/external_variables.txt"
printf 'old texts\n' > "$emulator/Config/air/external_flash_texts.txt"
printf 'the hotel key\n' > "$emulator/Config/rsa-private.pem"
jq '.Encryption.RsaPrivateKeyFile = "rsa-private.pem"' "$emulator/Config/config.json" > "$TEST_DIR/config" && cat "$TEST_DIR/config" > "$emulator/Config/config.json"
publish_air 38-1
make_air_emulator_release v3.0.0
LATEST_EMULATOR=v3.0.0
: > "$TEST_DIR/calls"
run_update --yes
config=$emulator/Config/config.json
[[ $(< "$emulator/Plus Emulator") == 'emulator v3.0.0' ]]
[[ $(< "$emulator/Config/rsa-private.pem") == 'the hotel key' ]]
[[ $(< "$emulator/Config/air/external_flash_texts.txt") == 'texts=38-1' ]]
[[ $(jq -r .Flash.Hostname "$config") == 0.0.0.0 && $(jq -r .Flash.Port "$config") == 30000 ]]
[[ $(jq -r .AirClient.GameHost "$config") == game.example.com && $(jq -r .AirClient.ClientVersion "$config") == 38-1 ]]
[[ $(jq -r .AirClient.UrlPrefix "$config") == https://example.com && $(jq -r .Encryption.RsaPrivateKeyFile "$config") == rsa-private.pem ]]
[[ $(jq -r .Custom "$config") == kept && $(jq -r .Database.Password "$config") == database-secret ]]
grep -qx add_air_route "$TEST_DIR/calls" && grep -qx air_firewall "$TEST_DIR/calls" && grep -qx air_website "$TEST_DIR/calls" && grep -qx air_check "$TEST_DIR/calls"
grep -qx "AIR='yes'" "$STATE_FILE"
# When the AIR files cannot be downloaded, the update still works and the hotel keeps the AIR texts and client it had.
rm "$RELEASES/air/latest.json"
make_air_emulator_release v3.1.0
LATEST_EMULATOR=v3.1.0
: > "$TEST_DIR/terminal"
run_update --yes
[[ $(< "$emulator/Plus Emulator") == 'emulator v3.1.0' ]]
[[ $(< "$emulator/Config/air/external_flash_texts.txt") == 'texts=38-1' && $(jq -r .AirClient.ClientVersion "$config") == 38-1 ]]
[[ $(< "$emulator/Config/rsa-private.pem") == 'the hotel key' ]]
grep -q 'keeps the texts it had' "$TEST_DIR/terminal"

# ---------------------------------------------------------------- the owner's plugins and themes

site=$NGINX_DIR/sites-available/hotel.conf
old_rule='        location ~ ^/client/(index\.html|configuration/) { expires -1; }'
new_rule='        location ~ ^/client/(index\.html|configuration/|plugins/|themes/) { expires -1; }'
write_site() { # write_site <rule>: the hotel's site, with this rule for the client files checked on each load
    mkdir -p "$NGINX_DIR/sites-available"
    printf '%s\n' 'server {' '    location /client/ {' "        alias $client/;" '        location ~ ^/client/(src/)?assets/ { expires max; }' "$1" '    }' '}' > "$site"
}
write_site "$old_rule"
mkdir -p "$(dirname "$BACKUP_COMMAND")"
printf 'old backup command\n' > "$BACKUP_COMMAND"
mkdir -p "$emulator/plugins/.data/levels" "$emulator/plugins/.data/empty" "$client/plugins/battlepass" "$client/themes/neon" "$client/themes/empty"
printf 'levels\n' > "$emulator/plugins/levels.dll"
printf '{"xp": 5}\n' > "$emulator/plugins/.data/levels/state.json"
printf '{"id": "battlepass"}\n' > "$client/plugins/battlepass/plugin.json"
printf 'my builder\n' > "$client/plugins/room-builder.js"
printf '{"id": "neon"}\n' > "$client/themes/neon/theme.json"
ui=$client/configuration/ui-config.json
jq '. + {"plugins.enabled": ["battlepass"], "theme.active": "neon", "theme.choices": ["liquid-glass", "neon"]}' "$ui" > "$TEST_DIR/ui" && cat "$TEST_DIR/ui" > "$ui"
jq '."base.locale" = "en-GB"' "$renderer" > "$TEST_DIR/renderer" && cat "$TEST_DIR/renderer" > "$renderer"
mkdir -p "$TEST_DIR/owner/emulator" "$TEST_DIR/owner/client"
cp -a "$emulator/plugins" "$TEST_DIR/owner/emulator/"
cp -a "$client/plugins" "$client/themes" "$TEST_DIR/owner/client/"
# A plugin saves its data while the emulator stops, so that data comes through the update too.
printf '{"xp": 6}\n' > "$TEST_DIR/owner/emulator/plugins/.data/levels/state.json"
emulator_stops() { printf '{"xp": 6}\n' > "$emulator/plugins/.data/levels/state.json"; }
make_air_emulator_release v4.0.0
make_client_release v5.0.0
LATEST_EMULATOR=v4.0.0 LATEST_CLIENT=v5.0.0
: > "$TEST_DIR/calls"
run_update --yes
[[ $(< "$emulator/Plus Emulator") == 'emulator v4.0.0' && $(< "$client/index.html") == 'client v5.0.0' ]]
# The folders come through as they were, empty folders too. The releases bring no files into the plugin folders,
# and only their own theme folders into the themes folder.
diff -r "$TEST_DIR/owner/emulator/plugins" "$emulator/plugins"
diff -r "$TEST_DIR/owner/client/plugins" "$client/plugins"
diff -r -x demo "$TEST_DIR/owner/client/themes" "$client/themes"
[[ $(jq -c '."plugins.enabled"' "$ui") == '["battlepass"]' && $(jq -r '."theme.active"' "$ui") == neon ]]
[[ $(jq -c '."theme.choices"' "$ui") == '["demo","liquid-glass","neon"]' ]]
# The update keeps a client language set by hand.
[[ $(jq -r '."base.locale"' "$renderer") == en-GB ]]
# The update brings the newest rules: the web server checks plugin and theme files on each load, and the nightly backup holds them.
grep -qxF -- "$new_rule" "$site"
if grep -qxF -- "$old_rule" "$site"; then exit 1; fi
grep -qx 'nginx -t' "$TEST_DIR/calls" && grep -qx 'systemctl reload nginx' "$TEST_DIR/calls"
grep -Fq 'client/themes' "$BACKUP_COMMAND"
# An update with nothing to install brings them too.
write_site "$old_rule"
printf 'old backup command\n' > "$BACKUP_COMMAND"
: > "$TEST_DIR/terminal"
run_update --yes
grep -qi 'everything is up to date' "$TEST_DIR/terminal"
grep -qxF -- "$new_rule" "$site"
grep -Fq 'client/themes' "$BACKUP_COMMAND"
# --check changes neither.
write_site "$old_rule"
printf 'old backup command\n' > "$BACKUP_COMMAND"
run_update --check
grep -qxF -- "$old_rule" "$site"
[[ $(< "$BACKUP_COMMAND") == 'old backup command' ]]
# A rule the owner changed stays as it is, and the update says what to add.
write_site '        location ~ ^/client/(index\.html|configuration/|extra/) { expires -1; }'
cp "$site" "$TEST_DIR/site-before"
: > "$TEST_DIR/terminal"
run_update --yes
cmp "$site" "$TEST_DIR/site-before"
grep -Fq "$new_rule" "$TEST_DIR/terminal"
# When nginx refuses the new rule, the site goes back to what it was.
write_site "$old_rule"
cp "$site" "$TEST_DIR/site-before"
NGINX_TEST=failed
: > "$TEST_DIR/terminal"
run_update --yes
cmp "$site" "$TEST_DIR/site-before"
grep -Fq "$new_rule" "$TEST_DIR/terminal"
NGINX_TEST=ok

# ---------------------------------------------------------------- the website (Atom CMS)

# The rollbacks above left the website on its first version; bring it to the current release first.
run_update --yes --update-cms
grep -qx "ATOM_CMS='v1.1.0'" "$VERSIONS_FILE"
make_atom_release v1.2.0
LATEST_ATOM=v1.2.0
# --check names the new release and the website files the owner changed, which the update replaces.
printf 'my change\n' >> "$cms/artisan"
: > "$TEST_DIR/terminal"
run_update --check --update-cms
grep -Fq 'Atom CMS:           v1.1.0 -> ' "$TEST_DIR/terminal"
grep -Fq v1.2.0 "$TEST_DIR/terminal"
grep -Fq 'You changed 1 Atom CMS file' "$TEST_DIR/terminal"
grep -Fq 'Install the update with: sudo plusemu-update --update-cms' "$TEST_DIR/terminal"
if grep -Fq 'commit(s) of your own' "$TEST_DIR/terminal"; then exit 1; fi
grep -Fq 'Client (Volt):      v5.0.0 (up to date)' "$TEST_DIR/terminal"
git -C "$cms" checkout -q -- artisan
# Commits of the owner are named too, because the new version does not have them.
installed_commit=$(git -C "$cms" rev-parse HEAD)
owner_commit() { # owner_commit <file>
    printf 'mine\n' > "$cms/$1"
    git -C "$cms" add "$1"
    git -C "$cms" -c user.name=Owner -c user.email=owner@example.com commit -qm "$1"
}
owner_commit mine.txt
owner_commit mine-too.txt
: > "$TEST_DIR/terminal"
run_update --check --update-cms
grep -Fq 'You made 2 commit(s) of your own in Atom CMS' "$TEST_DIR/terminal"
# A tag on them changes nothing.
git -C "$cms" tag my-theme
: > "$TEST_DIR/terminal"
run_update --check --update-cms
grep -Fq 'You made 2 commit(s) of your own in Atom CMS' "$TEST_DIR/terminal"
# Without the commit that was installed, the tag hides them.
sed -i.saved '/^ATOM_CMS_COMMIT=/d' "$VERSIONS_FILE"
: > "$TEST_DIR/terminal"
run_update --check --update-cms
grep -Fq 'cannot tell whether you made commits' "$TEST_DIR/terminal"
mv "$VERSIONS_FILE.saved" "$VERSIONS_FILE"
git -C "$cms" tag -d my-theme
# The history that the owner downloaded is not their work.
git -C "$cms" fetch -q --unshallow origin
: > "$TEST_DIR/terminal"
run_update --check --update-cms
grep -Fq 'You made 2 commit(s) of your own in Atom CMS' "$TEST_DIR/terminal"
git -C "$cms" reset -q --hard v1.0.0
: > "$TEST_DIR/terminal"
run_update --check --update-cms
if grep -Fq 'commit(s) of your own' "$TEST_DIR/terminal"; then exit 1; fi
git -C "$cms" reset -q --hard "$installed_commit"

# When GitHub does not answer, a normal update goes on without Atom CMS. With --update-cms it stops before any change.
LATEST_ATOM=offline
: > "$TEST_DIR/terminal"
run_update --yes
grep -Fq 'could not check' "$TEST_DIR/terminal"
grep -qi 'everything is up to date' "$TEST_DIR/terminal"
: > "$TEST_DIR/calls"
: > "$TEST_DIR/terminal"
fails --yes --update-cms
grep -Fq 'Nothing was changed' "$TEST_DIR/terminal"
if grep -q 'systemctl' "$TEST_DIR/calls"; then exit 1; fi
LATEST_ATOM=v1.2.0

cp -a "$HOTEL_ROOT" "$TEST_DIR/before-atom"
snapshots_before=$(snapshots)
# A website that does not build stops the update before the hotel is touched.
ATOM_BUILD=failed
: > "$TEST_DIR/calls"
fails --yes --update-cms
diff -r -x camera "$TEST_DIR/before-atom" "$HOTEL_ROOT"
[[ $(snapshots) == "$snapshots_before" ]]
if grep -q 'systemctl' "$TEST_DIR/calls"; then exit 1; fi
ATOM_BUILD=ok
# A failed website migration restores the previous website and the database.
ATOM_MIGRATION=failed
: > "$TEST_DIR/calls"
: > "$TEST_DIR/terminal"
fails --yes --update-cms
diff -r -x camera -x node_modules "$TEST_DIR/before-atom" "$HOTEL_ROOT"
grep -q 'DROP DATABASE' "$TEST_DIR/calls"
grep -qi restored "$TEST_DIR/terminal"
grep -qx "ATOM_CMS='v1.1.0'" "$VERSIONS_FILE"
hotel_runs
ATOM_MIGRATION=ok
# A failure after the new website took its place brings the old one back with its settings and uploads.
optimize_cms_code=$(declare -f optimize_cms)
optimize_cms() { players_play; [ "$(< "$cms/version.txt")" != v1.2.0 ]; }
fails --yes --update-cms
eval "$optimize_cms_code"
diff -r -x camera -x node_modules "$TEST_DIR/before-atom" "$HOTEL_ROOT"
hotel_runs

# ---- a backup that is not complete is never used
backups_before=$(snapshots)
tar() { # tar writes the archive BROKEN_TAR without most of its files (TAR_CODE 0), or without one file that it could not read (1)
    local arg
    if [[ " $* " == *' -tf '* || " $* " == *' xzf '* || $* != *"$BROKEN_TAR"* ]]; then command tar "$@"; return; fi
    if [ "$TAR_CODE" = 0 ]; then
        for arg in "$@"; do if [[ $arg == *"$BROKEN_TAR" ]]; then command tar -C "$HOTEL_ROOT" -czf "$arg" cms/.env; fi; done
        return
    fi
    command tar "$@" --exclude=photo.png --exclude=levels.dll
    return 1
}
for BROKEN in files.tar.gz:0 cms.tar.gz:0 files.tar.gz:1 cms.tar.gz:1; do
    BROKEN_TAR=${BROKEN%:*} TAR_CODE=${BROKEN#*:}
    : > "$TEST_DIR/terminal"
    fails --yes --update-cms
    grep -Fq 'Nothing was changed' "$TEST_DIR/terminal"
    rm -r "$BACKUP_ROOT"/*.partial
    [[ $(snapshots) == "$backups_before" ]]
    diff -r -x camera -x node_modules "$TEST_DIR/before-atom" "$HOTEL_ROOT"
    hotel_runs
done
unset -f tar
unset BROKEN BROKEN_TAR TAR_CODE
# Without --update-cms the update leaves the website alone and says how to update it.
: > "$TEST_DIR/terminal"
run_update --yes
grep -Fq 'v1.2.0 available (update with: sudo plusemu-update --update-cms)' "$TEST_DIR/terminal"
diff -r -x camera -x node_modules "$TEST_DIR/before-atom" "$HOTEL_ROOT"
grep -qx "ATOM_CMS='v1.1.0'" "$VERSIONS_FILE"
# A website update changes the database, so everything that writes to it stops before the backup. The slow work comes first.
: > "$TEST_DIR/calls"
: > "$TEST_DIR/terminal"
run_update --yes --update-cms
[[ $(< "$cms/version.txt") == v1.2.0 && $(< "$cms/public/build/manifest.json") == v1.2.0 ]]
[[ -f "$cms/storage/app/public/photo.png" && -f "$cms/public/assets/images/generated-logos/logo.gif" ]]
grep -qx "ATOM_CMS='v1.2.0'" "$VERSIONS_FILE"
call_line() { grep -n -m1 "$1" "$TEST_DIR/calls" | cut -d: -f1; }
[[ $(call_line 'npm run build:dusk') -lt $(call_line 'systemctl stop plusemu') ]]
for service in plusemu plus-manager; do [[ $(call_line "systemctl stop $service") -lt $(call_line '^dump') ]]; done
[[ $(call_line 'artisan optimize in') -lt $(call_line 'systemctl start plusemu') ]]
grep -Fq 'Players are disconnected' "$TEST_DIR/terminal"
hotel_runs
latest=$(find "$BACKUP_ROOT" -mindepth 1 -maxdepth 1 -type d -name '[0-9]*' | sort | tail -1)
[[ -f "$latest/cms.tar.gz" ]]
: > "$TEST_DIR/terminal"
run_update --yes
grep -qi 'everything is up to date' "$TEST_DIR/terminal"
# A rollback of a website update returns the website, and the backup it makes first holds the website too.
cp -a "$HOTEL_ROOT" "$TEST_DIR/atom-updated"
: > "$TEST_DIR/terminal"
run_update --yes --rollback
grep -Fq 'website' "$TEST_DIR/terminal"
diff -r -x camera -x node_modules "$TEST_DIR/before-atom" "$HOTEL_ROOT"
# What the owner stopped stays stopped.
touch "$TEST_DIR/stopped/plusemu" "$TEST_DIR/stopped/plus-manager"
run_update --yes --rollback
diff -r -x camera -x node_modules "$TEST_DIR/atom-updated" "$HOTEL_ROOT"
: > "$TEST_DIR/played"
hotel_runs $'plus-manager\nplusemu'
rm "$TEST_DIR/stopped/"*

# A rollback stops before any change when a file of the backup is missing, damaged or not complete.
target=$(find "$BACKUP_ROOT" -mindepth 1 -maxdepth 1 -type d -name '[0-9]*' | sort | tail -1)
cp "$target/cms.tar.gz" "$TEST_DIR/website.tar.gz"
rollback_refused() { # rollback_refused [file]: the terminal names the file
    : > "$TEST_DIR/calls"
    : > "$TEST_DIR/terminal"
    fails --yes --rollback
    grep -Fq "${1:-cms.tar.gz}" "$TEST_DIR/terminal"
    grep -Fq 'Nothing was changed' "$TEST_DIR/terminal"
    if grep -q 'systemctl' "$TEST_DIR/calls"; then return 1; fi
    diff -r -x camera -x node_modules "$TEST_DIR/atom-updated" "$HOTEL_ROOT"
}
head -c 200 "$TEST_DIR/website.tar.gz" > "$target/cms.tar.gz"
rollback_refused
rm "$target/cms.tar.gz"
rollback_refused
cp "$TEST_DIR/website.tar.gz" "$target/cms.tar.gz"
# One changed byte in a file of the archive is enough.
cp "$target/files.tar.gz" "$TEST_DIR/files.tar.gz"
printf 'x' >> "$target/files.tar.gz"
rollback_refused files.tar.gz
cp "$TEST_DIR/files.tar.gz" "$target/files.tar.gz"
# A backup from an older installer has no checksums, so only its files and their structure count.
mv "$target/SHA256SUMS" "$TEST_DIR/sums"
tar -C "$HOTEL_ROOT" -czf "$target/cms.tar.gz" cms/.env
rollback_refused
for part in public/index.php vendor storage; do
    tar -C "$HOTEL_ROOT" --exclude="cms/$part" -czf "$target/cms.tar.gz" cms
    rollback_refused
done
rm "$target/cms.tar.gz"
# Its saved version shows that the website changed after it.
rollback_refused
cp "$TEST_DIR/website.tar.gz" "$target/cms.tar.gz"
cp "$target/database.sql.gz" "$TEST_DIR/database.sql.gz"
printf 'x' | gzip > "$target/database.sql.gz"
rollback_refused database.sql.gz
echo '-- Dump completed on 2026-12-21 10:00:00' | gzip > "$target/database.sql.gz"
rollback_refused database.sql.gz
hotel_tables | gzip > "$target/database.sql.gz"
rollback_refused database.sql.gz
cp "$TEST_DIR/database.sql.gz" "$target/database.sql.gz"
# Such a backup still works when it is complete. It can miss an upload, so the current uploads stay next to the website.
printf 'new\n' > "$cms/storage/app/public/new-upload.png"
: > "$TEST_DIR/terminal"
run_update --yes --rollback
uploads=$(find "$HOTEL_ROOT" -mindepth 1 -maxdepth 1 -name 'cms-uploads-*')
[[ $(< "$uploads/public/new-upload.png") == new && -f "$uploads/public/photo.png" ]]
grep -Fq "$uploads" "$TEST_DIR/terminal"
rm -r "$uploads"
diff -r -x camera -x node_modules "$TEST_DIR/before-atom" "$HOTEL_ROOT"
run_update --yes --rollback
rm "$cms/storage/app/public/new-upload.png"
diff -r -x camera -x node_modules "$TEST_DIR/atom-updated" "$HOTEL_ROOT"
: > "$TEST_DIR/played"
hotel_runs

# A website that the owner put in maintenance mode stays in it, and the backup keeps that too.
printf '{"owner": true}\n' > "$cms/storage/framework/down"
printf '<?php // laravel\n' > "$cms/storage/framework/maintenance.php"
cp -a "$cms/storage/framework" "$TEST_DIR/owner-maintenance"
make_atom_release v1.2.1
LATEST_ATOM=v1.2.1
ATOM_MIGRATION=failed
fails --yes --update-cms
diff -r "$TEST_DIR/owner-maintenance" "$cms/storage/framework"
ATOM_MIGRATION=ok
run_update --yes --update-cms
[[ $(< "$cms/version.txt") == v1.2.1 ]]
diff -r "$TEST_DIR/owner-maintenance" "$cms/storage/framework"
rm "$cms/storage/framework/"*

# An emulator without the user_currencies table keeps the website on the last Atom CMS commit that works with it.
make_atom_release v1.3.0
LATEST_ATOM=v1.3.0
cp "$emulator/Database/FreshInstall.sql" "$TEST_DIR/schema"
printf 'schema old\n' > "$emulator/Database/FreshInstall.sql"
: > "$TEST_DIR/terminal"
: > "$TEST_DIR/calls"
run_update --yes --update-cms
grep -Fq 'Atom CMS:           v1.2.1 (kept' "$TEST_DIR/terminal"
grep -qi 'everything is up to date' "$TEST_DIR/terminal"
[[ $(< "$cms/version.txt") == v1.2.1 ]]
# A new emulator without the table keeps the website too, and the rest of the update goes on.
make_air_emulator_release v4.1.0
printf 'schema old\n' > "$TEST_DIR/build/v4.1.0/Database/FreshInstall.sql"
tar -C "$TEST_DIR/build/v4.1.0" -czf "$RELEASES/v4.1.0/plusemu-linux-x64.tar.gz" .
(cd "$RELEASES/v4.1.0" && sha256sum plusemu-linux-x64.tar.gz > SHA256SUMS)
LATEST_EMULATOR=v4.1.0
: > "$TEST_DIR/terminal"
run_update --yes --update-cms
grep -Fq 'Atom CMS stays at v1.2.1' "$TEST_DIR/terminal"
[[ $(< "$emulator/Plus Emulator") == 'emulator v4.1.0' && $(< "$cms/version.txt") == v1.2.1 ]]
hotel_runs
# The emulator that the same run installs decides, so one run updates both.
make_air_emulator_release v4.2.0
LATEST_EMULATOR=v4.2.0
cp -a "$HOTEL_ROOT" "$TEST_DIR/before-both"
cp "$VERSIONS_FILE" "$TEST_DIR/versions-before-both"
run_update --yes --update-cms
[[ $(< "$emulator/Plus Emulator") == 'emulator v4.2.0' && $(< "$cms/version.txt") == v1.3.0 ]]
hotel_runs
rm -r "$HOTEL_ROOT" && mv "$TEST_DIR/before-both" "$HOTEL_ROOT"
mv "$TEST_DIR/versions-before-both" "$VERSIONS_FILE"
cp "$TEST_DIR/schema" "$emulator/Database/FreshInstall.sql"
LATEST_EMULATOR=v4.1.0

# ATOM_REF follows a branch: the update comes again when the branch moved.
git -C "$atom_source" checkout -q -b dev
atom_dev() { # atom_dev <text>: a new commit on the branch
    printf '%s\n' "$1" > "$atom_source/version.txt"
    git -C "$atom_source" -c user.name=Atom -c user.email=atom@example.com commit -qam "$1"
}
atom_dev dev-1
ATOM_REF=dev run_update --yes --update-cms
[[ $(< "$cms/version.txt") == dev-1 ]]
grep -qx "ATOM_CMS='dev'" "$VERSIONS_FILE"
: > "$TEST_DIR/terminal"
ATOM_REF=dev run_update --yes --update-cms
grep -qi 'everything is up to date' "$TEST_DIR/terminal"
atom_dev dev-2
: > "$TEST_DIR/terminal"
ATOM_REF=dev run_update --check
grep -Fq 'sudo ATOM_REF=dev plusemu-update --update-cms' "$TEST_DIR/terminal"
owner_commit mine.txt
: > "$TEST_DIR/terminal"
ATOM_REF=dev run_update --yes --update-cms
grep -Fq 'You made 1 commit(s) of your own in Atom CMS' "$TEST_DIR/terminal"
[[ $(< "$cms/version.txt") == dev-2 ]]
# A hotel on that branch gets no warning about commits that are not the owner's.
: > "$TEST_DIR/terminal"
run_update --check --update-cms
grep -Fq 'Atom CMS:           dev -> ' "$TEST_DIR/terminal"
if grep -Fq 'commit(s) of your own' "$TEST_DIR/terminal"; then exit 1; fi
: > "$TEST_DIR/terminal"
ATOM_REF=missing fails --yes --update-cms
grep -Fq 'Nothing was changed' "$TEST_DIR/terminal"
git -C "$atom_source" checkout -q v1.3.0

# A Rust hotel's website builds housekeeping only and keeps no PHP theme builds.
for name in get_website_source start_atom_services; do eval "$name() { echo '$name' >> \"\$TEST_DIR/calls\"; }"; done
LATEST_RUST=v1.0.0 LATEST_NUXT=v1.0.0
printf "BACKEND='rust'\n" >> "$STATE_FILE"
printf "ATOM_RUST='v1.0.0'\nATOM_NUXT='v1.0.0'\n" >> "$VERSIONS_FILE"
: > "$TEST_DIR/calls"
: > "$TEST_DIR/terminal"
run_update --yes --update-cms
[[ $(< "$cms/version.txt") == v1.3.0 && $(< "$cms/public/build-housekeeping/manifest.json") == v1.3.0 ]]
[[ ! -e "$cms/public/build" && ! -e "$cms/node_modules" ]]
grep -Eq "^npm run build:housekeeping in $HOTEL_ROOT/\.update\.[^/]+/cms$" "$TEST_DIR/calls"
if grep -q 'npm run build:dusk' "$TEST_DIR/calls"; then exit 1; fi
grep -qx "ATOM_CMS='v1.3.0'" "$VERSIONS_FILE" && grep -qx "ATOM_RUST='v1.0.0'" "$VERSIONS_FILE"
sed -i '/^BACKEND=/d' "$STATE_FILE"
unset -f get_website_source start_atom_services

# ---------------------------------------------------------------- an update that is killed, or that cannot be undone

# Each case starts with the same hotel and a new emulator, client and website release.
mkdir -p "$emulator/backups"
printf 'dump\n' > "$emulator/backups/before-migration.sql"
make_air_emulator_release v6.0.0
make_air_emulator_release v6.1.0
make_client_release v7.0.0
make_atom_release v1.4.0
cp -a "$HOTEL_ROOT" "$TEST_DIR/before-kill"
cp "$VERSIONS_FILE" "$TEST_DIR/versions-before-kill"
emulator_stops() { :; }
fresh_hotel() {
    rm -rf "$HOTEL_ROOT" "$BACKUP_ROOT" "$TEST_DIR"/{stopped,disabled}/* "$TEST_DIR/etc/update-record"
    cp -a "$TEST_DIR/before-kill" "$HOTEL_ROOT"
    cp "$TEST_DIR/versions-before-kill" "$VERSIONS_FILE"
    hotel_tables > "$TEST_DIR/database"
    : > "$TEST_DIR/played"
    : > "$TEST_DIR/calls"
    : > "$TEST_DIR/terminal"
    MIGRATION=ok KILL_AT='' BROKEN_EMULATOR='' BROKEN_SERVICES='' UNENABLED_SERVICES='' UNREADABLE_SERVICES=''
    LATEST_EMULATOR=v6.0.0 LATEST_CLIENT=v7.0.0 LATEST_ATOM=v1.4.0
}
same_hotel() { diff -r -x camera -x node_modules "$TEST_DIR/before-kill" "$HOTEL_ROOT" && cmp "$TEST_DIR/versions-before-kill" "$VERSIONS_FILE"; }
updated_hotel() {
    [[ $(< "$emulator/Plus Emulator") == 'emulator v6.0.0' && $(< "$client/index.html") == 'client v7.0.0' && $(< "$emulator/backups/before-migration.sql") == dump ]]
}
# The program is killed in the middle of a command. Nothing of it runs after that.
killed_update() { # killed_update <moment> [option]...
    KILL_AT=$1
    set +e
    (set -e; UPDATE_PID=$BASHPID; update_main --yes "${@:2}") < /dev/null
    local status=$?
    set -e
    KILL_AT=''
    # The programs that it started can end a moment later.
    flock -w 30 "$LOCK_FILE" true
    [ "$status" = 137 ]
}
for name in mariadb-dump runuser php sql; do eval "real_$(declare -f "$name")"; done
mariadb-dump() { kill_at pause; real_mariadb-dump; }
runuser() { if [[ $* == *--migrate* ]]; then players_play; kill_at migration; fi; real_runuser "$@"; }
mv() {
    if [[ ${FAILED_MOVE:-} && " $* " == *" $FAILED_MOVE "* ]]; then before_failed_move; return 1; fi
    command mv "$@"
    if [[ $1 == "$HOTEL_ROOT/emulator" ]]; then kill_at move; fi
    if [[ $1 == */emulator && $2 == "$HOTEL_ROOT/" ]]; then kill_at files; fi
}
before_failed_move() { :; }
sql() {
    if [ "$*" = plus ] && [ "${IMPORT:-ok}" = failed ]; then return 1; fi
    if [[ $* == *'DROP DATABASE'* ]]; then kill_at restore; fi
    real_sql "$@"
}

restores() { grep -c 'DROP DATABASE' "$TEST_DIR/calls" || true; }
reboot() { # a service that does not start with the server stays stopped
    local service
    for service in plusemu plus-manager; do if [ -e "$TEST_DIR/disabled/$service" ]; then touch "$TEST_DIR/stopped/$service"; fi; done
}

test_killed_after_pause() {
    killed_update pause
    if website_runs || service_runs plusemu; then return 1; fi
    # --check changes nothing, and says what to do.
    : > "$TEST_DIR/calls"
    : > "$TEST_DIR/terminal"
    run_update --check
    grep -Fq 'did not finish' "$TEST_DIR/terminal"
    grep -Fq 'Install the update with: sudo plusemu-update' "$TEST_DIR/terminal"
    [[ ! -s "$TEST_DIR/calls" ]]
    if service_runs plusemu; then return 1; fi
    # Nothing was changed, so the next run only starts the hotel, also when it cannot look for new versions.
    GITHUB=offline
    fails --yes
    GITHUB=''
    if grep -q 'DROP DATABASE' "$TEST_DIR/calls"; then return 1; fi
    same_hotel
    hotel_runs
    run_update --yes
    updated_hotel
    hotel_runs
}
test_killed_after_move() {
    killed_update move
    [[ ! -e "$emulator/Plus Emulator" ]]
    if website_runs || service_runs plusemu; then return 1; fi
    # The other options that change the hotel wait for the restore.
    # shellcheck disable=SC2030
    if (THEMES_ACTION='' client_themes_main) < /dev/null; then return 1; fi
    grep -Fq 'sudo plusemu-update' "$TEST_DIR/terminal"
    # A rollback goes back to the version before the update that was killed, and does that once.
    : > "$TEST_DIR/calls"
    run_update --yes --rollback
    [[ $(grep -c '^dump' "$TEST_DIR/calls") == 0 ]]
    same_hotel
    hotel_runs
    run_update --yes
    updated_hotel
    hotel_runs
    # The update did not reach the database, so a plain run puts the files back by itself and leaves the database alone.
    fresh_hotel
    killed_update move
    systemctl start plus-manager
    players_play
    LATEST_EMULATOR=v4.1.0 LATEST_CLIENT=v5.0.0 run_update --yes
    [[ $(restores) == 0 ]]
    grep -Fqi 'restored to the version it had before' "$TEST_DIR/terminal"
    same_hotel
    hotel_runs
}
test_killed_in_migration() {
    # Someone can have started the hotel by hand and stopped it again, so only the owner takes the database back.
    local case
    for case in stopped runs; do
        fresh_hotel
        killed_update migration --update-cms
        systemctl start plusemu
        players_play
        if [ "$case" = stopped ]; then systemctl stop plusemu; fi
        cp "$TEST_DIR/etc/update-record" "$TEST_DIR/record"
        cp "$TEST_DIR/database" "$TEST_DIR/database-before"
        : > "$TEST_DIR/calls"
        : > "$TEST_DIR/terminal"
        fails --yes
        [[ ! -s "$TEST_DIR/calls" ]]
        cmp "$TEST_DIR/record" "$TEST_DIR/etc/update-record"
        cmp "$TEST_DIR/database-before" "$TEST_DIR/database"
        grep -Fq 'sudo plusemu-update --rollback' "$TEST_DIR/terminal"
        grep -Eq 'what players did since 20[0-9-]+ [0-9:]+ UTC is lost' "$TEST_DIR/terminal"
        run_update --yes --rollback
        [[ $(restores) == 1 ]]
        grep -Fqi 'restored to the version it had before' "$TEST_DIR/terminal"
        same_hotel
        : > "$TEST_DIR/played"
        hotel_runs
    done
}
test_killed_at_start() {
    # Players can come in from the moment that the new emulator starts, so nothing takes the database back by itself after that.
    killed_update start
    service_runs plusemu
    players_play
    reboot
    if service_runs plusemu; then return 1; fi
    : > "$TEST_DIR/calls"
    run_update --yes
    updated_hotel
    [[ $(restores) == 0 ]]
    grep -Fq 'sudo plusemu-update --rollback' "$TEST_DIR/terminal"
    hotel_runs
}
test_stopped_at_start() {
    # The same goes for Ctrl+C and a stop signal in the update itself.
    local KILL_WITH=TERM KILL_AT=start
    players_play
    set +e
    (set -e; UPDATE_PID=$BASHPID; update_main --yes) < /dev/null
    [ "$?" = 143 ] || return 1
    set -e
    updated_hotel
    [[ $(restores) == 0 ]]
    grep -Fq 'sudo plusemu-update --rollback' "$TEST_DIR/terminal"
    hotel_runs
}
test_broken_after_kill() {
    # An emulator that does not start any more is no reason to take the database back either.
    killed_update start
    players_play
    reboot
    BROKEN_EMULATOR=v6.0.0
    : > "$TEST_DIR/calls"
    fails --yes
    updated_hotel
    [[ $(restores) == 0 ]]
    # A newer release can repair it.
    LATEST_EMULATOR=v6.1.0 run_update --yes
    [[ $(< "$emulator/Plus Emulator") == 'emulator v6.1.0' && $(restores) == 0 ]]
    hotel_runs
}
test_rollback_after_kill() {
    # The owner can still choose to go back, and that restores the backup once.
    killed_update start
    : > "$TEST_DIR/calls"
    run_update --yes --rollback
    [[ $(restores) == 1 ]]
    same_hotel
    : > "$TEST_DIR/played"
    hotel_runs
}
test_refused_rollback() {
    # No means that nothing changes, also not when the program ends.
    local asked=$TEST_DIR/asked
    ask() { echo "$2" >> "$asked"; printf -v "$1" '%s' "$ANSWER"; }
    for moment in migration start; do
        fresh_hotel
        killed_update "$moment"
        cp "$TEST_DIR/etc/update-record" "$TEST_DIR/record"
        : > "$TEST_DIR/calls"
        : > "$asked"
        ANSWER=n
        fails --rollback
        [[ ! -s "$TEST_DIR/calls" && $(wc -l < "$asked") == 1 ]]
        cmp "$TEST_DIR/record" "$TEST_DIR/etc/update-record"
        # Yes restores the backup, after one question.
        : > "$asked"
        ANSWER=y
        run_update --rollback
        [[ $(restores) == 1 && $(wc -l < "$asked") == 1 ]]
        same_hotel
        : > "$TEST_DIR/played"
        hotel_runs
    done
}
test_killed_rollback() {
    # A rollback that was killed is finished by another one. A plain run only does something when the database did not change yet.
    run_update --yes
    : > "$TEST_DIR/played"
    killed_update restore --rollback
    : > "$TEST_DIR/calls"
    run_update --yes --rollback
    [[ $(restores) == 1 ]]
    same_hotel
    : > "$TEST_DIR/played"
    hotel_runs
    fresh_hotel
    run_update --yes
    killed_update restore --rollback
    : > "$TEST_DIR/calls"
    fails --yes
    [[ ! -s "$TEST_DIR/calls" ]]
    run_update --yes --rollback
    same_hotel
    for action in '' --rollback; do
        fresh_hotel
        run_update --yes
        killed_update files --rollback
        : > "$TEST_DIR/calls"
        # shellcheck disable=SC2086 # no option at all
        run_update --yes $action
        if [ -z "$action" ]; then
            [[ $(restores) == 0 ]]
            updated_hotel
        else
            [[ $(restores) == 1 ]]
            same_hotel
            : > "$TEST_DIR/played"
        fi
        hotel_runs
    done
}
test_rollback_without_answer() {
    # Players can be in an emulator that runs without an answer on its web port, so the rollback stays and is not undone.
    run_update --yes
    BROKEN_EMULATOR=v4.1.0
    : > "$TEST_DIR/played"
    : > "$TEST_DIR/calls"
    : > "$TEST_DIR/terminal"
    run_update --yes --rollback
    [[ $(restores) == 1 ]]
    same_hotel
    grep -Fq 'Not everything runs: plusemu' "$TEST_DIR/terminal"
    grep -Fq "$UPDATE_LOG" "$TEST_DIR/terminal"
    service_runs plusemu
    BROKEN_EMULATOR=''
    LATEST_EMULATOR=v4.1.0 LATEST_CLIENT=v5.0.0 run_update --yes
    same_hotel
    : > "$TEST_DIR/played"
    hotel_runs
}
test_client_only() {
    # The backup of a client update has only the client, so nothing reads the emulator, and a rollback keeps what players did.
    local backup
    LATEST_EMULATOR=v4.1.0
    tar() { if [[ " $* " == *' -cf '* && " $* " == *' emulator'* ]]; then return 2; fi; command tar "$@"; }
    run_update --yes
    [[ $(< "$client/index.html") == 'client v7.0.0' ]]
    backup=$(find "$BACKUP_ROOT" -mindepth 1 -maxdepth 1 -name '[0-9]*' | sort | tail -1)
    [[ $(ls "$backup") == $'SHA256SUMS\nfiles.tar.gz\nparts.txt\nversions.env' && $(< "$backup/parts.txt") == 'client client-themes' ]]
    [[ $(command tar -tf "$backup/files.tar.gz" | cut -d/ -f1 | sort -u) == client* ]]
    players_play
    sed -i "s/^ASSETS_VERSION=.*/ASSETS_VERSION='later'/" "$VERSIONS_FILE"
    : > "$TEST_DIR/calls"
    : > "$TEST_DIR/terminal"
    run_update --yes --rollback
    grep -Fq 'only these folders go back: client client-themes' "$TEST_DIR/terminal"
    if grep -Eq 'systemctl (stop|start|restart)|DROP DATABASE|^dump' "$TEST_DIR/calls"; then return 1; fi
    grep -qx "ASSETS_VERSION='later'" "$VERSIONS_FILE" && grep -qx "CLIENT_VERSION='v5.0.0'" "$VERSIONS_FILE"
    diff -r "$TEST_DIR/before-kill/client" "$client"
    hotel_runs
    # A second rollback undoes the first one.
    run_update --yes --rollback
    [[ $(< "$client/index.html") == 'client v7.0.0' ]]
    hotel_runs
    # The rollback of files opens the website again when a killed update closed it.
    LATEST_EMULATOR=v6.0.0
    killed_update pause
    run_update --yes --rollback
    grep -Fq 'only these folders go back' "$TEST_DIR/terminal"
    hotel_runs
}
test_folders_of_the_owner() {
    # An update removes only the folder that it made itself.
    local name names=(.restore .previous .emulator-backups .update-mine)
    for name in "${names[@]}"; do mkdir "$HOTEL_ROOT/$name" && echo mine > "$HOTEL_ROOT/$name/file"; done
    run_update --yes
    updated_hotel
    run_update --yes --rollback
    MIGRATION=fail
    fails --yes
    for name in "${names[@]}"; do [[ $(< "$HOTEL_ROOT/$name/file") == mine ]]; done
}
test_new_emulator_fails() {
    BROKEN_EMULATOR=v6.0.0
    fails --yes
    same_hotel
    hotel_runs
}
test_started_after_kill() {
    # The owner starts the hotel by hand after a killed update. A restore would undo what players do from then on, so the owner decides.
    killed_update migration
    systemctl start plusemu
    players_play
    : > "$TEST_DIR/calls"
    : > "$TEST_DIR/terminal"
    fails --yes
    grep -Fq 'sudo plusemu-update --rollback' "$TEST_DIR/terminal"
    [[ ! -s "$TEST_DIR/calls" ]]
    service_runs plusemu
    run_update --yes --rollback
    [[ $(restores) == 1 ]]
    same_hotel
    : > "$TEST_DIR/played"
    hotel_runs
}
test_failed_recovery() {
    MIGRATION=fail
    IMPORT=failed
    fails --yes
    IMPORT=ok MIGRATION=ok
    # The database is not complete, so nothing may start.
    [[ $(stopped_services) == $'plus-manager\nplusemu' && $(disabled_services) == $'plus-manager\nplusemu' ]]
    if website_runs || scheduler_runs; then return 1; fi
    grep -Fq "Your backup is in $BACKUP_ROOT/" "$TEST_DIR/terminal"
    grep -Fq 'try the restore again with: sudo plusemu-update --rollback' "$TEST_DIR/terminal"
    fails --yes
    run_update --yes --rollback
    same_hotel
    hotel_runs
}
test_backups_of_the_emulator() {
    # The program stops at a move, and the emulator's own database backups survive wherever they are then.
    local target
    for target in "$emulator" "$HOTEL_ROOT/client"; do
        fresh_hotel
        FAILED_MOVE=$target
        fails --yes
        FAILED_MOVE=''
        LATEST_EMULATOR=v4.1.0 LATEST_CLIENT=v5.0.0 run_update --yes
        [[ $(< "$emulator/backups/before-migration.sql") == dump ]]
        same_hotel
        hotel_runs
    done
}
test_failed_client_move() {
    # The emulator keeps running while only the client is updated, so its plugins save data that a restore must not touch.
    LATEST_EMULATOR=v4.1.0
    before_failed_move() { printf '{"xp": 7}\n' > "$emulator/plugins/.data/levels/state.json"; }
    for FAILED_MOVE in "$HOTEL_ROOT/client" "$HOTEL_ROOT/client-themes"; do
        : > "$TEST_DIR/calls"
        fails --yes
        [[ $(< "$emulator/plugins/.data/levels/state.json") == '{"xp": 7}' && $(< "$client/index.html") == 'client v5.0.0' ]]
        if grep -Eq 'systemctl (stop|start|restart)|DROP DATABASE' "$TEST_DIR/calls"; then return 1; fi
        hotel_runs
    done
    FAILED_MOVE=''
    before_failed_move() { :; }
}
test_failed_start() {
    # A program that does not start after a finished update is a warning. The next update tries it again.
    BROKEN_SERVICES=plus-manager
    run_update --yes
    updated_hotel
    grep -Fq 'journalctl -u plus-manager' "$TEST_DIR/terminal"
    [[ $(stopped_services) == plus-manager ]]
    # Only what the update could not start belongs to it.
    touch "$TEST_DIR/stopped/plusemu"
    : > "$TEST_DIR/terminal"
    run_update --check
    grep -Fq plus-manager "$TEST_DIR/terminal"
    grep -Fq 'Everything is up to date.' "$TEST_DIR/terminal"
    # shellcheck disable=SC2030
    (require_finished_update)
    run_update --yes
    [[ $(stopped_services) == $'plus-manager\nplusemu' ]]
    BROKEN_SERVICES=''
    run_update --yes
    if service_runs plusemu; then return 1; fi
    rm "$TEST_DIR/stopped/plusemu"
    hotel_runs
}
test_rollback_after_failed_start() {
    BROKEN_SERVICES=plus-manager
    run_update --yes
    : > "$TEST_DIR/calls"
    BROKEN_SERVICES=''
    run_update --yes --rollback
    [[ $(restores) == 1 ]]
    same_hotel
    : > "$TEST_DIR/played"
    hotel_runs
}
test_failed_enable() {
    UNENABLED_SERVICES=plusemu
    run_update --yes
    grep -Fq 'plusemu' "$TEST_DIR/terminal"
    [[ $(disabled_services) == plusemu && -f "$TEST_DIR/etc/update-record" ]]
    UNENABLED_SERVICES=''
    run_update --yes
    hotel_runs
}
test_unsaved_record() {
    # The database is back, but the record cannot say so. Then nothing starts, because the next rollback restores the backup again.
    MIGRATION=fail
    mv() { if [[ $* == *update-record.new* && $FULL_DISK == 1 ]] && grep -qx "UPDATE_STEP='starting'" "$TEST_DIR/etc/update-record.new"; then return 1; fi; command mv "$@"; }
    FULL_DISK=1
    fails --yes
    [[ $(stopped_services) == $'plus-manager\nplusemu' ]]
    grep -Fq 'then run: sudo plusemu-update --rollback' "$TEST_DIR/terminal"
    FULL_DISK=0 MIGRATION=ok
    run_update --yes --rollback
    same_hotel
    hotel_runs
}
test_broken_versions_file() {
    # The restore needs only the record and the backup.
    killed_update migration
    printf "EMULATOR_VERSION='v6" > "$VERSIONS_FILE"
    run_update --yes --rollback
    same_hotel
    hotel_runs
    # Without a restore the versions count as unknown, so the update installs the newest ones.
    printf "EMULATOR_VERSION='v6" > "$VERSIONS_FILE"
    run_update --yes
    updated_hotel
    hotel_runs
    # A write that fails leaves the old file.
    for file in VERSIONS_FILE STATE_FILE; do
        cp "${!file}" "$TEST_DIR/before-write"
        if (ulimit -f 0; if [ "$file" = STATE_FILE ]; then save_state; else save_versions; fi) 2> /dev/null; then return 1; fi
        cmp "$TEST_DIR/before-write" "${!file}"
    done
}
test_website_still_works() {
    # The update waits for a task that already runs while the hotel and the website stay open. Pages end after the pause, and players stay until then.
    local real_cms waited=0 left=100 pages=0 late=0 site_task
    real_cms=$(realpath "$cms")
    process_folder() { case $1 in 70) if [ "$pages" -lt 2 ]; then echo /; fi ;; 72 | 74) echo "$real_cms" ;; 73) echo /srv/another-website ;; 75) echo "$real_cms/public" ;; esac; }
    process_start() { if [ -n "$(process_folder "$1")" ]; then echo 1000; fi; }
    pgrep() {
        if [ "$1" = -P ]; then echo 70; return; fi
        # Another website, also when it was started in the folder of this one.
        echo '73 php artisan schedule:run'
        echo '74 php /srv/another-website/artisan schedule:run'
        if [ "$waited" -lt "$left" ]; then echo "$site_task"; fi
        if [ "$late" = 1 ] && ! website_runs; then echo "$site_task"; fi
    }
    sleep() {
        if website_runs; then waited=$((waited + 1)); else pages=$((pages + 1)); fi
        if ! service_runs plusemu; then echo 'players were disconnected' >> "$TEST_DIR/calls"; fi
    }
    for site_task in '72 php artisan schedule:run' '75 /usr/bin/php ../artisan import:furni'; do
        fresh_hotel
        waited=0 pages=0
        run_update --yes
        [[ $(restores) == 0 ]]
        grep -Fq "still runs: ${site_task#* }" "$TEST_DIR/terminal"
        if grep -q 'players were disconnected' "$TEST_DIR/calls"; then return 1; fi
        hotel_runs
    done
    # After 15 minutes the update stops with nothing changed. A task that starts just before the pause stops it before the backup.
    for late in 0 1; do
        fresh_hotel
        waited=0 pages=0 left=$((late ? 0 : 1000))
        fails --yes
        grep -Fq "${site_task#* }" "$TEST_DIR/terminal"
        if grep -Eq '^dump|systemctl stop' "$TEST_DIR/calls"; then return 1; fi
        if [ "$late" = 0 ]; then
            grep -Fq 'after 15 minutes' "$TEST_DIR/terminal"
            [[ $pages == 0 ]]
        fi
        same_hotel
        hotel_runs
    done
}
test_queue_workers() {
    # Every worker ends its job and restarts before the backup, whatever keeps its queue. An idle one restarts at once.
    local real_cms started worker
    real_cms=$(realpath "$cms")
    process_folder() { case $1 in 81 | 82 | 83 | 85) echo "$real_cms" ;; 84) echo / ;; esac; }
    # Worker 81 gets a new process with the same number, as after a restart of a small container.
    process_start() { case $1 in 81) if grep -q 'artisan queue:restart' "$TEST_DIR/calls"; then echo 2000; else echo 1000; fi ;; *) echo 1000 ;; esac; }
    pgrep() {
        if [ "$1" = -P ]; then return 1; fi
        echo '81 php artisan queue:work redis --queue=high,default'
        # These start the workers and run no jobs themselves.
        echo '82 php artisan queue:listen'
        echo '83 php artisan horizon:supervisor hotel-1'
        if [ "$worker" = busy ] || ! grep -q 'artisan queue:restart' "$TEST_DIR/calls"; then echo "84 /usr/bin/php $real_cms/artisan queue:work beanstalkd"; fi
        if [ "$worker" = force ]; then echo '85 php artisan queue:work --force'; fi
    }
    # A row that an earlier job left behind does not count.
    sql() { if [[ $* == *reserved_at* ]]; then echo 1; else real_sql "$@"; fi; }
    printf 'QUEUE_CONNECTION=database\n' >> "$cms/.env"
    run_update --yes
    grep -q '^runuser -u www-data .*artisan queue:restart' "$TEST_DIR/calls"
    hotel_runs
    for worker in busy force; do
        fresh_hotel
        fails --yes
        if [ "$worker" = busy ]; then grep -Fq 'queue:work beanstalkd' "$TEST_DIR/terminal"; else grep -Fq 'queue:work --force' "$TEST_DIR/terminal"; fi
        if grep -Eq '^dump|systemctl stop' "$TEST_DIR/calls"; then return 1; fi
        same_hotel
        hotel_runs
    done
}
test_unreadable_state() {
    for UNREADABLE_SERVICES in plusemu plus-manager php8.5-fpm; do
        : > "$TEST_DIR/terminal"
        fails --yes
        grep -Fq 'Nothing was changed' "$TEST_DIR/terminal"
        if grep -q '^dump' "$TEST_DIR/calls"; then return 1; fi
        same_hotel
        UNREADABLE_SERVICES=''
        hotel_runs
    done
}
RECOVERY_CASES=(killed_after_pause killed_after_move killed_in_migration killed_at_start stopped_at_start broken_after_kill rollback_after_kill refused_rollback
    killed_rollback rollback_without_answer client_only folders_of_the_owner new_emulator_fails started_after_kill failed_recovery backups_of_the_emulator failed_client_move failed_start rollback_after_failed_start
    failed_enable unsaved_record broken_versions_file website_still_works queue_workers unreadable_state)
for name in "${RECOVERY_CASES[@]}"; do
    fresh_hotel
    # A subshell, so the changes of one case do not reach the next.
    (test_"$name")
done
fresh_hotel
LATEST_EMULATOR=v4.1.0 LATEST_CLIENT=v5.0.0 LATEST_ATOM=v1.3.0
for name in mariadb-dump runuser php sql; do eval "$(declare -f "real_$name" | sed '1s/^real_//')"; done
unset -f mv

# The update command replaces its own file while it runs, so the running one keeps reading what it started with.
printf 'the running command\n' > "$UPDATE_COMMAND"
exec 8< "$UPDATE_COMMAND"
install_update_command
[ "$(cat <&8)" = 'the running command' ]
exec 8<&-
[ "$(stat -c %a "$UPDATE_COMMAND")" = 755 ] && bash -n "$UPDATE_COMMAND" && grep -q ' update "$@"' "$UPDATE_COMMAND"
[ -z "$(find "${UPDATE_COMMAND%/*}" -name 'plusemu-update.*')" ]

# ---------------------------------------------------------------- a new install

(
    HOTEL_ROOT=$TEST_DIR/new-hotel VERSIONS_FILE=$TEST_DIR/new-hotel-versions.env
    mkdir -p "$HOTEL_ROOT"
    preflight
    LATEST_EMULATOR=v4.2.0
    clone_code=$(declare -f clone)
    clone() { printf '%s\n' "$2" >> "$TEST_DIR/new-hotel-clones"; }
    download_releases
    # A new hotel gets the newest Atom CMS release, and a rerun keeps the website it has.
    [[ $(< "$TEST_DIR/new-hotel-clones") == v1.3.0 ]]
    grep -qx "ATOM_CMS='v1.3.0'" "$VERSIONS_FILE"
    eval "$clone_code"
    download_releases
    cms=$HOTEL_ROOT/cms
    [[ $(< "$cms/version.txt") == v1.3.0 ]]
    printf 'my change\n' >> "$cms/artisan"
    git -C "$cms" -c user.name=Owner -c user.email=owner@example.com commit -qam mine
    printf 'my other change\n' >> "$cms/package.json"
    cp -a "$cms" "$TEST_DIR/installed-website"
    for LATEST_ATOM in v1.2.0 offline; do
        download_releases
        diff -r "$TEST_DIR/installed-website" "$cms"
    done
    # A hotel without a saved version keeps its website too, and the installer does not guess a version.
    sed -i '/^ATOM_CMS=/d' "$VERSIONS_FILE"
    download_releases
    diff -r "$TEST_DIR/installed-website" "$cms"
    grep -qx "ATOM_CMS=''" "$VERSIONS_FILE"
    # ATOM_REF chooses another website, but never over the owner's changes.
    : > "$TEST_DIR/terminal"
    if (ATOM_REF=dev download_releases); then exit 1; fi
    grep -Fq 'sudo ATOM_REF=dev plusemu-update --update-cms' "$TEST_DIR/terminal"
    diff -r "$TEST_DIR/installed-website" "$cms"
    git -C "$cms" reset -q --hard HEAD~1
    # Without the saved commit, a tag can hide the owner's commits, so the website stays and the update with a backup replaces it.
    cp "$VERSIONS_FILE" "$TEST_DIR/versions-with-commit"
    owner_commit mine.txt
    git -C "$cms" tag my-theme
    : > "$TEST_DIR/terminal"
    for commit in '' 0000000000000000000000000000000000000000; do
        sed -i "s/^ATOM_CMS_COMMIT=.*/ATOM_CMS_COMMIT='$commit'/" "$VERSIONS_FILE"
        ATOM_REF=dev download_releases
        [[ -f "$cms/mine.txt" && $(< "$cms/version.txt") == v1.3.0 ]]
        grep -Fq 'sudo ATOM_REF=dev plusemu-update --update-cms' "$TEST_DIR/terminal"
    done
    git -C "$cms" tag -d my-theme
    git -C "$cms" reset -q --hard HEAD~1
    cp "$TEST_DIR/versions-with-commit" "$VERSIONS_FILE"
    ATOM_REF=dev download_releases
    [[ $(< "$cms/version.txt") == dev-2 ]]
    grep -qx "ATOM_CMS='dev'" "$VERSIONS_FILE"
    # A website without its .git folder keeps its settings and uploads.
    rm -rf "$cms/.git"
    printf 'settings\n' > "$cms/.env"
    download_releases
    [[ $(< "$cms/.env") == settings ]]
    # The owner's folders start empty, also when the releases ship files in them.
    for folder in emulator/plugins client/plugins client/themes; do
        [[ -d $HOTEL_ROOT/$folder && -z $(ls -A "$HOTEL_ROOT/$folder") && $(stat -c %a "$HOTEL_ROOT/$folder") == 755 ]]
    done
    # A rerun keeps what the owner added and brings back a missing folder.
    printf 'levels\n' > "$HOTEL_ROOT/emulator/plugins/levels.dll"
    mkdir -p "$HOTEL_ROOT/client/plugins/battlepass"
    rm -rf "$HOTEL_ROOT/client/themes"
    download_releases
    [[ -f $HOTEL_ROOT/emulator/plugins/levels.dll && -d $HOTEL_ROOT/client/plugins/battlepass ]]
    [[ -d $HOTEL_ROOT/client/themes && $(stat -c %a "$HOTEL_ROOT/client/themes") == 755 ]]
    # A rerun writes the installer's client settings again and keeps the owner's plugin list and theme.
    # shellcheck disable=SC1090
    . "$STATE_FILE"
    derive_settings
    load_installer_files
    config=$HOTEL_ROOT/client/configuration
    mkdir -p "$config" "$TEST_DIR/stock-config"
    cp "$config"/*.example* "$TEST_DIR/stock-config/"
    write_client_config "$TEST_DIR/stock-config"
    write_client_config
    cmp "$config/ui-config.json" "$TEST_DIR/stock-config/ui-config.json"
    jq '. + {"plugins.enabled": ["battlepass", "clock"], "theme.active": "neon", "theme.choices": ["neon"]}' "$config/ui-config.json" > "$TEST_DIR/ui" && cat "$TEST_DIR/ui" > "$config/ui-config.json"
    write_client_config
    [[ $(jq -c '."plugins.enabled"' "$config/ui-config.json") == '["battlepass","clock"]' && $(jq -r '."theme.active"' "$config/ui-config.json") == neon ]]
    [[ $(jq -c '."theme.choices"' "$config/ui-config.json") == '["neon"]' ]]
    [[ $(jq -S 'del(."plugins.enabled", ."theme.active", ."theme.choices")' "$config/ui-config.json") == "$(jq -S . "$TEST_DIR/stock-config/ui-config.json")" ]]
    # It keeps the client language too, also a form set by hand. The language step that follows sets it when the language changed.
    cmp "$config/renderer-config.json" "$TEST_DIR/stock-config/renderer-config.json"
    jq '."base.locale" = "de-AT"' "$config/renderer-config.json" > "$TEST_DIR/renderer" && cat "$TEST_DIR/renderer" > "$config/renderer-config.json"
    write_client_config
    [[ $(jq -r '."base.locale"' "$config/renderer-config.json") == de-AT ]]
    [[ $(jq -S 'del(."base.locale")' "$config/renderer-config.json") == "$(jq -S 'del(."base.locale")' "$TEST_DIR/stock-config/renderer-config.json")" ]]
)

printf 'Bash update checks passed\n' >&4
