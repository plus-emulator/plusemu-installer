#!/usr/bin/env bash
# shellcheck disable=SC2034,SC1090 # the overrides are read by the sourced install.sh functions; the state file is sourced
# The Rust website (Atom Nuxt and atom-rust) on a new install and on an installed PHP hotel, against fake releases and programs.
set -Eeuo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
TEST_DIR=$(mktemp -d)
trap 'code=$?; if ((code)); then cat "$TEST_DIR/log" "$TEST_DIR/update.log" "$TEST_DIR/terminal" >&4 2> /dev/null; fi; rm -rf "$TEST_DIR"' EXIT
trap 'printf "Failed at line %s\n" "$LINENO" >&2' ERR
source <(sed '/^main "\$@"$/d' "$ROOT/install.sh")
exec 4>&1
exec 3> "$TEST_DIR/terminal"
exec > "$TEST_DIR/log" 2>&1

TEMPLATES=$ROOT/templates
TTY=/dev/null
LOG=$TEST_DIR/log
UPDATE_LOG=$TEST_DIR/update.log
LOCK_FILE=$TEST_DIR/update.lock
HOTEL_ROOT=$TEST_DIR/hotel
STATE_FILE=$TEST_DIR/etc/hotel.env
VERSIONS_FILE=$TEST_DIR/etc/versions.env
BACKUP_ROOT=$TEST_DIR/backups
NIGHTLY_ROOT=$BACKUP_ROOT/nightly
BACKUP_COMMAND=$TEST_DIR/sbin/plusemu-backup
BACKUP_CRON=$TEST_DIR/cron.d/plusemu-backup
BACKUP_LOG=$TEST_DIR/plusemu-backup.log
HEALTH_COMMAND=$TEST_DIR/sbin/plusemu-health
HEALTH_CRON=$TEST_DIR/cron.d/plusemu-health
HEALTH_LOG=$TEST_DIR/plusemu-health.log
HEALTH_STATE=$TEST_DIR/lib/health.state
UPDATE_COMMAND=$TEST_DIR/sbin/plusemu-update
CMS_CRON=$TEST_DIR/cron.d/atom-cms
AVATAR_CRON=$TEST_DIR/cron.d/plusemu-avatars
NGINX_DIR=$TEST_DIR/nginx
REAL_IP_CONF=$NGINX_DIR/conf.d/cloudflare-real-ip.conf
SSL_DIR=$TEST_DIR/ssl
UNIT_DIR=$TEST_DIR/systemd
SITE=$NGINX_DIR/sites-available/hotel.conf
RELEASES=$TEST_DIR/releases
CALLS=$TEST_DIR/calls
MIGRATE=ok
NGINX_TEST=ok
mkdir -p "$TEST_DIR/etc" "$TEST_DIR/fakebin" "$TEST_DIR/cron.d" "$UNIT_DIR" "$NGINX_DIR/conf.d" "$NGINX_DIR/sites-available" "$NGINX_DIR/sites-enabled"
: > "$CALLS"

# Every program that could change this PC only records its call.
preflight() { ARCH=x64; }
load_installer_files() { TEMPLATES=$ROOT/templates; }
for program in chown chgrp composer npm php ufw apt-get; do
    eval "$program() { printf '%s %s\n' $program \"\$*\" >> \"\$CALLS\"; }"
done
sleep() { :; }
# shellcheck source=tests/services.sh
. "$ROOT/tests/services.sh"
eval "fake_$(declare -f systemctl)"
systemctl() {
    fake_systemctl "$@" || return "$?"
    # Redis is installed only when REDIS_UNIT=yes.
    if [ "$*" = 'cat redis-server' ] && [ "${REDIS_UNIT:-no}" != yes ]; then return 1; fi
    # nginx already sends visitors to the usual ports of the Rust website.
    if [[ $1 == @(start|restart) && $* == *atom-* ]] && ! website_checked; then echo 'visitors can use the website' >> "$CALLS"; fi
}
website_checked() { [ -e "$UNIT_DIR/atom-rust.service.d/update-check.conf" ]; }
nginx() {
    printf 'nginx %s\n' "$*" >> "$CALLS"
    if [ "${1:-}" = -v ]; then echo 'nginx version: nginx/1.26.3' >&2; fi
    [ "$NGINX_TEST" = ok ]
}
runuser() {
    printf 'runuser %s\n' "$*" >> "$CALLS"
    if [[ $* == *migrate* ]]; then [ "$MIGRATE" = ok ]; fi
}
git() { # records the call; a clone makes an empty checkout unless GIT_CLONE=failed
    printf 'git %s\n' "$*" >> "$CALLS"
    if [ "${1:-}" = clone ]; then
        [ "${GIT_CLONE:-ok}" = ok ] || return 128
        mkdir -p "${*: -1}/.git"
    fi
}
port_answers() {
    case $1 in
        8100) service_runs atom-rust && ! website_checked ;;
        3100) service_runs atom-nuxt && ! website_checked ;;
        18100) service_runs atom-rust && website_checked ;;
        13100) service_runs atom-nuxt && website_checked ;;
    esac
}
pgrep() { return 1; }
call_line() { grep -n -m1 "$1" "$CALLS" | cut -d: -f1; }
run_health_check() { echo run_health_check >> "$CALLS"; }
configure_firewall() { :; }
configure_remote_database() { :; }
mariadb-dump() { echo dump >> "$CALLS"; hotel_tables; echo '-- Dump completed on 2026-12-21 10:00:00'; }
sql() {
    printf 'sql %s\n' "$*" >> "$CALLS"
    if [[ " $* " == *' -e '* || " $* " == *' -N '* ]]; then echo 1; else cat > /dev/null; fi
}
curl() {
    local arg url='' out='' prev=''
    for arg in "$@"; do
        if [ "$prev" = -o ]; then out=$arg; fi
        if [[ $arg == http* ]]; then url=$arg; fi
        prev=$arg
    done
    case $url in
        https://github.com/atom-projects/atom-rust/releases/latest)
            printf 'https://github.com/atom-projects/atom-rust/releases/tag/%s' "$LATEST_RUST" ;;
        https://github.com/atom-projects/atom-nuxt/releases/latest)
            printf 'https://github.com/atom-projects/atom-nuxt/releases/tag/%s' "$LATEST_NUXT" ;;
        https://github.com/plus-emulator/PlusEMU/releases/latest)
            printf 'https://github.com/plus-emulator/PlusEMU/releases/tag/v1' ;;
        https://github.com/plus-emulator/Volt/releases/latest)
            printf 'https://github.com/plus-emulator/Volt/releases/tag/c1' ;;
        https://github.com/*/releases/download/*)
            local file=$RELEASES/${url#https://github.com/}
            if [ ! -f "$file" ]; then
                if [[ " $* " == *' -w '* ]]; then printf 404; return 0; fi
                return 22
            fi
            if [ -n "$out" ]; then cp "$file" "$out"; else cat "$file"; fi
            if [[ " $* " == *' -w '* ]]; then printf 200; fi ;;
        http://127.0.0.1:8080/*) if service_runs plusemu && [ -z "${BROKEN_EMULATOR:-}" ]; then printf 200; else printf 000; fi ;;
        *) return 7 ;;
    esac
}

