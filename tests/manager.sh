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
curl() {
    case "$*" in
        *127.0.0.1:8000/login*) manager_answers "$@" ;;
        *plus-manager-linux-*) echo 404 ;; # releases without a Linux package are built on the server
        *) return 1 ;;
    esac
}
manager_build() {
    echo build >>"$tmp/builds"
    mkdir -p "$1/storage/app"
    printf 'APP_KEY=\nAPP_ENV=local\nDATABASE_URL=sqlite://storage/app/manager.sqlite\n' >"$1/.env.example"
    cat >"$1/plus-manager" <<'STUB'
#!/usr/bin/env bash
case "$*" in
    key:generate*) sed -i 's/^APP_KEY=.*/APP_KEY=test-key/' .env ;;
    'migrate --force') touch storage/app/manager.sqlite ;;
    manager:install) echo 'Password: one-time-secret' ;;
    *) exit 1 ;;
esac
STUB
    chmod +x "$1/plus-manager"
}
runuser() { while [ "$1" != -- ]; do shift; done; shift; "$@"; }
release_version() { [ "$1" = plus-emulator/plus-manager ] && echo "${RELEASE:-v0.12.0}"; }
manager_build_resources() { :; }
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
[ "$(cat "$MANAGER_DIR/.plusemu-installer")" = v0.12.0 ]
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
            *plus-manager-linux-*) echo 404 ;;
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
    package=plus-manager-linux-$(uname -m).tar.gz
    make_package() { # make_package <exit code of migrate>: a release package of a newer Manager
        rm -rf "$tmp/pkg"
        mkdir -p "$tmp/pkg/public" "$tmp/pkg/storage/app"
        echo new >"$tmp/pkg/public/new.txt"
        echo 'APP_KEY=' >"$tmp/pkg/.env.example"
        printf '#!/usr/bin/env bash\n[ "$*" = "migrate --force" ] || exit 1\necho migrated >>storage/app/migrations\nexit %s\n' "$1" >"$tmp/pkg/plus-manager"
        chmod +x "$tmp/pkg/plus-manager"
        tar -czf "$tmp/package.tar.gz" -C "$tmp/pkg" .
        printf '%s  %s\n' "$(sha256sum <"$tmp/package.tar.gz" | cut -d' ' -f1)" "$package" >"$tmp/SHA256SUMS"
    }
    curl() {
        local out='' previous='' arg
        for arg in "$@"; do
            if [ "$previous" = -o ]; then out=$arg; fi
            previous=$arg
        done
        case "$*" in
            *127.0.0.1:8000/login*) manager_answers "$@" ;;
            *-sSIL*"$package"*)
                if [ -e "$tmp/offline" ]; then echo 000; return 7; fi
                if [ -f "$tmp/package.tar.gz" ]; then echo 200; else echo 404; fi ;;
            *SHA256SUMS*) cp "$tmp/SHA256SUMS" "$out" && echo 200 ;;
            *"$package"*) cp "$tmp/package.tar.gz" "$out" ;;
            *) return 1 ;;
        esac
    }
    fails() { # fails <command...>: the command stops with an error; called on its own so that errors stop it as in a real run
        local status
        set +e
        (set -e; "$@")
        status=$?
        set -e
        [ "$status" != 0 ]
    }
    ldconfig() { echo 'libsqlite3.so.0 (libc6,x86-64) => /usr/lib/libsqlite3.so.0'; }
    env_file=$MANAGER_DIR/.env
    touch "$UNIT_DIR/plus-manager.service"
    : >"$tmp/services"
    : >"$tmp/terminal"
    (RELEASE=v0.12.0 main update --update-manager)
    grep -q 'already the newest version' "$tmp/terminal"
    if [ -s "$tmp/services" ]; then echo 'Manager stopped although it was up to date' >&4; exit 1; fi

    : >"$MANAGER_DIR/.plusemu-installer"
    sed -i '/^EMULATOR_SERVICE=/d' "$env_file"
    : >"$tmp/grants"
    make_package 0
    (RELEASE=v0.13.0 main update --update-manager)
    [ "$(cat "$MANAGER_DIR/.plusemu-installer")" = v0.13.0 ]
    grep -qx new "$MANAGER_DIR/public/new.txt"
    grep -qx migrated "$MANAGER_DIR/storage/app/migrations"
    grep -qx player-data "$MANAGER_DIR/storage/app/manager.sqlite"
    grep -qx 'APP_KEY=test-key' "$env_file"
    grep -qx 'EMULATOR_SERVICE=plusemu' "$env_file"
    [ "$(grep -c '^EMULATOR_SERVICE=' "$env_file")" = 1 ]
    grep -qx 'APP_URL=https://manager.example.com' "$env_file"
    grep -q "plus.roles TO 'manager_" "$tmp/grants"
    grep -q 'stop plus-manager' "$tmp/services"
    grep -q 'start plus-manager' "$tmp/services"
    grep -q 'updated to v0.13.0' "$tmp/terminal"
    grep -q 'Sign in at https://manager.example.com/login' "$tmp/terminal"
    if compgen -G "$MANAGER_DIR.*" >/dev/null; then echo 'Manager update left files behind' >&4; exit 1; fi

    cp -a "$MANAGER_DIR" "$tmp/working"
    make_package 1
    : >"$tmp/terminal"
    RELEASE=v0.14.0 fails main update --update-manager
    if grep -q 'updated to v0.14.0' "$tmp/terminal"; then echo 'Manager ignored a failed migration' >&4; exit 1; fi
    grep -q 'runs as before' "$tmp/terminal"
    [ "$(cat "$MANAGER_DIR/.plusemu-installer")" = v0.13.0 ]
    diff -r "$tmp/working" "$MANAGER_DIR"
    [ "$(grep -E '^(start|stop) plus-manager$' "$tmp/services" | tail -1)" = 'start plus-manager' ]
    if compgen -G "$MANAGER_DIR.*" >/dev/null; then echo 'Failed Manager update left files behind' >&4; exit 1; fi

    make_package 0
    echo "$(printf '0%.0s' {1..64})  $package" >"$tmp/SHA256SUMS"
    : >"$tmp/services"
    : >"$tmp/terminal"
    RELEASE=v0.14.0 fails main update --update-manager
    grep -q 'does not match its published checksum' "$tmp/terminal"
    if grep -q 'updated to v0.14.0' "$tmp/terminal"; then echo 'Manager accepted a wrong checksum' >&4; exit 1; fi
    if [ -s "$tmp/services" ]; then echo 'Manager stopped for a download that failed' >&4; exit 1; fi
    diff -r "$tmp/working" "$MANAGER_DIR"

    touch "$tmp/offline"
    cp "$tmp/builds" "$tmp/builds-before-offline"
    RELEASE=v0.14.0 fails main update --update-manager
    rm "$tmp/offline"
    grep -q 'Could not reach the Plus Manager download' "$tmp/terminal"
    cmp "$tmp/builds-before-offline" "$tmp/builds"
    diff -r "$tmp/working" "$MANAGER_DIR"

    : >"$tmp/terminal"
    (RELEASE=v0.14.0 manager_update_hint)
    grep -q 'v0.13.0 -> .*v0.14.0.*plusemu-update --update-manager' "$tmp/terminal"
    MANAGER_DIR=$tmp/missing fails main update --update-manager
    grep -q 'Plus Manager is not installed on this server' "$tmp/terminal"
    if (main update --update-manager --yes); then exit 1; fi
    grep -q 'Run --update-manager on its own' "$tmp/terminal"
)
echo 'Manager installation passed' >&4
