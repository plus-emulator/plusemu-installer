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
curl() { [[ $* == *127.0.0.1:8000/login* ]]; }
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
echo 'Manager installation passed' >&4