release_dir() { printf '%s/atom-projects/%s/releases/download/%s' "$RELEASES" "$1" "$2"; }
make_rust_release() { # make_rust_release <tag>
    local dir=$TEST_DIR/build/rust-$1 out
    out=$(release_dir atom-rust "$1")
    mkdir -p "$dir/public/install" "$out"
    printf '#!/bin/sh\necho atom-rust %s\n' "$1" > "$dir/atom-rust"
    chmod 755 "$dir/atom-rust"
    printf 'installer\n' > "$dir/public/install/index.html"
    printf 'APP_KEY=\nDATABASE_URL=mariadb://plus:secret@127.0.0.1:3306/plus\nSESSION_DRIVER=redis\nCACHE_STORE=redis\nLOG_CHANNEL=stderr\nEXAMPLE_ONLY=kept\n' > "$dir/.env.example"
    tar -C "$dir" -czf "$out/atom-rust-linux-x86_64.tar.gz" atom-rust public .env.example
    (cd "$out" && sha256sum atom-rust-linux-x86_64.tar.gz > SHA256SUMS)
}
make_nuxt_release() { # make_nuxt_release <tag>: one archive for each theme
    local theme dir out
    out=$(release_dir atom-nuxt "$1")
    mkdir -p "$out"
    for theme in atom dusk official; do
        dir=$TEST_DIR/build/nuxt-$1-$theme
        mkdir -p "$dir/.output/server" "$dir/.output/public/_nuxt"
        printf 'nuxt %s %s\n' "$1" "$theme" > "$dir/.output/server/index.mjs"
        printf 'bundle\n' > "$dir/.output/public/_nuxt/app.js"
        tar -C "$dir" -czf "$out/atom-nuxt-$theme.tar.gz" .output
    done
    (cd "$out" && sha256sum atom-nuxt-*.tar.gz > SHA256SUMS)
}
make_rust_release v1.0.0
make_nuxt_release v1.0.0
LATEST_RUST=v1.0.0 LATEST_NUXT=v1.0.0

expect_terminal() { grep -qF -- "$1" "$TEST_DIR/terminal" || { echo "expected on the terminal: $1"; exit 1; }; }
expect_no_terminal() { if grep -qF -- "$1" "$TEST_DIR/terminal"; then echo "unexpected on the terminal: $1"; exit 1; fi; }
expect_call() { grep -qF -- "$1" "$CALLS" || { echo "expected call: $1"; cat "$CALLS"; exit 1; }; }
expect_no_call() { if grep -qE -- "$1" "$CALLS"; then echo "unexpected call: $(grep -E -- "$1" "$CALLS")"; exit 1; fi; }
expect_env() { grep -qxF -- "$2" "$1" || { echo "expected in $1: $2"; cat "$1"; exit 1; }; }
expect_site() { grep -qxF -- "$1" "$SITE" || { echo "expected in the site: $1"; cat "$SITE"; exit 1; }; }
expect_no_site() { if grep -qE -- "$1" "$SITE"; then echo "unexpected in the site: $(grep -E -- "$1" "$SITE")"; exit 1; fi; }
same_site() { [ "$(< "$1")" = "$(< "$SITE")" ] || { diff "$1" "$SITE"; exit 1; }; } # same_site <file>: the site has its content, apart from trailing empty lines
site_line() { grep -nxF -- "$1" "$SITE" | head -n 1 | cut -d: -f1; }
state() { (unset "$1"; . "$STATE_FILE"; printf '%s' "${!1-}"); }
fails() { ! ("$@") > /dev/null 2>&1; }
run_update() { (set -e; update_main "$@") < /dev/null; }
fails_update() {
    set +e
    run_update "$@"
    local status=$?
    set -e
    [ "$status" -ne 0 ]
}

# ---------------------------------------------------------------- the choice

