#!/usr/bin/env bash
# shellcheck disable=SC2034
set -Eeuo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 's=$?; if ((s)); then cat "$tmp/terminal" >&4; fi; rm -rf "$tmp"' EXIT
# shellcheck disable=SC1090
source <(sed '/^main "\$@"$/d' "$ROOT/install.sh")
exec 4>&1 3>"$tmp/terminal"
exec >"$tmp/output" 2>&1
HOTEL_ROOT=$tmp/hotel
STATE_FILE=$tmp/hotel.env
LOCK_FILE=$tmp/lock
UNIT_DIR=$tmp/systemd
MANAGER_DIR=$tmp/manager
MANAGER_CREDENTIALS=$tmp/credentials
LOG=$tmp/log
UPDATE_LOG=$tmp/update.log
TTY=$tmp/answers
mkdir -p "$UNIT_DIR" "$HOTEL_ROOT"/{emulator,hotel-files,client}
preflight() { :; }
require_free_space() { :; }
port_listener() { :; }
port_answers() { return 1; }
id() { echo 123; }
chown() { :; }
systemctl() { echo "$*" >>"$tmp/services"; }
sql() {
    local statement
    while IFS= read -r statement; do
        echo "$statement" >>"$tmp/grants"
        if [ "${FAIL_GRANT:-0}" = 1 ]; then
            case "$statement" in
                'CREATE USER '*) touch "$tmp/account" ;;
                'GRANT '*) return 1 ;;
                'DROP USER '*) rm -f "$tmp/account" ;;
            esac
        fi
    done
}
manager_answers() { # like the real Manager in production: it serves only the host in its APP_URL
    local served asked=127.0.0.1:8000
    served=$(sed -n 's/^APP_URL=https\?:\/\///p' "$MANAGER_DIR/.env" | head -n 1)
    if [[ $* =~ Host:\ ([^ ]+) ]]; then asked=${BASH_REMATCH[1]}; fi
    [ "$asked" = "$served" ]
}
curl() { [[ $* == *127.0.0.1:8000/login* ]] && manager_answers "$@"; }
manager_latest() { echo "${LATEST:-v1.0.0}"; }
manager_build() {
    echo build >>"$tmp/builds"
    mkdir -p "$1/storage/app" "$1/public"
    echo "${2:-}" >"$1/public/version"
    printf 'APP_KEY=\nAPP_ENV=local\nDATABASE_URL=sqlite://storage/app/manager.sqlite\n' >"$1/.env.example"
    cat >"$1/plus-manager" <<'STUB'
#!/usr/bin/env bash
case "$*" in
    key:generate*) sed -i 's/^APP_KEY=.*/APP_KEY=test-key/' .env ;;
    'migrate --force')
        [ ! -e storage/app/broken ] || exit 1
        touch storage/app/manager.sqlite
        cat public/version >>storage/app/migrations
        ;;
    manager:install) echo 'Password: one-time-secret' ;;
    *) exit 1 ;;
esac
STUB
    chmod +x "$1/plus-manager"
}
runuser() { while [ "$1" != -- ]; do shift; done; shift; "$@"; }
for mode in 'update --install-manager' '--install-manager'; do
    read -ra args <<<"$mode"
    if (main "${args[@]}"); then exit 1; fi
    grep -q 'No hotel' "$tmp/terminal"
