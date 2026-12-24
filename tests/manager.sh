#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2030,SC2031,SC2034,SC2317 # subshells keep each case apart; the stubs are called by install.sh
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
MANAGER_SYSTEM_COMMAND=$tmp/sbin/plus-manager-system
MANAGER_MAINTENANCE_COMMAND=$tmp/sbin/plus-manager-maintenance
MANAGER_SUDOERS=$tmp/sudoers.d/plus-manager
MANAGER_NGINX_SITES=$tmp/etc-nginx/plus-manager/sites.conf
MANAGER_NGINX_INCLUDE=$tmp/etc-nginx/conf.d/plus-manager-sites.conf
UFW=$tmp/bin/ufw
mkdir -p "$UNIT_DIR" "$HOTEL_ROOT"/{emulator,hotel-files,client} "$tmp/bin" "$tmp/sbin" "$tmp/sudoers.d" "$tmp/etc-nginx/conf.d"
printf '#!/usr/bin/env bash\n' >"$UFW"
chmod +x "$UFW"
ufw() { echo "$*" >>"$tmp/ufw"; }
sshd() { if [ "$1" = -T ]; then printf 'port 2222\nport 22\npasswordauthentication no\n'; fi; }
nginx() { echo "$*" >>"$tmp/nginx-calls"; [ ! -e "$tmp/nginx-fails" ]; }
visudo() {
    echo "$*" >>"$tmp/visudo"
    if [ "$1" = -cf ]; then cat "$2" >"$tmp/visudo-checked"; fi
    [ ! -e "$tmp/visudo-fails" ]
}
apt-get() { echo "$*" >>"$tmp/apt"; }
install() { # like coreutils install, but records the owner instead of setting it
    local -a args=()
    echo "$*" >>"$tmp/installs"
    while [ "$#" -gt 0 ]; do
        case $1 in
            -o | -g) shift 2 ;;
            --owner=* | --group=*) shift ;;
            *) args+=("$1"); shift ;;
        esac
    done
    command install "${args[@]}"
}
maintenance_download() { # serves scripts/maintenance.py of the tag in the address, or fails like an unreachable GitHub
    local out='' previous='' url='' tag arg
    for arg in "$@"; do
        case $previous in -o | --output) out=$arg ;; esac
        case $arg in https://*) url=$arg ;; esac
        previous=$arg
    done
    echo "$url" >>"$tmp/maintenance-downloads"
    [ ! -e "$tmp/maintenance-offline" ] || return 22
    tag=${url#https://raw.githubusercontent.com/plus-emulator/plus-manager/}
    if [ -n "$out" ]; then
        printf '#!/usr/bin/env python3\n# maintenance %s\n' "${tag%%/*}" >"$out"
    else
        printf '#!/usr/bin/env python3\n# maintenance %s\n' "${tag%%/*}"
    fi
}
old_unit() { # the unit that installers before the sudo helpers wrote
    cat <<EOF
[Unit]
Description=Plus Manager
After=network.target mariadb.service

[Service]
User=plus-manager
WorkingDirectory=$MANAGER_DIR
ExecStart=$MANAGER_DIR/plus-manager serve --host 127.0.0.1 --port 8000
Restart=on-failure
UMask=0077
NoNewPrivileges=true
PrivateTmp=true
ProtectHome=true
ProtectSystem=full
ReadOnlyPaths=$MANAGER_DIR
ReadWritePaths=$MANAGER_DIR/storage

[Install]
WantedBy=multi-user.target
EOF
}
windows_grants() { # windows_grants <account>: the statements of Get-ManagerGrants in install.ps1 for that account
    tr -d '\r' <"$ROOT/install.ps1" | sed -n '/^function Get-ManagerGrants/,/^"@$/p' | grep '^GRANT ' | sed "s/[$]Account/$1/"
}
granted_again() { # granted_again <copy of the grants log>: since that copy, the Manager account got its grants again and nothing else ran
    local added
    added=$(tail -n +"$(($(wc -l <"$1") + 1))" "$tmp/grants")
    if ! diff <(sort -u <<<"$added") <(windows_grants "'$manager_user'@'127.0.0.1'" | sort -u); then
        echo 'A repeated Manager setup did not apply the Manager grants again' >&4; exit 1
    fi
    if grep -v "^GRANT .* TO '$manager_user'@'127.0.0.1';\$" <<<"$added"; then
        echo 'A repeated Manager setup ran other SQL than the Manager grants' >&4; exit 1
    fi
}
status_of() { # status_of <command...>: sets status to its exit code; errors stop the command as in a real run
    set +e
    (set -e; "$@")
    status=$?
    set -e
}
preflight() { :; }
require_free_space() { :; }
port_listener() { :; }
port_answers() { return 1; }
id() { echo 123; }
chown() { :; }
systemctl() { echo "$*" >>"$tmp/services"; }
sql() {
    local statement browser_secret="^(CREATE|ALTER) USER .*'plus_browser'@'127.0.0.1' IDENTIFIED BY '([^']*)'"
    while IFS= read -r statement; do
        echo "$statement" >>"$tmp/grants"
        if [[ $statement =~ $browser_secret ]]; then
            echo "${BASH_REMATCH[2]}" >>"$tmp/browser-secrets"
        fi
        if [ "${FAIL_BROWSER:-0}" = 1 ] && [[ $statement == *plus_browser* ]]; then return 1; fi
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
        *raw.githubusercontent.com/plus-emulator/plus-manager/*/scripts/maintenance.py*) maintenance_download "$@" ;;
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
HAB_CONVERTER=$tmp/bin/hab-converter
ARCH=x64
curl_before_converter=$(declare -f curl)
curl() {
    case "$*" in
        *hab-converter-linux-amd64*) printf converter > "${!#}" ;;
        *hab-converter*/SHA256SUMS*) echo "$(printf converter | sha256sum | cut -d' ' -f1)  hab-converter-linux-amd64" > "$5"; echo 200 ;;
        *) (eval "$curl_before_converter"; curl "$@") ;;
    esac
}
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
[ -x "$HAB_CONVERTER" ]
grep -Fxq "HAB_CONVERTER=$HAB_CONVERTER" "$env_file"
eval "$curl_before_converter"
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
for root in 'Catalogue images=c_images/catalogue' 'Furniture=c_images/hof_furni' 'Badges=c_images/album1584' 'Furniture bundles=assets/furniture'; do
    grep -Fq "${root%=*}=$HOTEL_ROOT/hotel-files/${root#*=}" "$env_file"