server_answers() { export PLUSEMU_DOMAIN=example.com PLUSEMU_WS_URL=wss://example.com/ws PLUSEMU_HOTEL_NAME=Example PLUSEMU_ADMIN_USER=admin PLUSEMU_ADMIN_EMAIL=admin@example.com PLUSEMU_YES=1; }
(server_answers; ask_questions)
[ "$(state BACKEND)" = rust ]
rm "$STATE_FILE"
: > "$TEST_DIR/terminal"
(server_answers; PLUSEMU_BACKEND=rust ask_questions)
[ "$(state BACKEND)" = rust ]
expect_terminal 'Atom Nuxt'
# Housekeeping cannot switch the Nuxt theme.
expect_terminal 'Website themes'
expect_no_terminal 'switch later in Housekeeping'
expect_terminal 'plusemu-update --website-theme'
# A rerun keeps the Rust website without being told again, and never goes back to PHP.
(server_answers; ask_questions)
[ "$(state BACKEND)" = rust ]
before=$(sha256sum "$STATE_FILE")
(server_answers; PLUSEMU_BACKEND=php fails ask_questions)
[ "$(sha256sum "$STATE_FILE")" = "$before" ]
rm "$STATE_FILE"
(server_answers; BACKEND_OPTION=rust ask_questions)
[ "$(state BACKEND)" = rust ]
rm "$STATE_FILE"
(server_answers; PLUSEMU_BACKEND=go fails ask_questions)
[ ! -e "$STATE_FILE" ]
# A PHP hotel, also one saved before this choice existed, switches only through plusemu-update --rust.
(server_answers; ask_questions)
sed -i '/^BACKEND=/d' "$STATE_FILE"
before=$(sha256sum "$STATE_FILE")
: > "$TEST_DIR/terminal"
(server_answers; PLUSEMU_BACKEND=rust fails ask_questions)
expect_terminal 'plusemu-update --rust'
[ "$(sha256sum "$STATE_FILE")" = "$before" ]
# The releases are built for x86_64 only, which is known before the theme question.
rm "$STATE_FILE"
: > "$TEST_DIR/terminal"
(server_answers; ARCH=arm64 PLUSEMU_BACKEND=rust fails ask_questions)
expect_no_terminal 'Website themes'
# A new install asks which website to use when no option chose it. Without an answer it is Rust, and PHP on arm64.
answer=$TEST_DIR/answer
chosen() { (TTY=$answer; select_backend "$@" > /dev/null; printf '%s' "$BACKEND"); }
printf '2\n' > "$answer"
: > "$TEST_DIR/terminal"
[ "$(chosen)" = rust ]
expect_terminal '1) PHP'
expect_terminal '2) Rust'
printf '1\n' > "$answer"
[ "$(chosen)" = php ]
: > "$answer"
[ "$(chosen)" = rust ]
[ "$(PLUSEMU_YES=1 chosen)" = rust ]
[ "$(ARCH=arm64 PLUSEMU_YES=1 chosen)" = php ]
# The options still choose without a question.
printf '2\n' > "$answer"
: > "$TEST_DIR/terminal"
[ "$(PLUSEMU_BACKEND=php chosen)" = php ]
[ "$(BACKEND_OPTION=rust chosen)" = rust ]
# A saved hotel and a server that is not x86_64 are never asked.
[ "$(chosen php)" = php ]
[ "$(ARCH=arm64 chosen)" = php ]
expect_no_terminal '2) Rust'

# ---------------------------------------------------------------- the atom-rust settings

cms=$HOTEL_ROOT/cms
mkdir -p "$cms/public/build/dusk" "$cms/public/build-housekeeping" "$cms/node_modules/vite" "$cms/resources/themes/dusk" "$cms/storage" "$cms/bootstrap/cache"
printf '{"scripts": {"build:dusk": "vite", "build:housekeeping": "vite"}}\n' > "$cms/package.json"
printf 'APP_URL=http://example.test\n' > "$cms/.env.example"
secret=$(printf 'a%.0s' {1..64})
printf 'APP_KEY="base64:Ab+/cde="\nAVATAR_IMAGER_SECRET="%s"\nAIR_CLIENT_ENABLED="true"\n' "$secret" > "$cms/.env"
DOMAIN=example.com WS_URL=wss://example.com/ws HOTEL_NAME='Example Hotel' DB_PASSWORD='p@ss/w:rd%' LOCAL=no HOTEL_LANGUAGE=de
rust_dir=$TEST_DIR/rust-settings
mkdir -p "$rust_dir"
cp "$TEST_DIR/build/rust-v1.0.0/.env.example" "$rust_dir/"
atom_rust_env "$rust_dir"
env=$rust_dir/.env
expect_env "$env" 'APP_NAME="Example Hotel"'
expect_env "$env" 'APP_ENV="production"'
expect_env "$env" 'APP_DEBUG="false"'
expect_env "$env" 'APP_URL="https://example.com"'
# Two-factor secrets are encrypted with the website's key, so both apps use the same one.
expect_env "$env" 'APP_KEY="base64:Ab+/cde="'
expect_env "$env" 'APP_LOCALE="de"'
# An update keeps the language the owner gave the website.
sed -i 's/^APP_LOCALE=.*/APP_LOCALE="fr"/' "$env"
atom_rust_env "$rust_dir"
expect_env "$env" 'APP_LOCALE="fr"'
# A new atom-rust takes over the language of Atom CMS.
rm "$env"
echo 'APP_LOCALE="nl"' >> "$cms/.env"
atom_rust_env "$rust_dir"
expect_env "$env" 'APP_LOCALE="nl"'
sed -i '/^APP_LOCALE=/d' "$cms/.env"
rm "$env"
atom_rust_env "$rust_dir"
expect_env "$env" 'APP_LOCALE="de"'
expect_env "$env" 'DATABASE_URL="mariadb://hotel:p%40ss%2Fw%3Ard%25@127.0.0.1:3306/plus"'
expect_env "$env" 'DB_CONNECTION="mariadb"'
expect_env "$env" 'SERVER_HOST="127.0.0.1"'
expect_env "$env" 'SERVER_PORT="8100"'
expect_env "$env" 'SESSION_DRIVER="redis"'
expect_env "$env" 'CACHE_STORE="redis"'
expect_env "$env" 'REDIS_URL="redis://127.0.0.1:6379"'
expect_env "$env" 'REDIS_DB="0"'
expect_env "$env" 'REDIS_CACHE_DB="1"'
expect_env "$env" 'SESSION_SECURE_COOKIE="true"'
expect_env "$env" 'TRUSTED_PROXIES="127.0.0.1"'
expect_env "$env" 'ATOM_FRONTEND_URL="https://example.com"'
expect_env "$env" 'ATOM_CORS_ORIGINS="https://example.com"'
expect_env "$env" 'NITRO_CLIENT_PATH="https://example.com/client"'
expect_env "$env" 'RCON_HOST="127.0.0.1"'
expect_env "$env" 'RCON_PORT="30001"'
expect_env "$env" 'AIR_CLIENT_ENABLED="true"'
expect_env "$env" "AVATAR_IMAGER_SECRET=\"$secret\""
expect_env "$env" 'AVATAR_IMAGER_URL="/avatars"'
expect_env "$env" "GENERATED_LOGO_PATH=\"$cms/public/assets/images/generated-logos\""
expect_env "$env" 'LOG_LEVEL="warning"'
expect_env "$env" 'EXAMPLE_ONLY=kept'
[ "$(grep -c '^SESSION_DRIVER=' "$env")" = 1 ]
[ "$(stat -c %a "$env")" = 640 ]
expect_call "chown root:www-data $env"
[ -d "$rust_dir/storage/framework/sessions" ]
expect_call "chown -R www-data:www-data $rust_dir/storage"
expect_call "chown www-data:www-data $cms/public/assets/images/generated-logos"
# A setting the owner added stays; the hotel's settings are written again.
printf 'MAIL_MAILER="smtp"\n' >> "$env"
LOCAL=yes DOMAIN=localhost atom_rust_env "$rust_dir"
expect_env "$env" 'MAIL_MAILER="smtp"'
expect_env "$env" 'APP_URL="http://localhost"'
expect_env "$env" 'SESSION_SECURE_COOKIE="false"'
DB_PASSWORD=databasesecret

# ---------------------------------------------------------------- Atom CMS for housekeeping only

: > "$CALLS"
BACKEND=rust SITE_URL=https://example.com ADMIN_USER=admin
install_cms
expect_env "$cms/.env" 'ATOM_MODE="headless"'
expect_env "$cms/.env" 'ATOM_FRONTEND_URL="https://example.com"'
expect_env "$cms/.env" 'ATOM_CORS_ORIGINS="https://example.com"'
# Housekeeping has its own session cookie, so signing in there keeps the website session.
expect_env "$cms/.env" 'SESSION_COOKIE="atom_housekeeping_session"'
expect_call 'npm run build:housekeeping'
expect_no_call 'npm run build:(dusk|atom|official)'
expect_call 'php artisan optimize'
[ ! -e "$cms/public/build" ] && [ ! -e "$cms/node_modules" ] && [ -d "$cms/public/build-housekeeping" ]
# Atom CMS keeps its scheduler: atom-rust's scheduled tasks are the same ones.
grep -qF 'artisan schedule:run' "$CMS_CRON"
# The cached views belong to the website's user.
: > "$CALLS"
optimize_cms
expect_call 'chown -R www-data:www-data storage bootstrap/cache'
# A PHP hotel builds its website theme and stays in full mode.
sed -i '/^ATOM_/d' "$cms/.env"
mkdir -p "$cms/public/build/dusk"
sql() {
    printf 'sql %s\n' "$*" >> "$CALLS"
    if [[ $* == *"'theme'"* ]]; then echo dusk; elif [[ " $* " == *' -e '* || " $* " == *' -N '* ]]; then echo 1; else cat > /dev/null; fi
}
: > "$CALLS"
BACKEND=php install_cms
expect_call 'npm run build:dusk'
if grep -q '^ATOM_MODE=' "$cms/.env"; then echo 'a PHP hotel went headless'; exit 1; fi
[ -d "$cms/public/build/dusk" ]
# A rerun keeps the language the owner gave the website. A new website gets the hotel's.
cp "$cms/.env" "$TEST_DIR/website-settings"
set_env "$cms/.env" APP_LOCALE it
HOTEL_LANGUAGE=de BACKEND=php install_cms
expect_env "$cms/.env" 'APP_LOCALE="it"'
mv "$cms/.env" "$cms/.env.example"
HOTEL_LANGUAGE=de BACKEND=php install_cms
expect_env "$cms/.env" 'APP_LOCALE="de"'
mv "$TEST_DIR/website-settings" "$cms/.env"

# ---------------------------------------------------------------- the web server

GUIDE_TOKEN=guidetoken12
run_web() { derive_settings; configure_web; }
BACKEND=rust
: > "$CALLS"
run_web
upstreams=$NGINX_DIR/conf.d/plusemu-atom.conf
grep -qx '    server 127.0.0.1:8100;' "$upstreams" && grep -qx '    server 127.0.0.1:3100;' "$upstreams"
grep -qx 'upstream atom_rust {' "$upstreams" && grep -qx 'upstream atom_nuxt {' "$upstreams"
[ "$(grep -c '    keepalive ' "$upstreams")" = 2 ]
website=$(site_line '    # The website: Atom Nuxt pages, the atom-rust API, and Atom CMS for housekeeping only.')
[ -n "$website" ]
# Every hotel route stays, in front of the website.
for line in '    location /client/ {' '    location = /api/gamedata/furnidata { proxy_pass http://127.0.0.1:8080; }' \
    '    location = /api/badges/leaderboard { proxy_pass http://127.0.0.1:8080; }' '    location /camera/ { return 404; }' \
    '    location /avatars/ {' '    location /hotel-files/ {' '    location = /ws {'; do
    n=$(site_line "$line")
    [ -n "$n" ] && [ "$n" -lt "$website" ] || { echo "the hotel route is missing or after the website: $line"; exit 1; }
done
# Static files of Atom CMS, as today.
for path in storage build-housekeeping css/filament js/filament fonts/filament vendor; do
    expect_site "    location /$path/ { limit_conn plusemu_conn 50; try_files \$uri =404; }"
done
# Atom Nuxt's own images are under /assets/ too.
expect_site "    location /assets/ { limit_conn plusemu_conn 50; try_files \$uri @nuxt_assets; }"
expect_site "    location @nuxt_assets { root $HOTEL_ROOT/atom-nuxt/.output/public; try_files \$uri =404; }"
# Housekeeping and Livewire go to PHP.
expect_site '    location /housekeeping {'
expect_site '    location ~ ^/livewire(-[a-z0-9]+)?/ {'
expect_site '    location = /index.php {'
expect_site '        internal;'
expect_site '        fastcgi_param HTTPS on;'
expect_no_site '^    location ~ \\\.php'
# The API and the installer go to atom-rust; the emulator's own /api/ paths above stay first.
expect_site '    location /api/ {'
expect_site '    location ~ ^/install(/|$) {'
[ "$(grep -c '        proxy_pass http://atom_rust;' "$SITE")" = 2 ]
# Nuxt: hashed bundles from disk for a year, other files from disk when they exist, and pages from Nuxt.
expect_site '    location /_nuxt/ {'
expect_site "        alias $HOTEL_ROOT/atom-nuxt/.output/public/_nuxt/;"
expect_site '        add_header Cache-Control "public, max-age=31536000, immutable";'
expect_site '    location / {'
expect_site "        root $HOTEL_ROOT/atom-nuxt/.output/public;"
expect_site '        try_files $uri @nuxt;'
expect_site '    location @nuxt {'
expect_site '        proxy_pass http://atom_nuxt;'
# The sign-in forms keep their limits.
expect_site '    location ~ ^/(login|register|forgot-password|reset-password/[^/]+|two-factor-challenge)$ {'
expect_site '        limit_req zone=plusemu_login burst=5 nodelay;'
expect_site '        proxy_set_header Host $host;'
expect_site '        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;'
expect_site '        proxy_set_header X-Forwarded-Proto https;'
expect_site '        proxy_set_header Connection "";'
expect_site '    location ~ /\.(?!well-known) { deny all; }'
cp "$SITE" "$TEST_DIR/rust-site"

# The switch writes the same site a new Rust install gets, on a server and on a PC.
BACKEND=php
run_web
cp "$SITE" "$TEST_DIR/php-site"
: > "$CALLS"
use_rust_website
same_site "$TEST_DIR/rust-site"
expect_call 'nginx -t'
expect_call 'systemctl reload nginx'
# A second run changes nothing.
use_rust_website
same_site "$TEST_DIR/rust-site"
(
    LOCAL=yes DOMAIN=localhost WS_URL=ws://localhost/ws
    BACKEND=rust run_web
    cp "$SITE" "$TEST_DIR/rust-local-site"
    grep -qxF '        proxy_set_header X-Forwarded-Proto http;' "$SITE"
    grep -qxF '        fastcgi_param HTTPS off;' "$SITE"
    if grep -q 'limit_req\|limit_conn' "$SITE"; then echo 'per-visitor limits on a PC'; exit 1; fi
    BACKEND=php run_web
    use_rust_website
    same_site "$TEST_DIR/rust-local-site"
)
# A site from the first installers has no sign-in block: its website part starts at "location / {".
printf '%s\n' 'server {' '    location /hotel-files/ {' '        expires 7d;' '    }' '' '    location / {' '        try_files $uri $uri/ /index.php?$query_string;' '    }' '' \
    '    location ~ \.php$ {' '        fastcgi_pass unix:/run/php/php8.5-fpm.sock;' '    }' '' '    location ~ /\.(?!well-known) { deny all; }' '}' > "$SITE"
use_rust_website
expect_site '    location /hotel-files/ {'
expect_site '    location @nuxt {'
expect_no_site '^    location ~ \\\.php'
[ "$(grep -c '^    location / {' "$SITE")" = 1 ]
# A site changed by hand, or one nginx refuses, stays as it was, without the upstreams.
printf '%s\n' 'server {' '    location / { proxy_pass http://127.0.0.1:9000; }' '}' > "$SITE"
cp "$SITE" "$TEST_DIR/site-before"
rm "$upstreams"
status=0
use_rust_website || status=$?
[ "$status" = 3 ]
cmp "$SITE" "$TEST_DIR/site-before"
[ ! -e "$upstreams" ]
cp "$TEST_DIR/php-site" "$SITE"
NGINX_TEST=failed
fails use_rust_website
same_site "$TEST_DIR/php-site"
[ ! -e "$upstreams" ]
NGINX_TEST=ok

# ---------------------------------------------------------------- the services

: > "$CALLS"
start_atom_services
rust_unit=$UNIT_DIR/atom-rust.service nuxt_unit=$UNIT_DIR/atom-nuxt.service
grep -qx "ExecStart=$HOTEL_ROOT/atom-rust/atom-rust" "$rust_unit"
grep -qx "WorkingDirectory=$HOTEL_ROOT/atom-rust" "$rust_unit"
grep -qx 'User=www-data' "$rust_unit" && grep -qx 'Restart=always' "$rust_unit"
grep -q '^After=.*mariadb.service' "$rust_unit"
grep -q '^After=.*redis-server.service' "$rust_unit" && grep -q '^Wants=.*redis-server.service' "$rust_unit"
grep -qx "ExecStart=$(command -v node) .output/server/index.mjs" "$nuxt_unit"
grep -qx "WorkingDirectory=$HOTEL_ROOT/atom-nuxt" "$nuxt_unit"
grep -qx 'User=www-data' "$nuxt_unit" && grep -qx 'Restart=always' "$nuxt_unit"
grep -q '^After=.*atom-rust.service' "$nuxt_unit"
grep -qx 'Environment=HOST=127.0.0.1 PORT=3100 NUXT_BACKEND_URL=http://127.0.0.1:8100 NODE_ENV=production' "$nuxt_unit"
expect_call 'systemctl enable atom-rust atom-nuxt'
expect_call 'systemctl restart atom-rust atom-nuxt'

# ---------------------------------------------------------------- a new install

mkdir -p "$cms/node_modules"
: > "$CALLS"
BACKEND=rust HOTEL_THEME=official ATOM_RUST='' ATOM_NUXT='' EMULATOR_VERSION=v1 CLIENT_VERSION=c1 ASSETS_VERSION=pack
: > "$TEST_DIR/terminal"
SUDO_USER=owner install_rust_website
[ -x "$HOTEL_ROOT/atom-rust/atom-rust" ] && [ -f "$HOTEL_ROOT/atom-rust/public/install/index.html" ]
expect_env "$HOTEL_ROOT/atom-rust/.env" 'SESSION_DRIVER="redis"'
# Redis keeps the website's sessions and cache.
expect_call 'apt-get install -o DPkg::Lock::Timeout=300 -y redis-server'
expect_call 'systemctl enable --now redis-server'
[ "$(cat "$HOTEL_ROOT/atom-nuxt/.output/server/index.mjs")" = 'nuxt v1.0.0 official' ]
grep -qx "ATOM_RUST='v1.0.0'" "$VERSIONS_FILE" && grep -qx "ATOM_NUXT='v1.0.0'" "$VERSIONS_FILE"
expect_call "runuser -u www-data -- env -C $HOTEL_ROOT/atom-rust ./atom-rust migrate --force"
expect_call 'systemctl restart atom-rust atom-nuxt'
[ ! -e "$HOTEL_ROOT/atom-rust.new" ] && [ ! -e "$HOTEL_ROOT/atom-nuxt.new" ]
# The owner gets the source code of both, at the installed releases, to change it.
expect_call "git clone -q --branch v1.0.0 https://github.com/atom-projects/atom-rust.git $HOTEL_ROOT/source/atom-rust.new"
expect_call "git clone -q --branch v1.0.0 https://github.com/atom-projects/atom-nuxt.git $HOTEL_ROOT/source/atom-nuxt.new"
[ -d "$HOTEL_ROOT/source/atom-rust/.git" ] && [ -d "$HOTEL_ROOT/source/atom-nuxt/.git" ]
[ ! -e "$HOTEL_ROOT/source/atom-rust.new" ]
expect_call "chown -R owner: $HOTEL_ROOT/source/atom-rust"
expect_call "chown -R owner: $HOTEL_ROOT/source/atom-nuxt"
expect_terminal "$HOTEL_ROOT/source"
printf 'my change\n' > "$HOTEL_ROOT/source/atom-rust/mine"
# A rerun keeps the installed releases and their settings, and writes the hotel's settings again.
printf 'MAIL_MAILER="smtp"\n' >> "$HOTEL_ROOT/atom-rust/.env"
mv "$RELEASES" "$TEST_DIR/releases-away"
: > "$CALLS"
REDIS_UNIT=yes install_rust_website
mv "$TEST_DIR/releases-away" "$RELEASES"
# A server that has Redis keeps it.
expect_no_call '^apt-get'
expect_call 'systemctl enable --now redis-server'
expect_env "$HOTEL_ROOT/atom-rust/.env" 'MAIL_MAILER="smtp"'
expect_call 'migrate --force'
expect_call 'systemctl restart atom-rust atom-nuxt'
# The owner's source code stays as it is.
[ -f "$HOTEL_ROOT/source/atom-rust/mine" ]
expect_no_call '^git |^chown .*/source'
# Without the source code the hotel still works; the owner gets the command to download it.
rm -rf "$HOTEL_ROOT/source"
: > "$TEST_DIR/terminal"
GIT_CLONE=failed install_rust_website
[ ! -e "$HOTEL_ROOT/source/atom-rust" ] && [ ! -e "$HOTEL_ROOT/source/atom-rust.new" ]
expect_terminal 'git clone --branch v1.0.0 https://github.com/atom-projects/atom-rust.git'

# ---------------------------------------------------------------- the guide, the summary, the health check and the backup

derive_settings
CLOUDFLARE_SETUP='' ADMIN_PASSWORD='InitialAlpha123!' GUIDE_MODE=simple
render_guide
guide=$HOTEL_ROOT/setup-guide/index.html
if grep -F '{{' "$guide"; then echo 'the guide has an empty placeholder'; exit 1; fi
grep -qF "sudo systemctl start mariadb nginx php$PHP-fpm plusemu redis-server atom-rust atom-nuxt" "$guide"
(
    LOCAL=yes
    render_guide
    if grep -F '{{' "$guide"; then echo 'the local guide has an empty placeholder'; exit 1; fi
    grep -qF 'atom-rust atom-nuxt' "$guide"
)
(
    BACKEND=php
    render_guide
    grep -qF "sudo systemctl start mariadb nginx php$PHP-fpm plusemu" "$guide"
    if grep -qF 'atom-rust' "$guide"; then echo 'a PHP hotel guide names atom-rust'; exit 1; fi
)
: > "$TEST_DIR/terminal"
finish
expect_terminal 'atom-rust atom-nuxt'

# The health check looks at the two services only on a Rust hotel.
(
    for entry in "${HEALTH_CHECKS[@]}"; do
        eval "health_${entry%%|*}() { echo 'health_${entry%%|*}' >> \"\$CALLS\"; }"
    done
    printf "BACKEND='rust'\nLOCAL='no'\n" > "$TEST_DIR/health.env"
    STATE_FILE=$TEST_DIR/health.env
    : > "$CALLS"
    health_check > /dev/null
    expect_call 'health_atom_rust'
    expect_call 'health_atom_nuxt'
    expect_call 'health_redis'
    # A Rust website from an older installer keeps its sessions in files and has no Redis to check.
    sed -i 's/^SESSION_DRIVER=.*/SESSION_DRIVER="file"/' "$HOTEL_ROOT/atom-rust/.env"
    : > "$CALLS"
    health_check > /dev/null
    expect_call 'health_atom_rust'
    expect_no_call 'health_redis'
    sed -i 's/^SESSION_DRIVER=.*/SESSION_DRIVER="redis"/' "$HOTEL_ROOT/atom-rust/.env"
    printf "BACKEND='php'\nLOCAL='no'\n" > "$TEST_DIR/health.env"
    : > "$CALLS"
    health_check > /dev/null
    expect_no_call 'health_atom_'
)
touch "$TEST_DIR/stopped/atom-nuxt" "$TEST_DIR/stopped/redis-server"
health_atom_rust
fails health_atom_nuxt
fails health_redis
rm "$TEST_DIR/stopped/"*

# The nightly backup holds atom-rust's settings.
(
    mariadb() { echo 0; }
    mkdir -p "$HOTEL_ROOT/emulator/Config"
    nightly_backup > /dev/null
    backup=$(find "$NIGHTLY_ROOT" -mindepth 1 -maxdepth 1 -type d | head -n 1)
    tar -tzf "$backup/hotel.tar.gz" | grep -qx 'atom-rust/.env'
)

# A PC needs the two ports free; the hotel's own programs may hold them.
(
    mkdir -p "$TEST_DIR/ports"
    port_listener() { if [ -f "$TEST_DIR/ports/$1" ]; then cat "$TEST_DIR/ports/$1"; fi; }
    readlink() {
        case $1 in
            /proc/71/exe) printf '%s/atom-rust/atom-rust' "$HOTEL_ROOT" ;;
            /proc/72/cwd) printf '%s/atom-nuxt' "$HOTEL_ROOT" ;;
            *) command readlink "$@" ;;
        esac
    }
    echo 'node 99' > "$TEST_DIR/ports/3100"
    : > "$TEST_DIR/terminal"
    BACKEND=rust fails check_local_ports
    expect_terminal 'port 3100'
    BACKEND=php check_local_ports
    echo 'java 98' > "$TEST_DIR/ports/8100"
    rm "$TEST_DIR/ports/3100"
    BACKEND=rust fails check_local_ports
    echo 'atom-rust 71' > "$TEST_DIR/ports/8100"
    echo 'node 72' > "$TEST_DIR/ports/3100"
    BACKEND=rust check_local_ports
)