done
printf 'DB_PASSWORD=hotel-secret\n' >"$STATE_FILE"
touch "$HOTEL_ROOT/emulator/Plus Emulator"
chmod +x "$HOTEL_ROOT/emulator/Plus Emulator"
cp "$STATE_FILE" "$tmp/original"
if (main update --check --install-manager); then exit 1; fi
if (main --install-manager --local); then exit 1; fi
if (exec 8>"$LOCK_FILE"; flock 8; main update --install-manager); then exit 1; fi
[ ! -e "$tmp/builds" ]
(main update --install-manager)
env_file=$MANAGER_DIR/.env
unit=$UNIT_DIR/plus-manager.service
grep -qx 'User=plus-manager' "$unit"
grep -q 'serve --host 127.0.0.1 --port 8000' "$unit"
grep -q 'enable .*plus-manager' "$tmp/services"
if grep -E 'restart (plusemu|nginx|mariadb)' "$tmp/services"; then exit 1; fi
[ "$(env_value "$env_file" HOTEL_FILES_PATH)" = "$HOTEL_ROOT/hotel-files" ]
[ "$(env_value "$env_file" CLIENT_UI_CONFIG)" = "$HOTEL_ROOT/client/configuration/ui-config.json" ]
[ "$(env_value "$env_file" APP_KEY)" = test-key ]
[ "$(env_value "$env_file" APP_ENV)" = production ]
[[ $(env_value "$env_file" DATABASE_URL) == sqlite:* ]]
[[ $(env_value "$env_file" HOTEL_DATABASE_URL) == mysql://*'@127.0.0.1:3306/plus' ]]
[ "$(stat -c %a "$env_file")" = 600 ]
[ "$(stat -c %a "$MANAGER_CREDENTIALS")" = 600 ]
grep -q one-time-secret "$MANAGER_CREDENTIALS"
grep -q 'plus.furniture' "$tmp/grants"
if grep -Ei 'GRANT ALL|DROP |TRUNCATE |hotel-secret' "$tmp/grants" "$env_file"; then exit 1; fi
echo player-data >"$MANAGER_DIR/storage/app/manager.sqlite"
cp "$env_file" "$tmp/config"
cp "$tmp/grants" "$tmp/original-grants"
(main --install-manager)
cmp "$tmp/config" "$env_file"
cmp "$tmp/original" "$STATE_FILE"
cmp "$tmp/original-grants" "$tmp/grants"
grep -qx player-data "$MANAGER_DIR/storage/app/manager.sqlite"
grep -q one-time-secret "$MANAGER_CREDENTIALS"
[ "$(wc -l <"$tmp/builds")" = 1 ]
touch "$LOG" "$UPDATE_LOG"
if grep -E 'one-time-secret|hotel-secret' "$tmp"/{terminal,output} "$tmp"/*.log; then exit 1; fi
PLUSEMU_YES=1 select_manager
[ "$INSTALL_MANAGER" = no ]
PLUSEMU_MANAGER=1 select_manager
[ "$INSTALL_MANAGER" = yes ]
echo y >"$TTY"
select_manager
[ "$INSTALL_MANAGER" = yes ]
(
    MANAGER_DIR=$tmp/retry
    MANAGER_CREDENTIALS=$tmp/retry-login
    FAIL_GRANT=1
    if (manager_prepare); then echo 'Manager ignored a failed grant' >&4; exit 1; fi
    if [ -e "$tmp/account" ] || [ -e "$MANAGER_CREDENTIALS" ] || compgen -G "$MANAGER_DIR*" >/dev/null; then
        echo 'Manager left a partial installation' >&4
        exit 1
    fi
)
(
    STATE_FILE=$tmp/new/hotel.env
    TTY=/dev/null
    export PLUSEMU_LOCAL=1 PLUSEMU_YES=1 PLUSEMU_BACKEND=php PLUSEMU_THEME=dusk
    INSTALL_MANAGER=no
    PLUSEMU_MANAGER=1 ask_questions
    INSTALL_MANAGER=no
    ask_questions
    if [ "$INSTALL_MANAGER" != yes ]; then echo 'Manager choice lost on retry' >&4; exit 1; fi
)
(
    cp "$tmp/grants" "$tmp/pre-upgrade-grants"
    cp "$tmp/builds" "$tmp/pre-upgrade-builds"
    NGINX_DIR=$tmp/nginx
    SSL_DIR=$tmp/ssl
    REAL_IP_CONF=$NGINX_DIR/conf.d/cloudflare-real-ip.conf
    TTY=$tmp/token
    mkdir -p "$SSL_DIR" "$NGINX_DIR/conf.d" "$NGINX_DIR/sites-enabled"
    openssl req -x509 -newkey rsa:2048 -nodes -days 90 -keyout "$SSL_DIR/key.pem" -out "$SSL_DIR/cert.pem" \
        -subj '/CN=example.com' -addext 'subjectAltName=DNS:example.com,DNS:*.example.com' 2>/dev/null
    real_ip_conf '192.0.2.0/24' >"$REAL_IP_CONF"
    request_limits
    nginx() { [ ! -e "$tmp/reject" ]; }
    getent() {
        case "$1 $2" in
            'ahostsv4 example.com') echo '203.0.113.7 STREAM example.com' ;;
            'ahosts manager.example.com') [ -f "$tmp/resolves" ] ;;
            *) return 2 ;;
        esac
    }
    sleep() { echo "$1" >>"$tmp/waits"; }
    curl() {
        case "$*" in
            *ipify.org*) echo 192.0.2.10 ;;
            *127.0.0.1:8000/login*) manager_answers "$@" ;;
            *https://manager.example.com/*)
                if [ -e "$tmp/offline" ]; then
                    if [[ $* == *"-w %{http_code} "* ]]; then echo 530; fi
                    return 22
                fi
                if [[ $* != *'--resolve manager.example.com:443:203.0.113.7'* ]]; then
                    [ ! -e "$tmp/stale-dns" ] || return 6
                elif [ -s "$tmp/edge-not-ready" ]; then
                    sed -i 1d "$tmp/edge-not-ready"
                    return 22
                fi
                case "$*" in
                    *https://manager.example.com/login*) echo '<title>Plus Manager</title>' ;;
                    *) echo '302 https://manager.example.com/login' ;;
                esac ;;
            *) return 1 ;;
        esac
    }
    cf_api() {
        [ "$CLOUDFLARE_TOKEN" = hidden-token ] || return 1
        case "$1 $2" in
            'GET /zones?name=example.com') CF_BODY='{"result":[{"id":"zone","name":"example.com","status":"active"}]}' ;;
            'GET /zones/zone/dns_records?name=manager.example.com&per_page=100') CF_BODY=$(jq -c '{result:.}' "$tmp/dns") ;;
            'POST /zones/zone/dns_records')
                jq -e '(.type == "A") and (.name == "manager.example.com") and (.content == "192.0.2.10") and .proxied' <<< "$3" || return 1
                jq '[. + {id:"manager"}]' <<< "$3" >"$tmp/dns"
                echo post >>"$tmp/writes" ;;
            'PATCH /zones/zone/dns_records/manager')
                jq -e '.proxied' <<< "$3" || return 1
                jq '.[0].proxied=true' "$tmp/dns" >"$tmp/proxied"
                mv "$tmp/proxied" "$tmp/dns"
                echo patch >>"$tmp/writes" ;;
            *) echo "Unexpected Cloudflare operation $1 $2" >&4; exit 1 ;;
        esac
    }
    printf "DOMAIN='example.com'\nWS_URL='wss://example.com/ws'\nLOCAL='no'\nCLOUDFLARE_SETUP='done'\n" >>"$STATE_FILE"
    echo hidden-token >"$TTY"
    echo '[]' >"$tmp/dns"
    echo 'CUSTOM=unchanged' >>"$env_file"
    echo 'TRUSTED_PROXIES=10.10.10.10' >>"$env_file"
    (main update --install-manager)
    if ! grep -q 'https://manager.example.com/login' "$tmp/terminal"; then
        echo 'Missing Manager HTTPS login on a local-only upgrade' >&4
        exit 1
    fi
    [ "$(cat "$tmp/writes")" = post ]
    site=$NGINX_DIR/conf.d/plusemu-manager.conf
    grep -Fq 'server_name manager.example.com;' "$site"
    grep -Fq 'proxy_pass http://127.0.0.1:8000;' "$site"
    grep -Fq 'proxy_set_header X-Forwarded-Proto https;' "$site"
    grep -Fq 'proxy_set_header X-Forwarded-For $remote_addr;' "$site"
    grep -Fq 'plusemu_from_cloudflare' "$site"
    grep -Fq 'plusemu_login' "$site"
    grep -Fq 'ssl_certificate ' "$site"
    grep -q 'reload nginx' "$tmp/services"
    grep -q 'restart plus-manager' "$tmp/services"
    if ! grep -qx 'APP_URL=https://manager.example.com' "$env_file"; then
        echo 'A proxy setting on the last line lost the public Manager URL' >&4
        exit 1
    fi
    grep -qx 'TRUSTED_PROXIES=127.0.0.1' "$env_file"
    grep -qx 'CUSTOM=unchanged' "$env_file"
    grep -qx 'APP_KEY=test-key' "$env_file"
    [ "$(stat -c %a "$env_file")" = 600 ]
    cp "$env_file" "$tmp/public-env"
    cp "$site" "$tmp/public-site"
    touch "$tmp/offline"
    : >"$tmp/waits"
    if (main --install-manager); then echo "Manager ignored failed public login check" >&4; exit 1; fi
    if [ "$(wc -l <"$tmp/waits")" -lt 2 ] || [ "$(wc -l <"$tmp/waits")" -gt 20 ]; then
        echo 'Manager must wait a limited time for the public login' >&4
        exit 1
    fi
    if ! grep -q 'Cloudflare answered with HTTP 530' "$tmp/terminal"; then
        echo 'Manager did not report what Cloudflare answered' >&4
        exit 1
    fi
    if grep -q '30 minutes' "$tmp/terminal"; then
        echo 'Manager warned about slow DNS although the server resolved the name' >&4
        exit 1
    fi
    unlink "$tmp/offline"
    touch "$tmp/stale-dns"
    printf 'wait\nwait\n' >"$tmp/edge-not-ready"
    : >"$tmp/terminal"
    if ! (PLUSEMU_CLOUDFLARE_TOKEN=hidden-token main --install-manager); then
        echo 'Manager failed while this server still remembered the missing DNS name' >&4
        exit 1
    fi
    if ! grep -q 'Sign in to Plus Manager at https://manager.example.com/login' "$tmp/terminal"; then
        echo 'Manager did not report the login after the Cloudflare check passed' >&4
        exit 1
    fi
    if [ -s "$tmp/edge-not-ready" ]; then
        echo 'Manager did not wait for Cloudflare to serve the new record' >&4
        exit 1
    fi
    if ! grep -q '30 minutes' "$tmp/terminal"; then
        echo 'Manager did not say that the new name needs time on other networks' >&4
        exit 1
    fi
    if [ "$(grep -c 'Waiting for Cloudflare' "$tmp/terminal")" != 1 ]; then
        echo 'Manager must say one time that it waits for Cloudflare' >&4
        exit 1
    fi
    unlink "$tmp/stale-dns"
    (PLUSEMU_CLOUDFLARE_TOKEN=hidden-token main --install-manager)
    cmp "$tmp/public-env" "$env_file"
    cmp "$tmp/public-site" "$site"
    cmp "$tmp/pre-upgrade-grants" "$tmp/grants"
    grep -qx player-data "$MANAGER_DIR/storage/app/manager.sqlite"
    grep -q one-time-secret "$MANAGER_CREDENTIALS"
    cmp "$tmp/pre-upgrade-builds" "$tmp/builds"
    [ "$(wc -l <"$tmp/writes")" = 1 ]
    [ "$(grep -c 'restart plus-manager' "$tmp/services")" = 1 ]
    sed -i 's/true/false/' "$tmp/dns"
    (main --install-manager)
    [ "$(tail -1 "$tmp/writes")" = patch ]
    for conflict in '[{"type":"A","content":"192.0.2.20"}]' '[{"type":"CNAME"}]' '[{"type":"AAAA"}]'; do
        echo "$conflict" >"$tmp/dns"
        if (main --install-manager); then echo 'Manager ignored a DNS conflict' >&4; exit 1; fi
        [ "$(cat "$tmp/dns")" = "$conflict" ]
    done
    echo '[]' >"$tmp/dns"
    rm "$site"
    touch "$tmp/reject"
    if (main --install-manager); then echo 'Manager ignored nginx failure' >&4; exit 1; fi
    [ ! -e "$site" ]
    [ "$(cat "$tmp/dns")" = '[]' ]
    rm "$tmp/reject"
    real_ip_conf '192.0.2.0/24' unchecked >"$REAL_IP_CONF"
    if (main --install-manager); then echo 'Manager ignored unchecked Cloudflare IPs' >&4; exit 1; fi
    [ "$(cat "$tmp/dns")" = '[]' ]
    real_ip_conf '192.0.2.0/24' >"$REAL_IP_CONF"
    : >"$TTY"
    if (main --install-manager); then echo 'Manager reported success without DNS' >&4; exit 1; fi
    grep -q 'plusemu-update --install-manager' "$tmp/terminal"
    touch "$tmp/resolves"
    cp "$tmp/config" "$env_file"
    if (systemctl() { [ "$*" != 'reload nginx' ]; }; main --install-manager); then
        echo 'Manager ignored a failed nginx reload' >&4
        exit 1
    fi
    cmp "$tmp/config" "$env_file"
    [ ! -e "$site" ]
    (main --install-manager)
    grep -qx 'APP_URL=https://manager.example.com' "$env_file"
    cmp "$tmp/public-site" "$site"
    [ "$(cat "$tmp/dns")" = '[]' ]
    rm "$site"
    echo '[]' >"$tmp/dns"
    : >"$tmp/writes"
    rm -f "$unit"
    export PLUSEMU_YES=1 PLUSEMU_BACKEND=php PLUSEMU_THEME=dusk PLUSEMU_MANAGER=1 PLUSEMU_CLOUDFLARE_TOKEN=hidden-token
    export PLUSEMU_DOMAIN=example.com PLUSEMU_WS_URL=wss://example.com/ws PLUSEMU_HOTEL_NAME=Example
    export PLUSEMU_ADMIN_USER=admin PLUSEMU_ADMIN_EMAIL=admin@example.com
    STATE_FILE=$tmp/fresh-server/hotel.env
    MANAGER_DIR=$tmp/new-manager
    MANAGER_CREDENTIALS=$tmp/fresh-server/manager-login
    for step in select_guide_mode require_processor load_installer_files choose_options choose_ssh_key \
        install_packages install_toolchains download_releases setup_database download_hotel_files \
        start_emulator write_client_config apply_client_themes install_camera install_cms language_apply \
        configure_web secure_server write_guide render_guide install_update_command finish; do
        eval "$step() { :; }"
    done
    SETUP_SSH=no HEALTH_ALERTS=off GUIDE_MODE=simple
    cloudflare_setup() { CF_ZONE=zone; }
    (main)
    [ "$(cat "$tmp/writes")" = post ]
    grep -qx 'APP_URL=https://manager.example.com' "$MANAGER_DIR/.env"
    cmp "$tmp/public-site" "$site"
    if grep -Fq hidden-token "$tmp"/{terminal,output} "$tmp"/*.log "$LOG" "$site" "$STATE_FILE" "$MANAGER_DIR/.env"; then exit 1; fi
)
(
    rm "$unit"
    MANAGER_DIR=$tmp/manual
    mkdir "$MANAGER_DIR"
    cp "$env_file" "$MANAGER_DIR/.env"
    cp "$tmp/manager/plus-manager" "$MANAGER_DIR/"
    if (main --install-manager) || [ -e "$unit" ]; then
        echo 'Manager took over a manual installation' >&4
        exit 1
    fi
)
(
    export PLUSEMU_LOCAL=1 PLUSEMU_YES=1 PLUSEMU_BACKEND=php PLUSEMU_THEME=dusk PLUSEMU_MANAGER=1
    STATE_FILE=$tmp/fresh/hotel.env
    MANAGER_DIR=$tmp/optional
    MANAGER_CREDENTIALS=$tmp/fresh/manager-login
    TTY=/dev/null
    for step in select_guide_mode require_processor load_installer_files check_local_ports derive_settings \
        install_packages install_toolchains download_releases setup_database download_hotel_files \
        start_emulator write_client_config apply_client_themes install_camera install_cms language_apply \
        configure_web secure_server write_guide install_update_command; do
        eval "$step() { :; }"
    done
    port_answers() { [ "$1" = 8000 ]; }
    finish() { touch "$tmp/finished"; }
    (main --local)
    [ -f "$tmp/finished" ]
    [ ! -e "$MANAGER_DIR" ]
    grep -q 'plusemu-update --install-manager' "$tmp/terminal"
    # shellcheck disable=SC1090
    . "$STATE_FILE"
    [ "$INSTALL_MANAGER" = no ]
)
(
    MANAGER_DIR=$tmp/link
    STATE_FILE=$tmp/backup/hotel.env
    RCLONE=$tmp/lib/rclone
    mkdir -p "$MANAGER_DIR" "$tmp/backup" "$tmp/lib"
    touch "$MANAGER_DIR/.plusemu-installer"
    ARCH=x64
    curl() { touch "${!#}"; }
    sha256sum() { cat >/dev/null; }
    unzip() { echo '#!/usr/bin/env bash'; }
    install_rclone
    [ "$(stat -c %a "$RCLONE")" = 755 ]
    echo '# bucket = private-bucket' >"$tmp/backup/r2.conf"
    chgrp() { [ "$1" = plus-manager ]; }
    unset PLUSEMU_YES
    ask() { printf -v "$1" '%s' "${LINK:-$3}"; }
    sync_manager_r2
    [ ! -e "$tmp/lib/manager-r2.conf" ]
    LINK=yes sync_manager_r2
    sync_manager_r2
    cmp "$tmp/backup/r2.conf" "$tmp/lib/manager-r2.conf"
    [ "$(stat -c %a "$tmp/lib/manager-r2.conf")" = 640 ]
    rm "$tmp/backup/r2.conf"
    sync_manager_r2
    [ ! -e "$tmp/lib/manager-r2.conf" ]
)
(
    MANAGER_DIR=$tmp/updated
    MANAGER_CREDENTIALS=$tmp/updated-login
    STATE_FILE=$tmp/update-state
    marker=$MANAGER_DIR/.plusemu-installer
    data=$MANAGER_DIR/storage/app
    printf 'DB_PASSWORD=hotel-secret\n' >"$STATE_FILE"
    fail() { echo "$1" >&4; exit 1; }
    builds() { wc -l <"$tmp/builds"; }
    before=$(builds)
    if (main --update-manager); then fail 'Updated a Manager that is not installed'; fi
    grep -q 'Plus Manager is not installed' "$tmp/terminal"
    if (main update --check --update-manager); then fail 'Update ran together with another option'; fi
    [ "$(builds)" = "$before" ] || fail 'Built without an installed Manager'

    (main --install-manager)
    [ "$(cat "$marker")" = v1.0.0 ] || fail 'The installation does not record its version'
    echo player-data >"$data/manager.sqlite"
    account=$(sed -n 's/^HOTEL_DATABASE_URL=mysql:\/\/\([^:]*\):.*/\1/p' "$MANAGER_DIR/.env")
    database=$(env_value "$MANAGER_DIR/.env" HOTEL_DATABASE_URL)
    cp "$MANAGER_CREDENTIALS" "$tmp/updated-first-login"

    # The newest version is installed: nothing is built, and missing settings and grants come back.
    sed -i '/^EMULATOR_SERVICE=/d; /^SERVICES=/d' "$MANAGER_DIR/.env"
    : >"$tmp/grants"
    before=$(builds)
    (main update --update-manager)
    [ "$(builds)" = "$before" ] || fail 'Built the version that is already installed'
    grep -q 'already the newest version' "$tmp/terminal"
    grep -qx 'EMULATOR_SERVICE=plusemu' "$MANAGER_DIR/.env" || fail 'Missing settings were not added'
    grep -qx 'SERVICES=plusemu=Emulator' "$MANAGER_DIR/.env"
    grep -q "plus.roles TO '$account'@'127.0.0.1'" "$tmp/grants" || fail 'Grants were not renewed'
    if grep -Ei 'CREATE USER|GRANT ALL|DROP |hotel-secret' "$tmp/grants"; then exit 1; fi

    # A newer release replaces the program and keeps the settings, the login and the data.
    LATEST=v1.1.0
    : >"$tmp/services"
    (main --update-manager)
    [ "$(builds)" = $((before + 1)) ] || fail 'Did not build the new release'
    [ "$(cat "$marker")" = v1.1.0 ] || fail 'The update does not record the new version'
    [ "$(cat "$MANAGER_DIR/public/version")" = v1.1.0 ]
    [ "$(tail -n 1 "$data/migrations")" = v1.1.0 ] || fail 'The new release did not migrate'
    grep -qx player-data "$data/manager.sqlite"
    [ "$(env_value "$MANAGER_DIR/.env" APP_KEY)" = test-key ]
    [ "$(env_value "$MANAGER_DIR/.env" HOTEL_DATABASE_URL)" = "$database" ]
    cmp "$tmp/updated-first-login" "$MANAGER_CREDENTIALS"
    [ "$(grep -n 'stop plus-manager' "$tmp/services" | head -n 1 | cut -d: -f1)" = 1 ] || fail 'Changed files while Manager was running'
    if compgen -G "$MANAGER_DIR.*" >/dev/null; then fail 'The update left temporary folders'; fi

    # A release that cannot migrate leaves the previous version running with its data.
    LATEST=v1.2.0
    touch "$data/broken"
    : >"$tmp/services"
    if (main --update-manager); then fail 'A broken release counted as updated'; fi
    grep -q 'The previous version is running again' "$tmp/terminal"
    [ "$(cat "$marker")" = v1.1.0 ] || fail 'A failed update kept the new version number'
    [ "$(cat "$MANAGER_DIR/public/version")" = v1.1.0 ] || fail 'A failed update kept the new files'
    grep -qx player-data "$data/manager.sqlite"
    [ "$(tail -n 1 "$tmp/services")" = 'start plus-manager' ] || fail 'A failed update left Manager stopped'
    if compgen -G "$MANAGER_DIR.*" >/dev/null; then fail 'A failed update left temporary folders'; fi
    if grep -E 'one-time-secret|hotel-secret' "$tmp"/{terminal,output}; then exit 1; fi
)
echo 'Manager installation passed' >&4