done
[ "$(cat "$MANAGER_DIR/.plusemu-installer")" = v0.12.0 ]
grep -q 'plus.furniture' "$tmp/grants"
grep -q 'GRANT SELECT, INSERT, UPDATE ON plus.server_settings TO' "$tmp/grants"
if grep -Ei 'GRANT ALL|DROP |TRUNCATE |hotel-secret' "$tmp/grants" "$env_file"; then exit 1; fi
manager_user=$(env_value "$env_file" HOTEL_DATABASE_URL | sed -n 's|^mysql://\(manager_[A-Za-z0-9]*\):.*|\1|p')
if [ "$(windows_grants x | wc -l)" -lt 15 ]; then echo 'Could not read Get-ManagerGrants from install.ps1' >&4; exit 1; fi
if ! diff <(windows_grants "'$manager_user'@'127.0.0.1'" | sort -u) <(grep -F "TO '$manager_user'@'127.0.0.1';" "$tmp/grants" | sort -u); then
    echo 'The Linux Manager grants differ from Get-ManagerGrants in install.ps1' >&4; exit 1
fi
browser=$(env_value "$env_file" BROWSER_DATABASE_URL)
if [[ ! $browser =~ ^mysql://plus_browser:([0-9a-f]{64})@127\.0\.0\.1:3306/plus$ ]]; then
    echo 'BROWSER_DATABASE_URL is missing or is not mysql://plus_browser:<64 hex>@127.0.0.1:3306/plus' >&4; exit 1
fi
browser_password=${BASH_REMATCH[1]}
for statement in \
    "CREATE USER IF NOT EXISTS 'plus_browser'@'127.0.0.1' IDENTIFIED BY '$browser_password' WITH MAX_USER_CONNECTIONS 3 MAX_STATEMENT_TIME 3;" \
    "ALTER USER 'plus_browser'@'127.0.0.1' IDENTIFIED BY '$browser_password';" \
    "GRANT SELECT, UPDATE ON \`plus\`.* TO 'plus_browser'@'127.0.0.1';"; do
    if [ "$(grep -Fxc "$statement" "$tmp/grants")" != 1 ]; then
        echo "The browser account SQL must run one time: ${statement%% IDENTIFIED*}" >&4; exit 1
    fi
done
guard=$(cat <<'EOF'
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
)
if [[ $(<"$tmp/grants") != *"$guard"* ]]; then echo 'The browser guard view differs from browser-grants.py' >&4; exit 1; fi
services="plusemu=Emulator,nginx=Web server,mariadb=Database,php$PHP-fpm=PHP"
for line in "SERVICES=\"$services\"" 'SERVICES_KEEP_RUNNING=nginx,mariadb' \
    "SERVICE_CONTROL_COMMAND=\"/usr/bin/sudo -n $MANAGER_SYSTEM_COMMAND service\"" \
    "NGINX_CONFIG=$MANAGER_DIR/storage/app/nginx/sites.conf" \
    "NGINX_CONTROL_COMMAND=\"/usr/bin/sudo -n $MANAGER_SYSTEM_COMMAND nginx\"" \
    "FIREWALL_COMMAND=\"/usr/bin/sudo -n $MANAGER_SYSTEM_COMMAND firewall\"" \
    'MAINTENANCE_ENABLED=true'; do
    if [ "$(grep -Fxc "$line" "$env_file")" != 1 ]; then echo "Manager setting ${line%%=*} is missing or wrong" >&4; exit 1; fi
done
if [ "$(env_value "$env_file" FIREWALL_PROTECTED_PORTS | tr ',' '\n' | sort)" != $'22\n2222' ]; then
    echo 'FIREWALL_PROTECTED_PORTS must list 22 and every SSH port one time' >&4; exit 1
fi
if grep -qx 'NoNewPrivileges=true' "$unit"; then echo 'The Manager unit still blocks sudo' >&4; exit 1; fi
for line in 'User=plus-manager' 'UMask=0077' 'PrivateTmp=true' 'ProtectHome=true' 'ProtectSystem=full' \
    "ReadOnlyPaths=$MANAGER_DIR" "ReadWritePaths=$MANAGER_DIR/storage -${MANAGER_NGINX_SITES%/*} -/etc/ufw" \
    "ExecStart=$MANAGER_DIR/plus-manager serve --host 127.0.0.1 --port 8000"; do
    if ! grep -Fxq "$line" "$unit"; then echo "The Manager unit lacks $line" >&4; exit 1; fi
done
sudoers="plus-manager ALL=(root) NOPASSWD: $MANAGER_SYSTEM_COMMAND
plus-manager ALL=(root) NOPASSWD: $MANAGER_MAINTENANCE_COMMAND status, $MANAGER_MAINTENANCE_COMMAND start *"
if [ "$(cat "$MANAGER_SUDOERS")" != "$sudoers" ] || [ "$(stat -c %a "$MANAGER_SUDOERS")" != 440 ]; then
    echo 'The Manager sudoers file has the wrong content or mode' >&4; exit 1
fi
if [ "$(cut -d' ' -f1 "$tmp/visudo")" != -cf ] || [ "$(cat "$tmp/visudo-checked")" != "$sudoers" ] ||
    [ "$(cut -d' ' -f2 "$tmp/visudo")" = "$MANAGER_SUDOERS" ]; then
    echo 'The sudoers file was not checked with visudo -cf before it was put in place' >&4; exit 1
fi
if [ ! -x "$MANAGER_SYSTEM_COMMAND" ] || [ "$(stat -c %a "$MANAGER_SYSTEM_COMMAND")" != 755 ]; then
    echo 'Missing the Manager system helper' >&4; exit 1
fi
if [ "$(cat "$MANAGER_NGINX_INCLUDE")" != "include $MANAGER_NGINX_SITES;" ] || [ "$(stat -c %a "$MANAGER_NGINX_INCLUDE")" != 644 ]; then
    echo 'The nginx include for Manager sites is missing or wrong' >&4; exit 1
fi
if [ ! -f "$MANAGER_NGINX_SITES" ] || [ -s "$MANAGER_NGINX_SITES" ] || [ "$(stat -c %a "$MANAGER_NGINX_SITES")" != 644 ] ||
    [ "$(stat -c %a "${MANAGER_NGINX_SITES%/*}")" != 755 ]; then
    echo 'The published Manager sites file must start empty with mode 644 in a 755 folder' >&4; exit 1
fi
nginx_working=$MANAGER_DIR/storage/app/nginx/sites.conf
if [ ! -f "$nginx_working" ] || [ -s "$nginx_working" ] || [ "$(stat -c %a "$nginx_working")" != 600 ] ||
    [ "$(stat -c %a "${nginx_working%/*}")" != 700 ]; then
    echo 'The Manager working copy of the sites must start empty with mode 600 in a 700 folder' >&4; exit 1
fi
if ! grep -qx -- -t "$tmp/nginx-calls" || ! grep -qx 'reload nginx' "$tmp/services"; then
    echo 'nginx was not checked and reloaded after the Manager include was added' >&4; exit 1
fi
if ! grep -qx 'https://raw.githubusercontent.com/plus-emulator/plus-manager/v0.12.0/scripts/maintenance.py' "$tmp/maintenance-downloads"; then
    echo 'The maintenance helper was not downloaded for the installed Manager version' >&4; exit 1
fi
if [ "$(cat "$MANAGER_MAINTENANCE_COMMAND")" != $'#!/usr/bin/env python3\n# maintenance v0.12.0' ] ||
    [ "$(stat -c %a "$MANAGER_MAINTENANCE_COMMAND")" != 700 ]; then
    echo 'The maintenance helper is missing or does not have mode 700' >&4; exit 1
fi
maintenance_install=" $(grep " $MANAGER_MAINTENANCE_COMMAND\$" "$tmp/installs" | tail -n 1) "
if [[ $maintenance_install != *' -o root '* || $maintenance_install != *' -g root '* ]]; then
    echo 'The maintenance helper was not installed for root:root' >&4; exit 1
fi
echo player-data >"$MANAGER_DIR/storage/app/manager.sqlite"
cp "$env_file" "$tmp/config"
cp "$tmp/grants" "$tmp/original-grants"
sed -i -E 's/^(SERVICE_CONTROL_COMMAND|NGINX_CONTROL_COMMAND|FIREWALL_COMMAND)="(.*)"$/\1=\2/' "$env_file"
old_unit >"$unit"
echo '# changed by hand' >>"$MANAGER_SYSTEM_COMMAND"
printf 'server {\n    listen 80;\n}\n' >"$MANAGER_NGINX_SITES"
printf 'server {\n    listen 8080;\n}\n' >"$nginx_working"
downloads=$(wc -l <"$tmp/maintenance-downloads")
: >"$tmp/services"
(main --install-manager)
cmp "$tmp/config" "$env_file"
cmp "$tmp/original" "$STATE_FILE"
granted_again "$tmp/original-grants"
if grep -qx 'NoNewPrivileges=true' "$unit" || ! grep -qx 'daemon-reload' "$tmp/services"; then
    echo 'An old Manager unit was not rewritten and reloaded' >&4; exit 1
fi
if grep -q 'changed by hand' "$MANAGER_SYSTEM_COMMAND"; then echo 'The Manager system helper was not written again' >&4; exit 1; fi
if [ "$(cat "$MANAGER_NGINX_SITES")" != $'server {\n    listen 80;\n}' ] || [ "$(cat "$nginx_working")" != $'server {\n    listen 8080;\n}' ]; then
    echo 'A repeated Manager setup replaced the Manager sites' >&4; exit 1
fi
if [ "$(wc -l <"$tmp/maintenance-downloads")" -le "$downloads" ]; then echo 'The maintenance helper was not refreshed' >&4; exit 1; fi
grep -qx player-data "$MANAGER_DIR/storage/app/manager.sqlite"
grep -q one-time-secret "$MANAGER_CREDENTIALS"
[ "$(wc -l <"$tmp/builds")" = 1 ]
rm -r "${nginx_working%/*}"
cp "$tmp/grants" "$tmp/original-grants"
(main --install-manager)
if ! cmp -s "$MANAGER_NGINX_SITES" "$nginx_working" || [ "$(stat -c %a "$nginx_working")" != 600 ] ||
    [ "$(stat -c %a "${nginx_working%/*}")" != 700 ]; then
    echo 'A missing working copy was not made from the published Manager sites' >&4; exit 1
fi
granted_again "$tmp/original-grants"
sed -i 's/^SERVICES=.*/SERVICES="plusemu=Emulator,mariadb=Database"/' "$env_file"
sed -i 's|^SERVICE_CONTROL_COMMAND=.*|SERVICE_CONTROL_COMMAND="/opt/custom service"|' "$env_file"
(main --install-manager)
grep -Fxq 'SERVICE_CONTROL_COMMAND="/opt/custom service"' "$env_file"
if ! grep -qx 'SERVICES="plusemu=Emulator,mariadb=Database"' "$env_file"; then echo 'A repeated Manager setup replaced chosen services' >&4; exit 1; fi
cp "$tmp/config" "$env_file"
touch "$LOG" "$UPDATE_LOG"
if grep -E 'one-time-secret|hotel-secret' "$tmp"/{terminal,output} "$tmp"/*.log; then exit 1; fi
if grep -Fq "$browser_password" "$tmp"/{terminal,output} "$LOG" "$UPDATE_LOG"; then echo 'The browser password was shown or logged' >&4; exit 1; fi
PLUSEMU_YES=1 select_manager
[ "$INSTALL_MANAGER" = no ]
PLUSEMU_MANAGER=1 select_manager
[ "$INSTALL_MANAGER" = yes ]
echo >"$TTY"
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
    rm "$MANAGER_SUDOERS"
    touch "$tmp/visudo-fails"
    status_of main --install-manager
    if [ -e "$MANAGER_SUDOERS" ] || [ -n "$(ls -A "${MANAGER_SUDOERS%/*}")" ]; then
        echo 'A sudoers file that visudo refused was put in place or left behind' >&4; exit 1
    fi
    rm "$tmp/visudo-fails"
    (main --install-manager)
    [ "$(cat "$MANAGER_SUDOERS")" = "$sudoers" ]
)
(
    rm "$MANAGER_NGINX_INCLUDE"
    touch "$tmp/nginx-fails"
    : >"$tmp/terminal"
    status_of main --install-manager
    if [ "$status" = 0 ]; then echo 'Manager ignored that nginx -t refused the Manager include' >&4; exit 1; fi
    if [ -e "$MANAGER_NGINX_INCLUDE" ]; then echo 'The Manager include stayed although nginx -t refused it' >&4; exit 1; fi
    if ! grep -qi nginx "$tmp/terminal"; then echo 'Manager did not say that nginx refused the include' >&4; exit 1; fi
    rm "$tmp/nginx-fails"
    : >"$tmp/services"
    (main --install-manager)
    [ "$(cat "$MANAGER_NGINX_INCLUDE")" = "include $MANAGER_NGINX_SITES;" ]
    grep -qx 'reload nginx' "$tmp/services"
)
(
    sed -i '/^BROWSER_DATABASE_URL=/d' "$env_file"
    cp "$env_file" "$tmp/no-browser"
    FAIL_BROWSER=1
    status_of main --install-manager
    if ! cmp "$tmp/no-browser" "$env_file"; then echo 'A failed browser account changed the Manager settings' >&4; exit 1; fi
    FAIL_BROWSER=0
    (main --install-manager)
    browser=$(env_value "$env_file" BROWSER_DATABASE_URL)
    if [[ ! $browser =~ ^mysql://plus_browser:([0-9a-f]{64})@127\.0\.0\.1:3306/plus$ ]] ||
        ! grep -Fxq "ALTER USER 'plus_browser'@'127.0.0.1' IDENTIFIED BY '${BASH_REMATCH[1]}';" "$tmp/grants"; then
        echo 'A retry after a failed browser account did not set the account up' >&4; exit 1
    fi
    [ "$(grep -c '^BROWSER_DATABASE_URL=' "$env_file")" = 1 ]
    cp "$tmp/config" "$env_file"
)
(
    STATE_FILE=$tmp/local/hotel.env
    UNIT_DIR=$tmp/local/systemd
    MANAGER_DIR=$tmp/local/manager
    MANAGER_CREDENTIALS=$tmp/local/manager-login
    mkdir -p "$UNIT_DIR"
    printf "DB_PASSWORD=hotel-secret\nLOCAL='yes'\n" >"$STATE_FILE"
    touch "$UNIT_DIR/plusemu-camera.service" "$UNIT_DIR/atom-rust.service"
    (main --install-manager)
    env_file=$MANAGER_DIR/.env
    if ! grep -Fxq "SERVICES=\"$services,plusemu-camera=Camera,atom-rust=Website API,atom-nuxt=Website\"" "$env_file"; then
        echo 'SERVICES lacks the camera or the Rust website' >&4; exit 1
    fi
    if grep -q '^FIREWALL_' "$env_file"; then echo 'A local hotel got firewall settings' >&4; exit 1; fi
    grep -Fxq "SERVICE_CONTROL_COMMAND=\"/usr/bin/sudo -n $MANAGER_SYSTEM_COMMAND service\"" "$env_file"
    # An update or the switch to the Rust website gives Plus Manager the services the hotel has now, such as Redis.
    mkdir -p "$HOTEL_ROOT/atom-rust"
    printf 'SESSION_DRIVER="redis"\n' >"$HOTEL_ROOT/atom-rust/.env"
    : >"$tmp/services"
    (
        add_client_fresh_rule() { :; }
        add_website_cache_rule() { :; }
        website_logo_folder() { :; }
        refresh_installed_hotel
    )
    if ! grep -Fxq "SERVICES=\"$services,plusemu-camera=Camera,atom-rust=Website API,atom-nuxt=Website,redis-server=Redis\"" "$env_file"; then
        echo 'An update did not give Plus Manager the Redis service' >&4; exit 1
    fi
    grep -q 'redis-server' "$MANAGER_SYSTEM_COMMAND"
    grep -qx 'restart plus-manager' "$tmp/services"
    grep -Fxq "NGINX_CONTROL_COMMAND=\"/usr/bin/sudo -n $MANAGER_SYSTEM_COMMAND nginx\"" "$env_file"
)
(
    UNIT_DIR=$tmp/no-maintenance/systemd
    MANAGER_DIR=$tmp/no-maintenance/manager
    MANAGER_CREDENTIALS=$tmp/no-maintenance/manager-login
    MANAGER_MAINTENANCE_COMMAND=$tmp/no-maintenance/plus-manager-maintenance
    mkdir -p "$UNIT_DIR"
    touch "$tmp/maintenance-offline"
    : >"$tmp/terminal"
    status_of main --install-manager
    if [ "$status" != 0 ]; then echo 'A failed maintenance download stopped the Manager install' >&4; exit 1; fi
    if [ -e "$MANAGER_MAINTENANCE_COMMAND" ] || grep -q '^MAINTENANCE_ENABLED=' "$MANAGER_DIR/.env"; then
        echo 'Maintenance was turned on without its helper' >&4; exit 1
    fi
    if ! grep -qi maintenance "$tmp/terminal"; then echo 'Manager did not warn that the maintenance helper is missing' >&4; exit 1; fi
    echo '# existing helper' >"$MANAGER_MAINTENANCE_COMMAND"
    (main --install-manager)
    rm "$tmp/maintenance-offline"
    if [ "$(cat "$MANAGER_MAINTENANCE_COMMAND")" != '# existing helper' ]; then echo 'A failed download replaced the maintenance helper' >&4; exit 1; fi
    if ! grep -qx 'MAINTENANCE_ENABLED=true' "$MANAGER_DIR/.env"; then echo 'Maintenance stayed off although its helper exists' >&4; exit 1; fi
)
(
    cp "$tmp/grants" "$tmp/pre-upgrade-grants"
    cp "$tmp/builds" "$tmp/pre-upgrade-builds"
    : >"$tmp/services"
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
            *raw.githubusercontent.com/plus-emulator/plus-manager/*/scripts/maintenance.py*) maintenance_download "$@" ;;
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
    granted_again "$tmp/pre-upgrade-grants"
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
        cat >"$tmp/pkg/plus-manager" <<STUB
#!/usr/bin/env bash
[ "\$*" = "migrate --force" ] || exit 1
if grep -Eq '^[A-Z_]+_COMMAND=/usr/bin/sudo ' .env; then exit 1; fi
echo migrated >>storage/app/migrations
exit $1
STUB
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
            *raw.githubusercontent.com/plus-emulator/plus-manager/*/scripts/maintenance.py*) maintenance_download "$@" ;;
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
    old_unit >"$UNIT_DIR/plus-manager.service"
    sed -i -E '/^(SERVICES|SERVICES_KEEP_RUNNING|SERVICE_CONTROL_COMMAND|NGINX_CONFIG|NGINX_CONTROL_COMMAND|FIREWALL_COMMAND|FIREWALL_PROTECTED_PORTS|MAINTENANCE_ENABLED|BROWSER_DATABASE_URL)=/d' "$env_file"
    printf 'SERVICES=plusemu=Emulator\nSERVICES_KEEP_RUNNING=mariadb\n' >>"$env_file"
    cp "$tmp/grants" "$tmp/before-repair"
    : >"$tmp/services"
    : >"$tmp/terminal"
    (RELEASE=v0.12.0 main update --update-manager)
    grep -q 'already the newest version' "$tmp/terminal"
    if ! grep -Fxq "SERVICES=\"$services\"" "$env_file" || [ "$(grep -c '^SERVICES=' "$env_file")" != 1 ]; then
        echo 'An up-to-date Manager kept the old default service list' >&4; exit 1
    fi
    if ! grep -qx 'SERVICES_KEEP_RUNNING=mariadb' "$env_file"; then echo 'An up-to-date Manager lost a chosen setting' >&4; exit 1; fi
    for key in SERVICE_CONTROL_COMMAND NGINX_CONFIG NGINX_CONTROL_COMMAND FIREWALL_COMMAND FIREWALL_PROTECTED_PORTS MAINTENANCE_ENABLED BROWSER_DATABASE_URL; do
        if [ "$(grep -c "^$key=" "$env_file")" != 1 ]; then echo "An up-to-date Manager did not get $key" >&4; exit 1; fi
    done
    if grep -qx 'NoNewPrivileges=true' "$UNIT_DIR/plus-manager.service" || ! grep -qx daemon-reload "$tmp/services"; then
        echo 'An up-to-date Manager kept the old unit' >&4; exit 1
    fi
    if ! tail -n +"$(($(wc -l <"$tmp/before-repair") + 1))" "$tmp/grants" | grep -Fxq "GRANT SELECT ON plus.catalog_page_texts TO '$manager_user'@'127.0.0.1';"; then
        echo 'An up-to-date Manager did not get the Manager grants' >&4; exit 1
    fi
    if [ "$(grep -c 'restart plus-manager$' "$tmp/services" || true)" != 1 ] || grep -qx 'stop plus-manager' "$tmp/services"; then
        echo 'The repaired Manager must restart one time' >&4; exit 1
    fi
    cp "$env_file" "$tmp/repaired-env"
    cp "$UNIT_DIR/plus-manager.service" "$tmp/repaired-unit"
    cp "$tmp/grants" "$tmp/before-repeat"
    : >"$tmp/services"
    (RELEASE=v0.12.0 main update --update-manager)
    cmp "$tmp/repaired-env" "$env_file"
    cmp "$tmp/repaired-unit" "$UNIT_DIR/plus-manager.service"
    granted_again "$tmp/before-repeat"
    if grep -E '(start|stop) plus-manager|daemon-reload' "$tmp/services"; then echo 'Manager restarted although nothing changed' >&4; exit 1; fi

    : >"$MANAGER_DIR/.plusemu-installer"
    sed -i '/^EMULATOR_SERVICE=/d' "$env_file"
    : >"$tmp/grants"
    make_package 0
    sed -i -E 's/^(SERVICE_CONTROL_COMMAND|NGINX_CONTROL_COMMAND|FIREWALL_COMMAND)="(.*)"$/\1=\2/' "$env_file"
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
    if ! grep -qx 'https://raw.githubusercontent.com/plus-emulator/plus-manager/v0.13.0/scripts/maintenance.py' "$tmp/maintenance-downloads" ||
        [ "$(tail -n 1 "$MANAGER_MAINTENANCE_COMMAND")" != '# maintenance v0.13.0' ]; then
        echo 'The maintenance helper does not match the updated Manager' >&4; exit 1
    fi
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
(
    # The tester plays the Manager user, and a second group of the tester plays root's group on the hotel files.
    MANAGER_USER=$(command id -un)
    other=$(command id -Gn | tr ' ' '\n' | grep -vx "$(command id -gn)" | head -n 1)
    if [ -z "$other" ]; then echo 'The file access checks need a tester in a second group' >&4; exit 1; fi
    chown() { # the Manager build folder names the real Manager user, which this computer lacks
        case " $* " in *' plus-manager:plus-manager '*) return 0 ;; esac
        command chown "$@"
    }
    STATE_FILE=$tmp/access/hotel.env
    UNIT_DIR=$tmp/access/systemd
    MANAGER_DIR=$tmp/access/manager
    MANAGER_CREDENTIALS=$tmp/access/manager-login
    HOTEL_ROOT=$tmp/access/hotel
    h=$HOTEL_ROOT
    env_file=$MANAGER_DIR/.env
    figure=$h/emulator/manager/figuredata.xml
    fail() { echo "$1" >&4; exit 1; }
    manager_can_write() { # manager_can_write <path>: the Manager user may change it through its own group, or as anybody
        local group mode
        # The tester owns every file here, so only the group and the others count.
        read -r group mode < <(stat -c '%G %a' "$1")
        mode=$((8#$mode))
        { [ "$group" = "$MANAGER_USER" ] && ((mode & 020)); } || ((mode & 02))
    }
    mkdir -p "$UNIT_DIR" "$h"/hotel-files/{assets/furniture/sub,assets/figure,c_images/hof_furni/icons,gamedata} \
        "$h"/client/{configuration,themes/stock/css,plugins/stock} "$h"/emulator/{Config,plugins/.staging,plugins/sample} "$h/cms"
    printf 'DB_PASSWORD=hotel-secret\n' >"$STATE_FILE"
    printf '<figuredata stock/>\n' >"$h/emulator/Config/figuredata.xml"
    printf '{"Secret":"emulator"}\n' >"$h/emulator/Config/config.json"
    printf 'APP_KEY=cms-secret\n' >"$h/cms/.env"
    for file in FigureData.json FigureMap.json ClothingPending.json ExternalTexts.json; do printf '{}\n' >"$h/hotel-files/gamedata/$file"; done
    for file in ui-config.json renderer-config.json; do printf '{}\n' >"$h/client/configuration/$file"; done
    printf 'body {}\n' >"$h/client/themes/stock/css/theme.css"
    printf 'plugin\n' >"$h/emulator/plugins/sample/plugin.dll"
    touch "$h/emulator/Plus Emulator"
    chgrp -R "$other" "$h"
    find "$h" -type d -exec chmod 755 {} +
    find "$h" -type f -exec chmod 644 {} +
    chmod 755 "$h/emulator/Plus Emulator"
    chmod 600 "$h/emulator/Config/config.json"
    chmod 640 "$h/cms/.env"
    folders=(hotel-files/assets/furniture hotel-files/assets/furniture/sub hotel-files/assets/figure hotel-files/c_images/hof_furni/icons
        hotel-files/gamedata client/configuration client/themes client/themes/stock client/themes/stock/css client/plugins client/plugins/stock
        emulator/plugins emulator/plugins/sample emulator/manager)
    replaced=(hotel-files/gamedata/FigureData.json hotel-files/gamedata/FigureMap.json hotel-files/gamedata/ClothingPending.json
        client/configuration/ui-config.json emulator/manager/figuredata.xml)
    converged() { # converged <figuredata.xml content>: Plus Manager can do each of its file changes, and no more
        local path
        if [ "$(env_value "$env_file" FIGURE_XML_PATH)" != "$figure" ]; then
            fail 'FIGURE_XML_PATH must name the copy of figuredata.xml in emulator/manager, which Plus Manager can replace'
        fi
        if [ -L "$figure" ] || [ ! -f "$figure" ] || [ "$(cat "$figure")" != "$1" ]; then
            fail "emulator/manager/figuredata.xml must be a regular file with: $1"
        fi
        if [ ! -L "$h/emulator/Config/figuredata.xml" ] || [ "$(readlink -f "$h/emulator/Config/figuredata.xml")" != "$(readlink -f "$figure")" ]; then
            fail 'The emulator must read Config/figuredata.xml through a link to the copy that Plus Manager edits'
        fi
        if [ "$(stat -c %A "$figure" | cut -c 8)" != r ]; then fail 'The emulator cannot read the figuredata.xml that Plus Manager edits'; fi
        for path in "${folders[@]}"; do
            if ! manager_can_write "$h/$path"; then fail "Plus Manager cannot add, replace or remove files in $path"; fi
            if [ "$(stat -c %A "$h/$path" | cut -c 8-10)" != r-x ]; then fail "nginx and the emulator can no longer read $path"; fi
        done
        for path in "${replaced[@]}"; do
            if [ "$(stat -c %U:%G "$h/$path")" != "$MANAGER_USER:$MANAGER_USER" ]; then
                fail "$path must belong to the Manager user and group, because Plus Manager replaces it and keeps its owner"
            fi
        done
        for path in hotel-files hotel-files/assets hotel-files/c_images/hof_furni client emulator emulator/Config emulator/Config/config.json \
            emulator/plugins/.staging cms cms/.env; do
            if manager_can_write "$h/$path"; then fail "Plus Manager must not be able to change $path"; fi
        done
        if [ "$(stat -c '%G %a' "$h/emulator/Config/config.json")" != "$other 600" ] || [ "$(stat -c '%G %a' "$h/cms/.env")" != "$other 640" ]; then
            fail 'The emulator settings or the website .env changed their group or mode'
        fi
    }
    files_state() { find "$h" -printf '%P %u %g %m %l\n' | sort; }

    (main --install-manager)
    converged '<figuredata stock/>'
    if command -v getfacl > /dev/null; then
        for path in hotel-files/{assets/furniture/sub,assets/figure,c_images/hof_furni/icons,c_images/catalogue,c_images/album1584}; do
            (umask 077; python3 -c 'import os,sys; os.close(os.open(sys.argv[1], os.O_CREAT, 0o644))' "$h/$path/upload.png")
            if ! getfacl -cpE "$h/$path/upload.png" | grep -qx 'user:www-data:r-x' ||
                ! getfacl -cpE "$h/$path/upload.png" | grep -q '^mask::r'; then
                fail "nginx cannot read a new Manager upload in $path"
            fi
        done
        for path in "$MANAGER_DIR" "$h/emulator/manager" "$h/client/configuration" "$h/cms"; do
            if getfacl -cpE "$path" | grep -q '^default:user:www-data:'; then fail "Unexpected default grant on $path"; fi
        done
    fi
    files_state >"$tmp/access/files"
    cp "$env_file" "$tmp/access/env"
    (main --install-manager)
    if ! diff "$tmp/access/files" <(files_state) || ! cmp -s "$tmp/access/env" "$env_file"; then
        fail 'A second Manager setup changed the hotel files or the Manager settings'
    fi
    (RELEASE=v0.12.0 main update --update-manager)
    converged '<figuredata stock/>'

    sed -i "s|^FIGURE_XML_PATH=.*|FIGURE_XML_PATH=$h/emulator/Config/figuredata.xml|" "$env_file"
    (main --install-manager)
    if [ "$(grep -c '^FIGURE_XML_PATH=' "$env_file")" != 1 ]; then fail 'FIGURE_XML_PATH must stay one line'; fi
    converged '<figuredata stock/>'
    sed -i 's|^FIGURE_XML_PATH=.*|FIGURE_XML_PATH=/srv/own/figuredata.xml|' "$env_file"
    (main --install-manager)
    if ! grep -qx 'FIGURE_XML_PATH=/srv/own/figuredata.xml' "$env_file"; then fail 'A FIGURE_XML_PATH the owner chose was replaced'; fi
    cp "$tmp/access/env" "$env_file"

    update_main() { # a hotel update as root: new files replace the Manager's, and folders go back to root's group and mode
        local path
        for path in hotel-files/gamedata/FigureData.json client/configuration/ui-config.json; do
            printf '{"release":true}\n' >"$h/$path.new"
            chgrp "$other" "$h/$path.new"
            mv -f "$h/$path.new" "$h/$path"
        done
        rm "$h/emulator/Config/figuredata.xml"
        printf '<figuredata release/>\n' >"$h/emulator/Config/figuredata.xml"
        mkdir -p "$h/client/themes/new/css" "$h/hotel-files/assets/furniture/new"
        chgrp -R "$other" "$h/emulator" "$h/client" "$h/hotel-files"
        find "$h" -type d -exec chmod 755 {} +
        chmod 644 "$h/emulator/Config/figuredata.xml"
    }
    folders+=(client/themes/new client/themes/new/css hotel-files/assets/furniture/new)
    (main update)
    converged '<figuredata release/>'
    release_files=$(declare -f update_main)
    eval "${release_files/update_main/release_files}"
    update_main() { # an update that ends with an error after the new files are in place
        trap finish_update EXIT
        release_files
        exit 1
    }
    if (main update); then fail 'The failed update must end with an error'; fi
    converged '<figuredata release/>'

    ( # the installer runs again on the installed hotel
        for step in select_guide_mode preflight require_processor load_installer_files ask_questions derive_settings install_packages install_toolchains \
            download_releases setup_database download_hotel_files start_emulator apply_client_themes install_camera install_cms language_apply \
            configure_web secure_server write_guide install_update_command connect_cloudflare open_guide save_state finish; do
            eval "$step() { :; }"
        done
        is_local() { return 1; }
        rust_on() { return 1; }
        air_on() { return 1; }
        write_client_config() { release_files; }
        SETUP_SSH=no RECORD=$tmp/access/record
        record_file() { printf '%s\n' "$RECORD"; }
        main
    )
    converged '<figuredata release/>'
    update_main() { :; }
    files_state >"$tmp/access/files"
    (main update)
    if ! diff "$tmp/access/files" <(files_state); then fail 'An update that changed nothing changed the hotel files'; fi

    mariadb() { echo 0; }
    mariadb-dump() { echo '-- dump'; }
    df() { printf 'Filesystem 1M-blocks Used Available Capacity Mounted\nstub 999999 1 999999 1%% /\n'; }
    upload_backup() { :; }
    BACKUP_ROOT=$tmp/access/backups NIGHTLY_ROOT=$tmp/access/backups/nightly LOCK_FILE=$tmp/access/backup.lock VERSIONS_FILE=$tmp/access/versions.env
    SSL_DIR=$tmp/access/ssl
    nightly_backup >/dev/null
    if ! tar -tzf "$NIGHTLY_ROOT"/*/hotel.tar.gz | grep -x 'emulator/manager/figuredata.xml' >/dev/null; then
        fail 'The backups lack the figuredata.xml that Plus Manager edits'
    fi
)
while IFS= read -r secret; do
    if grep -Fq "$secret" "$tmp/output" "$LOG" "$UPDATE_LOG"; then echo 'A browser password was shown or logged' >&4; exit 1; fi
done <"$tmp/browser-secrets"
echo 'Manager installation passed' >&4