# ---------------------------------------------------------------- switching an installed PHP hotel

rm -rf "$HOTEL_ROOT" "$BACKUP_ROOT" "$UNIT_DIR" "$STATE_FILE"
mkdir -p "$HOTEL_ROOT/emulator" "$HOTEL_ROOT/client" "$UNIT_DIR" "$cms/public/assets/images" "$cms/public/build/dusk" "$cms/public/build-housekeeping" "$cms/node_modules/vite" "$cms/bootstrap/cache" "$cms/storage/framework"
printf 'emulator\n' > "$HOTEL_ROOT/emulator/Plus Emulator"
chmod 755 "$HOTEL_ROOT/emulator/Plus Emulator"
printf 'client\n' > "$HOTEL_ROOT/client/index.html"
printf 'APP_KEY="base64:Ab+/cde="\nATOM_MODE="full"\n' > "$cms/.env"
cat > "$STATE_FILE" <<'EOF'
DOMAIN='example.com'
WS_URL='wss://example.com/ws'
HOTEL_NAME='Example'
ADMIN_USER='admin'
ADMIN_EMAIL='admin@example.com'
ADMIN_PASSWORD='OriginalAlpha123!'
DB_PASSWORD='database-secret'
EOF
pack=$RELEASES/plus-emulator/plusemu-installer/releases/download/hotel-files
mkdir -p "$pack"
printf '%s  hotel-files.tar.gz\n' "$(printf '1%.0s' {1..64})" > "$pack/SHA256SUMS"
printf "EMULATOR_VERSION='v1'\nCLIENT_VERSION='c1'\nASSETS_VERSION='111111111111'\nATOM_RUST=''\nATOM_NUXT=''\n" > "$VERSIONS_FILE"
(. "$STATE_FILE"; BACKEND=php LOCAL=no; derive_settings; configure_web)
cp "$SITE" "$TEST_DIR/php-site"
cp -a "$HOTEL_ROOT" "$TEST_DIR/php-hotel"
cp "$VERSIONS_FILE" "$TEST_DIR/php-versions"
# The state file is from an installer before the setup guide modes.
unset GUIDE_TOKEN GUIDE_MODE
# ---------------------------------------------------------------- the website theme of a PHP hotel

cp "$STATE_FILE" "$TEST_DIR/php-state"
theme_change() { grep -qF "UPDATE website_settings SET value = '$1' WHERE \`key\` = 'theme'" "$CALLS"; }
for theme in atom dusk official; do
    mkdir -p "$cms/resources/themes/$theme"
    printf 'laravel({ buildDirectory: "build/%s" })\n' "$theme" > "$cms/resources/themes/$theme/vite.config.js"
done
mkdir -p "$cms/public/build/official"
touch "$cms/public/build/official/manifest.json"
# A theme that is already built only needs the setting.
: > "$CALLS"
run_update --website-theme official --yes
theme_change official
expect_call 'php artisan optimize:clear'
expect_no_call '^npm |^systemctl |^dump'
[ "$(state HOTEL_THEME)" = official ]
# The other themes are built first. The packages can be missing after a rollback, or incomplete after a killed run.
[ -d "$cms/node_modules" ] && [ ! -e "$cms/node_modules/.package-lock.json" ]
: > "$CALLS"
run_update --website-theme atom --yes
[ "$(call_line '^npm ci')" -lt "$(call_line '^npm run build:atom$')" ]
[ "$(call_line '^npm run build:atom$')" -lt "$(call_line 'UPDATE website_settings')" ]
# Complete packages are not installed again.
touch "$cms/node_modules/.package-lock.json"
: > "$CALLS"
run_update --website-theme dusk --yes
expect_call 'npm run build:dusk'
expect_no_call '^npm ci'
run_update --website-theme atom --yes
# A theme that does not build changes nothing.
npm_code=$(declare -f npm)
npm() { return 1; }
: > "$CALLS"
fails_update --website-theme dusk --yes
eval "$npm_code"
# An older Atom CMS builds every theme over the one that visitors see, or lacks the theme. It stays as it is.
printf 'laravel({})\n' > "$cms/resources/themes/dusk/vite.config.js"
rm -r "$cms/public/build/official" "$cms/resources/themes/official"
for theme in dusk official; do
    : > "$TEST_DIR/terminal"
    fails_update --website-theme "$theme" --yes
    expect_terminal '--update-cms'
done
expect_no_call 'UPDATE website_settings|^npm '
[ "$(state HOTEL_THEME)" = atom ]
rm -rf "$HOTEL_ROOT"
cp -a "$TEST_DIR/php-hotel" "$HOTEL_ROOT"
cp "$TEST_DIR/php-state" "$STATE_FILE"
rm -f "$BACKUP_COMMAND" "$UPDATE_COMMAND"

mkdir -p "$(dirname "$BACKUP_COMMAND")"
printf 'old backup command\n' > "$BACKUP_COMMAND"

# A failed database update brings the PHP website back, database included.
MIGRATE=failed
: > "$CALLS"
fails_update --rust --yes
diff -r -x generated-logos "$TEST_DIR/php-hotel" "$HOTEL_ROOT"
cmp "$SITE" "$TEST_DIR/php-site"
cmp "$VERSIONS_FILE" "$TEST_DIR/php-versions"
[ "$(state BACKEND)" != rust ]
expect_call 'DROP DATABASE'
MIGRATE=ok
# When nginx refuses the new site, the services stop again and the PHP website comes back.
NGINX_TEST=failed
: > "$CALLS"
fails_update --rust --yes
diff -r -x generated-logos "$TEST_DIR/php-hotel" "$HOTEL_ROOT"
same_site "$TEST_DIR/php-site"
grep -qx 'systemctl stop atom-rust' "$CALLS" && grep -qx 'systemctl stop atom-nuxt' "$CALLS"
expect_call 'systemctl disable --now atom-rust atom-nuxt'
# Everything that writes to the hotel database stops before the backup, and starts again.
[ "$(call_line 'npm run build:housekeeping')" -lt "$(call_line 'systemctl stop plusemu')" ]
[ "$(call_line 'systemctl stop plusemu')" -lt "$(call_line '^dump')" ]
[ "$(call_line 'DROP DATABASE')" -lt "$(call_line 'systemctl start plusemu')" ]
# The restored settings are cached again only when the switch had changed them.
expect_call 'php artisan optimize'
NGINX_TEST=ok
# After a kill, the settings name the website that the hotel then has.
killed_switch() { # killed_switch <function>: the switch is killed when it gets there
    set +e
    (eval "$1() { kill -KILL \"\$BASHPID\"; }"; run_update --rust --yes)
    local status=$?
    set -e
    [ "$status" = 137 ]
}
cp "$STATE_FILE" "$TEST_DIR/php-state"
for moment in save_state save_versions; do
    killed_switch "$moment"
    if (run_update --yes); then exit 1; fi
    run_update --yes --rollback
    [ "$(state BACKEND)" != rust ]
    diff -r -x generated-logos -x hotel-files "$TEST_DIR/php-hotel" "$HOTEL_ROOT"
    same_site "$TEST_DIR/php-site"
done
cp -a "$HOTEL_ROOT" "$TEST_DIR/before-switch"
killed_switch resume_hotel
run_update --yes
[ "$(state BACKEND)" = rust ]
grep -qx "ATOM_RUST='v1.0.0'" "$VERSIONS_FILE"
[ -z "$(stopped_services)" ] && [ -z "$(disabled_services)" ]
rm -rf "$HOTEL_ROOT" && mv "$TEST_DIR/before-switch" "$HOTEL_ROOT"
cp "$TEST_DIR/php-state" "$STATE_FILE"
cp "$TEST_DIR/php-versions" "$VERSIONS_FILE"
cp "$TEST_DIR/php-site" "$SITE"
rm -f "$UNIT_DIR"/atom-*.service

# The switch.
: > "$CALLS"
: > "$TEST_DIR/terminal"
rm -rf "$HOTEL_ROOT/source"
run_update --rust --yes
[ "$(state BACKEND)" = rust ]
[ -d "$HOTEL_ROOT/source/atom-rust/.git" ] && [ -d "$HOTEL_ROOT/source/atom-nuxt/.git" ]
grep -qx "ATOM_RUST='v1.0.0'" "$VERSIONS_FILE" && grep -qx "ATOM_NUXT='v1.0.0'" "$VERSIONS_FILE"
grep -qx "EMULATOR_VERSION='v1'" "$VERSIONS_FILE"
[ -x "$HOTEL_ROOT/atom-rust/atom-rust" ]
expect_env "$HOTEL_ROOT/atom-rust/.env" 'APP_KEY="base64:Ab+/cde="'
expect_env "$HOTEL_ROOT/atom-rust/.env" 'DATABASE_URL="mariadb://hotel:database-secret@127.0.0.1:3306/plus"'
[ "$(cat "$HOTEL_ROOT/atom-nuxt/.output/server/index.mjs")" = 'nuxt v1.0.0 dusk' ]
expect_env "$cms/.env" 'ATOM_MODE="headless"'
expect_env "$cms/.env" 'ATOM_FRONTEND_URL="https://example.com"'
expect_call 'npm run build:housekeeping'
expect_no_call 'npm ci'
[ ! -e "$cms/public/build" ] && [ ! -e "$cms/node_modules" ] && [ -d "$cms/public/build-housekeeping" ]
expect_call 'migrate --force'
expect_call 'systemctl restart atom-rust atom-nuxt'
[ "$(call_line 'systemctl reload nginx')" -lt "$(call_line 'systemctl start plusemu')" ]
[ -z "$(ls -A "$cms/storage/framework")" ]
expect_site '    location @nuxt {'
for line in '    location /client/ {' '    location /hotel-files/ {' '    location = /ws {' '    location /avatars/ {'; do expect_site "$line"; done
grep -q 'health_atom_rust' "$HEALTH_COMMAND"
grep -qF 'atom-rust/.env' "$BACKUP_COMMAND"
grep -qF 'atom-rust atom-nuxt' "$HOTEL_ROOT/setup-guide/index.html"
expect_terminal 'https://example.com/housekeeping'
expect_terminal 'atom-rust atom-nuxt'
expect_call run_health_check
# A second --rust has nothing to do.
: > "$TEST_DIR/terminal"
run_update --rust --yes
expect_terminal 'already'

# A rollback cannot take the website back to PHP.
: > "$TEST_DIR/terminal"
cp -a "$HOTEL_ROOT" "$TEST_DIR/rust-hotel"
fails_update --rollback --yes
expect_terminal 'PHP'
diff -r "$TEST_DIR/rust-hotel" "$HOTEL_ROOT"

# ---------------------------------------------------------------- updating a Rust hotel

mkdir -p "$HOTEL_ROOT/atom-rust/storage/framework/sessions"
printf 'session\n' > "$HOTEL_ROOT/atom-rust/storage/framework/sessions/abc"
printf 'MAIL_MAILER="smtp"\n' >> "$HOTEL_ROOT/atom-rust/.env"
make_rust_release v2.0.0
make_nuxt_release v2.0.0
LATEST_RUST=v2.0.0 LATEST_NUXT=v2.0.0
: > "$TEST_DIR/terminal"
run_update --check
expect_terminal 'v1.0.0 -> '
expect_terminal 'v2.0.0'
[ "$(cat "$HOTEL_ROOT/atom-nuxt/.output/server/index.mjs")" = 'nuxt v1.0.0 dusk' ]
# A failed database update brings the previous releases back.
cp -a "$HOTEL_ROOT" "$TEST_DIR/rust-v1"
MIGRATE=failed
: > "$CALLS"
fails_update --yes
diff -r "$TEST_DIR/rust-v1" "$HOTEL_ROOT"
grep -qx "ATOM_RUST='v1.0.0'" "$VERSIONS_FILE"
# The database goes back to the backup, so everything that writes to it stops first and starts after the restore.
for service in plusemu atom-rust atom-nuxt; do
    [ "$(call_line "systemctl stop $service")" -lt "$(call_line '^dump')" ]
    [ "$(call_line 'DROP DATABASE')" -lt "$(call_line "systemctl start $service")" ]
done
MIGRATE=ok
all_run() { [ -z "$(stopped_services)" ] && [ -z "$(disabled_services)" ] && [ ! -e "$TEST_DIR/etc/update-record" ] && ! website_checked; }
all_run
# The new website is checked, but visitors cannot use it while the database can still go back to the backup.
BROKEN_EMULATOR=yes
: > "$CALLS"
fails_update --yes
BROKEN_EMULATOR=''
diff -r "$TEST_DIR/rust-v1" "$HOTEL_ROOT"
[ "$(call_line 'DROP DATABASE')" -lt "$(call_line 'visitors can use the website')" ]
# The previous emulator did not start either, so the next run starts it.
expect_terminal 'plusemu'
LATEST_RUST=v1.0.0 LATEST_NUXT=v1.0.0 run_update --yes
all_run
# A website that does not start brings the previous one back.
port_answers_code=$(declare -f port_answers)
port_answers() { [ "$1" != 13100 ]; }
: > "$CALLS"
fails_update --yes
eval "$port_answers_code"
diff -r "$TEST_DIR/rust-v1" "$HOTEL_ROOT"
[ "$(call_line 'DROP DATABASE')" -lt "$(call_line 'visitors can use the website')" ]
all_run
: > "$CALLS"
rm -rf "$HOTEL_ROOT/source"
run_update --yes
all_run
grep -qx 'echo atom-rust v2.0.0' "$HOTEL_ROOT/atom-rust/atom-rust"
# A Rust hotel from before the source code gets it with its next update.
expect_call "git clone -q --branch v2.0.0 https://github.com/atom-projects/atom-rust.git $HOTEL_ROOT/source/atom-rust.new"
[ "$(cat "$HOTEL_ROOT/atom-nuxt/.output/server/index.mjs")" = 'nuxt v2.0.0 dusk' ]
expect_env "$HOTEL_ROOT/atom-rust/.env" 'MAIL_MAILER="smtp"'
[ -f "$HOTEL_ROOT/atom-rust/storage/framework/sessions/abc" ]
grep -qx "ATOM_RUST='v2.0.0'" "$VERSIONS_FILE" && grep -qx "ATOM_NUXT='v2.0.0'" "$VERSIONS_FILE"
# The programs stop before their folders are swapped.
grep -qx 'systemctl stop atom-rust' "$CALLS" && grep -qx 'systemctl stop atom-nuxt' "$CALLS"
expect_call 'systemctl restart atom-rust atom-nuxt'
for service in plusemu atom-rust atom-nuxt; do
    [ "$(call_line "systemctl stop $service")" -lt "$(call_line '^dump')" ]
    [ "$(call_line 'migrate --force')" -lt "$(call_line "systemctl start $service")" ]
done
[ -z "$(ls -A "$cms/storage/framework")" ]
# Now the newest backup has the Rust website, so a rollback works.
run_update --rollback --yes
grep -qx 'echo atom-rust v1.0.0' "$HOTEL_ROOT/atom-rust/atom-rust"
grep -qx "ATOM_RUST='v1.0.0'" "$VERSIONS_FILE"

# Atom Nuxt has no database of its own, so its update stops nothing else. A website that the owner stopped stays stopped.
run_update --yes
make_nuxt_release v3.0.0
LATEST_NUXT=v3.0.0
nuxt_version() { cat "$HOTEL_ROOT/atom-nuxt/.output/server/index.mjs"; }
touch "$TEST_DIR/stopped/atom-nuxt"
rm -rf "$TEST_DIR/disabled/"* && touch "$TEST_DIR/disabled/atom-nuxt"
: > "$CALLS"
run_update --yes
[ "$(nuxt_version)" = 'nuxt v3.0.0 dusk' ]
[ "$(stopped_services)" = atom-nuxt ] && [ "$(disabled_services)" = atom-nuxt ]
expect_no_call 'systemctl (start|restart|enable|disable)|plusemu|atom-rust$'
rm "$TEST_DIR/stopped/atom-nuxt" "$TEST_DIR/disabled/atom-nuxt"
# atom-rust can be stopped while Atom Nuxt runs.
make_nuxt_release v4.0.0
LATEST_NUXT=v4.0.0
touch "$TEST_DIR/stopped/atom-rust"
: > "$CALLS"
run_update --yes
[ "$(nuxt_version)" = 'nuxt v4.0.0 dusk' ]
[ "$(stopped_services)" = atom-rust ]
expect_no_call 'systemctl .*(atom-rust|plusemu)$'
# Its backup has only Atom Nuxt, so a rollback changes and stops nothing else.
: > "$CALLS"
run_update --rollback --yes
[ "$(nuxt_version)" = 'nuxt v3.0.0 dusk' ] && grep -qx "ATOM_NUXT='v3.0.0'" "$VERSIONS_FILE"
[ "$(stopped_services)" = atom-rust ]
expect_no_call 'systemctl .*(atom-rust|plusemu)$|DROP DATABASE|^dump'
run_update --yes
[ "$(nuxt_version)" = 'nuxt v4.0.0 dusk' ]
rm "$TEST_DIR/stopped/atom-rust"
# When the new Atom Nuxt does not start, only that folder goes back.
make_nuxt_release v5.0.0
LATEST_NUXT=v5.0.0
port_answers() { [ "$1" != 3100 ] || [ "$(nuxt_version)" != 'nuxt v5.0.0 dusk' ]; }
printf 'saved meanwhile\n' > "$HOTEL_ROOT/emulator/plugin-data"
: > "$CALLS"
fails_update --yes
[ "$(nuxt_version)" = 'nuxt v4.0.0 dusk' ]
[ "$(cat "$HOTEL_ROOT/emulator/plugin-data")" = 'saved meanwhile' ]
expect_no_call 'DROP DATABASE|systemctl .*(atom-rust|plusemu)$'
all_run
# It stays stopped after a failed update too.
touch "$TEST_DIR/stopped/atom-nuxt"
mv() { if [[ $* == *"$HOTEL_ROOT/atom-nuxt"* && $1 == *update* ]]; then return 1; fi; command mv "$@"; }
fails_update --yes
unset -f mv
eval "$port_answers_code"
[ "$(nuxt_version)" = 'nuxt v4.0.0 dusk' ]
[ "$(stopped_services)" = atom-nuxt ]
rm "$TEST_DIR/stopped/atom-nuxt"
run_update --yes
all_run

# ---------------------------------------------------------------- the website theme of a Rust hotel

# Only the pages change, in the installed version. A newer release waits for the next update.
make_nuxt_release v6.0.0
LATEST_NUXT=v6.0.0
: > "$CALLS"
run_update --website-theme official --yes
[ "$(nuxt_version)" = 'nuxt v5.0.0 official' ]
[ "$(state HOTEL_THEME)" = official ]
grep -qx "ATOM_NUXT='v5.0.0'" "$VERSIONS_FILE"
expect_no_call 'DROP DATABASE|^dump|UPDATE website_settings|systemctl .*(atom-rust|plusemu)$'
all_run
[ -z "$(find "$HOTEL_ROOT" -maxdepth 1 -name '.update.*')" ]
# A rollback brings the pages and the saved theme back, so the next update does not change the theme again.
run_update --rollback --yes
[ "$(nuxt_version)" = 'nuxt v5.0.0 dusk' ] && [ "$(state HOTEL_THEME)" = dusk ]
run_update --rollback --yes
[ "$(nuxt_version)" = 'nuxt v5.0.0 official' ] && [ "$(state HOTEL_THEME)" = official ]
run_update --yes
[ "$(nuxt_version)" = 'nuxt v6.0.0 official' ]
all_run
# When the pages do not start, the previous theme comes back.
port_answers() { [ "$1" != 3100 ] || [ "$(nuxt_version)" != 'nuxt v6.0.0 atom' ]; }
fails_update --website-theme atom --yes
eval "$port_answers_code"
[ "$(nuxt_version)" = 'nuxt v6.0.0 official' ] && [ "$(state HOTEL_THEME)" = official ]
all_run
# A download that fails changes nothing.
rm "$(release_dir atom-nuxt v6.0.0)/atom-nuxt-atom.tar.gz"
fails_update --website-theme atom --yes
[ "$(nuxt_version)" = 'nuxt v6.0.0 official' ] && [ "$(state HOTEL_THEME)" = official ]
all_run
# A website that the owner stopped stays stopped.
touch "$TEST_DIR/stopped/atom-nuxt"
run_update --website-theme dusk --yes
[ "$(nuxt_version)" = 'nuxt v6.0.0 dusk' ]
[ "$(stopped_services)" = atom-nuxt ]
rm "$TEST_DIR/stopped/atom-nuxt"

# ---------------------------------------------------------------- website settings on a Rust hotel

AVATAR_SECRET_FILE=$TEST_DIR/etc/avatar-imager.secret
mkdir -p "$HOTEL_ROOT/emulator/CameraRenderer" "$cms/app/Http/Controllers/Api"
touch "$HOTEL_ROOT/emulator/CameraRenderer/avatar.mjs" "$cms/app/Http/Controllers/Api/AvatarImageController.php"
: > "$CALLS"
air_website
HOTEL_LANGUAGE=fr language_website
website_avatars
rust_env=$HOTEL_ROOT/atom-rust/.env
expect_env "$rust_env" 'AIR_CLIENT_ENABLED="true"'
expect_env "$rust_env" 'APP_LOCALE="fr"'
expect_env "$rust_env" "AVATAR_IMAGER_SECRET=\"$(cat "$AVATAR_SECRET_FILE")\""
expect_env "$cms/.env" 'APP_LOCALE="fr"'
expect_call 'systemctl try-restart atom-rust'

# ---------------------------------------------------------------- the whole run

for step in preflight require_processor load_installer_files derive_settings install_packages install_toolchains download_releases setup_database \
    download_hotel_files start_emulator write_client_config apply_client_themes install_camera install_cms install_rust_website language_apply language_website \
    configure_web secure_server write_guide install_update_command connect_cloudflare check_local_ports; do
    eval "$step() { echo '$step' >> \"\$TEST_DIR/steps\"; }"
done
eval 'finish() { echo "finish $TOTAL_STEPS" >> "$TEST_DIR/steps"; }'
LOG=$TEST_DIR/install.log
rm "$STATE_FILE"
: > "$TEST_DIR/steps"
(server_answers; main --rust)
[ "$(state BACKEND)" = rust ]
[ "$(grep -nx install_cms "$TEST_DIR/steps" | cut -d: -f1)" -lt "$(grep -nx install_rust_website "$TEST_DIR/steps" | cut -d: -f1)" ]
[ "$(grep -nx install_rust_website "$TEST_DIR/steps" | cut -d: -f1)" -lt "$(grep -nx configure_web "$TEST_DIR/steps" | cut -d: -f1)" ]
grep -qx 'finish 13' "$TEST_DIR/steps"
rm "$STATE_FILE"
: > "$TEST_DIR/steps"
(server_answers; PLUSEMU_BACKEND=php main)
if grep -qx install_rust_website "$TEST_DIR/steps"; then echo 'a PHP hotel got the Rust website'; exit 1; fi
# Only a chosen language changes the language of the website.
if grep -qx language_website "$TEST_DIR/steps"; then exit 1; fi
grep -qx 'finish 12' "$TEST_DIR/steps"
: > "$TEST_DIR/steps"
(server_answers; main --language fr)
grep -qx language_website "$TEST_DIR/steps"
# A rerun after a killed update first starts the hotel again.
touch "$TEST_DIR/stopped/plusemu"
(WORK='' && begin_record && UPDATE_PAUSED=1 UPDATE_RAN=' plusemu' && save_record)
download_releases() { service_runs plusemu; }
(server_answers; main)
all_run

printf 'Bash Rust website checks passed\n' >&4
