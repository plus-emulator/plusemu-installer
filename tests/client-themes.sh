#!/usr/bin/env bash
# shellcheck disable=SC2034,SC1090 # the overrides are read by the sourced install.sh functions; install.sh and the state file are sourced
# The client themes of a Volt release, against fake releases: the question, the opt-out memory, the owner's own themes,
# theme.choices and theme.active, unattended runs, old releases, --themes and --rollback.
set -Eeuo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
TEST_DIR=$(mktemp -d)
trap 'code=$?; if ((code)); then cat "$TEST_DIR/log" "$TEST_DIR/terminal" >&4 2> /dev/null; fi; jobs -p | xargs -r kill 2> /dev/null || true; rm -rf "$TEST_DIR"' EXIT
trap 'printf "Failed at line %s\n" "$LINENO" >&2' ERR
source <(sed '/^main "\$@"$/d' "$ROOT/install.sh")
exec 4>&1
exec 3> "$TEST_DIR/terminal"
exec > "$TEST_DIR/log" 2>&1

HOTEL_ROOT=$TEST_DIR/hotel
STATE_FILE=$TEST_DIR/etc/hotel.env
VERSIONS_FILE=$TEST_DIR/etc/versions.env
BACKUP_ROOT=$TEST_DIR/backups
NIGHTLY_ROOT=$BACKUP_ROOT/nightly
UPDATE_LOG=$TEST_DIR/update.log
LOG=$TEST_DIR/install.log
LOCK_FILE=$TEST_DIR/update.lock
RELEASES=$TEST_DIR/releases
# The checklist needs a real terminal; these runs answer the numbered question, or have no terminal at all.
export TERM=dumb
NO_TERMINAL=$TEST_DIR/no-terminal
TTY=$NO_TERMINAL
unset PLUSEMU_CLIENT_THEMES PLUSEMU_YES

preflight() { ARCH=x64; }
load_installer_files() { TEMPLATES=$ROOT/templates; }
chown() { :; }
# shellcheck source=tests/services.sh
. "$ROOT/tests/services.sh"
runuser() { :; }
mariadb-dump() { printf 'CREATE TABLE users (id INT);\n-- Dump completed on 2026-12-21 10:00:00\n'; }
sql() { cat > /dev/null; }
wait_for_emulator() { :; }
refresh_camera() { :; }
refresh_installed_hotel() { :; }
install_update_command() { :; }
pack_version() { printf pack1; }
curl() {
    local arg url='' out='' prev=''
    for arg in "$@"; do
        if [ "$prev" = -o ]; then out=$arg; fi
        if [[ $arg == http* ]]; then url=$arg; fi
        prev=$arg
    done
    printf '%s\n' "$url" >> "$TEST_DIR/downloads"
    case $url in
        https://github.com/plus-emulator/PlusEMU/releases/latest)
            printf 'https://github.com/plus-emulator/PlusEMU/releases/tag/e1' ;;
        https://github.com/plus-emulator/Volt/releases/latest)
            printf 'https://github.com/plus-emulator/Volt/releases/tag/%s' "$LATEST_CLIENT" ;;
        https://github.com/plus-emulator/Volt/releases/download/*/volt-client.zip)
            local file=$RELEASES/${url#https://github.com/plus-emulator/Volt/releases/download/}
            [ -f "$file" ] || return 22
            cp "$file" "$out" ;;
        */SHA256SUMS) printf 404 ;; # the fake releases publish no checksums
        *) return 22 ;;
    esac
}

make_client_release() { # make_client_release <tag> [<id>:<name>:<css>]...: a Volt release that ships these theme folders
    local tag=$1 dir=$TEST_DIR/build/$1 spec id name
    shift
    mkdir -p "$dir/assets" "$dir/configuration" "$RELEASES/$tag"
    printf 'client %s\n' "$tag" > "$dir/index.html"
    printf '{"hotel.name": "Example Hotel"}\n' > "$dir/configuration/ui-config.example"
    for spec in "$@"; do
        IFS=: read -r id name css <<< "$spec"
        mkdir -p "$dir/themes/$id"
        jq -n --arg id "$id" --arg name "$name" '{id: $id, name: $name, contract: "1.1", styles: [($id + ".css")]}' > "$dir/themes/$id/theme.json"
        printf '%s\n' "$css" > "$dir/themes/$id/$id.css"
    done
    # A folder without theme.json is not a theme.
    if [ "$#" -gt 0 ]; then mkdir -p "$dir/themes/notes" && printf 'notes\n' > "$dir/themes/notes/README.txt"; fi
    (cd "$dir" && python3 -m zipfile -c "$RELEASES/$tag/volt-client.zip" ./*)
}

answer() { # answer <line>...: each question at the terminal gets the next line
    rm -f "$TEST_DIR/tty"
    mkfifo "$TEST_DIR/tty"
    TTY=$TEST_DIR/tty
    # One writer puts every line in the pipe with a single write and keeps it open, so each read takes the next line.
    local lines
    printf -v lines '%s\n' "$@"
    (printf '%s' "$lines" && exec sleep 300) > "$TEST_DIR/tty" &
}
no_terminal() { jobs -p | xargs -r kill 2> /dev/null || true; TTY=$NO_TERMINAL; }
run_update() { (set -e; update_main "$@") < /dev/null; }
fails() {
    set +e
    run_update "$@"
    local status=$?
    set -e
    [ "$status" -ne 0 ]
}
ui=$HOTEL_ROOT/client/configuration/ui-config.json
themes=$HOTEL_ROOT/client/themes
shipped=$HOTEL_ROOT/client-themes
choices() { jq -c '."theme.choices"' "$ui"; }
active() { jq -r '."theme.active" // "none"' "$ui"; }
saved_off() { (. "$STATE_FILE" && printf '%s' "${CLIENT_THEMES_OFF-unset}"); }
installed() { (cd "$themes" && printf '%s\n' *) | paste -sd ' '; }
standard() { jq -c '."theme.standard"' "$ui"; }
asked() { grep -q 'Standard is the built-in look' "$TEST_DIR/terminal"; }

# An installed hotel from before client themes: the owner made the theme neon and lets players pick it.
mkdir -p "$TEST_DIR/etc" "$HOTEL_ROOT/emulator/Config" "$HOTEL_ROOT/client/configuration" "$themes/neon" "$HOTEL_ROOT/client/plugins"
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
printf "EMULATOR_VERSION='e1'\nCLIENT_VERSION='c1'\nASSETS_VERSION='pack1'\n" > "$VERSIONS_FILE"
printf 'emulator\n' > "$HOTEL_ROOT/emulator/Plus Emulator"
chmod 755 "$HOTEL_ROOT/emulator/Plus Emulator"
printf 'client c1\n' > "$HOTEL_ROOT/client/index.html"
printf '{"hotel.name": "Mine", "theme.choices": ["neon"], "theme.active": "neon"}\n' > "$ui"
printf '{"id": "neon", "name": "Neon"}\n' > "$themes/neon/theme.json"
cp -a "$themes/neon" "$TEST_DIR/neon"

# ---------------------------------------------------------------- an old release without themes

make_client_release c2
LATEST_CLIENT=c2
answer y
run_update
no_terminal
[[ $(< "$HOTEL_ROOT/client/index.html") == 'client c2' ]]
if asked; then exit 1; fi
[[ ! -e $shipped && $(installed) == neon && $(choices) == '["neon"]' && $(active) == neon ]]
[[ $(saved_off) == unset && $(standard) == null ]]

# ---------------------------------------------------------------- the first release with themes, at the terminal

make_client_release c3 'liquid-glass:Liquid glass:glass 3' 'cyberpunk:Cyberpunk:neon lights 3'
LATEST_CLIENT=c3
: > "$TEST_DIR/terminal"
# The owner says yes to the update, then keeps the standard look and liquid glass (the standard look first, then by id).
answer y '1 3'
run_update
no_terminal
asked
grep -Fq '1) [x] Standard' "$TEST_DIR/terminal"
grep -Fq '2) [x] Cyberpunk' "$TEST_DIR/terminal"
grep -Fq '3) [x] Liquid glass' "$TEST_DIR/terminal"
if grep -Fq 'notes' "$TEST_DIR/terminal"; then exit 1; fi
[[ $(< "$themes/liquid-glass/liquid-glass.css") == 'glass 3' && ! -e $themes/cyberpunk && ! -e $themes/notes ]]
diff -r "$TEST_DIR/neon" "$themes/neon"
# The installed release keeps its theme folders outside the web root, so the choice can change without a download.
[[ -f $shipped/cyberpunk/theme.json && -f $shipped/liquid-glass/theme.json ]]
[[ $(choices) == '["liquid-glass","neon"]' && $(active) == neon ]]
[[ $(saved_off) == cyberpunk && $(standard) == true ]]
grep -q 'Liquid glass' "$TEST_DIR/terminal"

# ---------------------------------------------------------------- unattended: the saved choice stays, a new theme arrives on

printf 'my edit\n' > "$themes/liquid-glass/liquid-glass.css"
cp -a "$themes" "$TEST_DIR/themes-before-c4"
cp "$ui" "$TEST_DIR/ui-before-c4"
cp -a "$shipped" "$TEST_DIR/shipped-before-c4"
make_client_release c4 'liquid-glass:Liquid glass:glass 4' 'cyberpunk:Cyberpunk:neon lights 4' 'aurora:Aurora:aurora 4'
LATEST_CLIENT=c4
: > "$TEST_DIR/terminal"
run_update
# A picked theme of the release is replaced by the new copy; a theme the owner turned off stays off.
[[ $(< "$themes/liquid-glass/liquid-glass.css") == 'glass 4' && $(< "$themes/aurora/aurora.css") == 'aurora 4' && ! -e $themes/cyberpunk ]]
diff -r "$TEST_DIR/neon" "$themes/neon"
[[ $(choices) == '["aurora","liquid-glass","neon"]' && $(saved_off) == cyberpunk ]]
[[ -f $shipped/aurora/theme.json ]]

# --rollback brings back the theme folders, the settings and the saved choice of the backup.
: > "$TEST_DIR/terminal"
run_update --rollback --yes
diff -r "$TEST_DIR/themes-before-c4" "$themes"
cmp "$TEST_DIR/ui-before-c4" "$ui"
diff -r "$TEST_DIR/shipped-before-c4" "$shipped"
[[ $(saved_off) == cyberpunk ]]
run_update --rollback --yes
[[ $(< "$themes/aurora/aurora.css") == 'aurora 4' && $(choices) == '["aurora","liquid-glass","neon"]' ]]

# --check reports and changes nothing.
cp -a "$HOTEL_ROOT" "$TEST_DIR/before-check"
make_client_release c5 'aurora:Aurora:aurora 5'
LATEST_CLIENT=c5
: > "$TEST_DIR/terminal"
answer 1
run_update --check
no_terminal
if asked; then exit 1; fi
diff -r "$TEST_DIR/before-check" "$HOTEL_ROOT"

# ---------------------------------------------------------------- --themes changes the choice without a download

LATEST_CLIENT=c4
rm -rf "$RELEASES/c4" "$RELEASES/c5"
: > "$TEST_DIR/downloads"
: > "$TEST_DIR/terminal"
jq '."theme.active" = "liquid-glass"' "$ui" > "$TEST_DIR/ui" && cat "$TEST_DIR/ui" > "$ui"
# The question starts with the saved choice: the standard look, aurora and liquid-glass on, cyberpunk off.
# The owner keeps only cyberpunk, so the standard look is off too.
answer 3
run_update --themes
no_terminal
grep -Fq '1) [x] Standard' "$TEST_DIR/terminal"
grep -Fq '2) [x] Aurora' "$TEST_DIR/terminal"
grep -Fq '3) [ ] Cyberpunk' "$TEST_DIR/terminal"
grep -Fq '4) [x] Liquid glass' "$TEST_DIR/terminal"
grep -Fq '[1 2 4]' "$TEST_DIR/terminal"
[[ $(installed) == 'cyberpunk neon' && $(< "$themes/cyberpunk/cyberpunk.css") == 'neon lights 4' ]]
[[ $(choices) == '["cyberpunk","neon"]' && $(saved_off) == aurora,liquid-glass,standard && $(standard) == false ]]
# The default theme of the hotel is no longer installed and the standard look is off, so the first theme that is on
# becomes the default, and the owner is told.
[[ $(active) == cyberpunk ]]
grep -q 'now see Cyberpunk' "$TEST_DIR/terminal"
[[ ! -s $TEST_DIR/downloads ]]

# A wrong answer asks again, and so does an answer that turns every look off.
: > "$TEST_DIR/terminal"
answer 7 none 'liquid-glass 2 standard'
run_update --themes
no_terminal
grep -q 'Type the numbers' "$TEST_DIR/terminal"
grep -q 'At least one look must stay on' "$TEST_DIR/terminal"
[[ $(choices) == '["aurora","liquid-glass","neon"]' && $(saved_off) == cyberpunk && $(standard) == true ]]
# The default theme is no longer installed, and the standard look is back, so players who did not pick see it.
[[ $(active) == none ]]

# ---------------------------------------------------------------- unattended answers

PLUSEMU_CLIENT_THEMES=standard run_update --themes
[[ $(installed) == neon && $(choices) == '["neon"]' && $(saved_off) == aurora,cyberpunk,liquid-glass && $(standard) == true ]]
PLUSEMU_CLIENT_THEMES=all run_update --themes
[[ $(installed) == 'aurora cyberpunk liquid-glass neon' && $(saved_off) == '' && $(standard) == true ]]
# A list without standard turns the standard look off; with no default theme the first theme that is on becomes it.
PLUSEMU_CLIENT_THEMES=liquid-glass,cyberpunk run_update --themes
[[ $(choices) == '["cyberpunk","liquid-glass","neon"]' && $(saved_off) == aurora,standard && $(standard) == false ]]
[[ $(active) == cyberpunk ]]
cp -a "$HOTEL_ROOT" "$TEST_DIR/before-unknown"
cp "$STATE_FILE" "$TEST_DIR/state-before-unknown"
for value in cyberpunk,nope none ' , '; do
    : > "$TEST_DIR/terminal"
    PLUSEMU_CLIENT_THEMES=$value fails --themes
    diff -r "$TEST_DIR/before-unknown" "$HOTEL_ROOT"
    cmp "$TEST_DIR/state-before-unknown" "$STATE_FILE"
done
PLUSEMU_CLIENT_THEMES=cyberpunk,nope fails --themes
grep -q 'nope' "$TEST_DIR/terminal"
: > "$TEST_DIR/terminal"
PLUSEMU_CLIENT_THEMES=none fails --themes
grep -q 'At least one look must stay on' "$TEST_DIR/terminal"
# A run without a terminal keeps the saved choice.
run_update --themes
[[ $(choices) == '["cyberpunk","liquid-glass","neon"]' && $(saved_off) == aurora,standard && $(standard) == false ]]

# A release that stops shipping a theme takes its folder away, and the owner's theme stays.
make_client_release c6 'cyberpunk:Cyberpunk:neon lights 6'
LATEST_CLIENT=c6
run_update --yes
[[ $(installed) == 'cyberpunk neon' && $(choices) == '["cyberpunk","neon"]' && $(standard) == false ]]
[[ $(ls "$shipped") == cyberpunk ]]
diff -r "$TEST_DIR/neon" "$themes/neon"

# --rollback brings back the standard look setting of the backup and saves it as the choice.
make_client_release c8 'cyberpunk:Cyberpunk:neon lights 8'
LATEST_CLIENT=c8
PLUSEMU_CLIENT_THEMES=all run_update --yes
[[ $(standard) == true && $(saved_off) == aurora ]]
run_update --rollback --yes
[[ $(standard) == false && $(saved_off) == aurora,standard ]]

# A saved choice that leaves no look of this release on brings the standard look back, and the owner is told.
sed -i "s/^CLIENT_THEMES_OFF=.*/CLIENT_THEMES_OFF='cyberpunk,standard'/" "$STATE_FILE"
: > "$TEST_DIR/terminal"
run_update --themes
[[ $(installed) == neon && $(standard) == true && $(saved_off) == cyberpunk ]]
grep -q 'standard look is on again' "$TEST_DIR/terminal"

# ---------------------------------------------------------------- a new install

(
    HOTEL_ROOT=$TEST_DIR/new-hotel VERSIONS_FILE=$TEST_DIR/new-versions.env STATE_FILE=$TEST_DIR/etc/new-hotel.env
    cp "$TEST_DIR/etc/hotel.env" "$STATE_FILE" && sed -i '/^CLIENT_THEMES_OFF=/d' "$STATE_FILE"
    . "$STATE_FILE"
    CLIENT_THEMES_OFF=''
    make_client_release c7 'liquid-glass:Liquid glass:glass 7' 'cyberpunk:Cyberpunk:neon lights 7'
    LATEST_CLIENT=c7
    mkdir -p "$HOTEL_ROOT/emulator"
    printf 'emulator\n' > "$HOTEL_ROOT/emulator/Plus Emulator" && chmod 755 "$HOTEL_ROOT/emulator/Plus Emulator"
    clone() { mkdir -p "$3"; }
    # A cancelled choice leaves no client, so the next run asks again.
    if (PLUSEMU_CLIENT_THEMES=liquid_glass download_releases); then exit 1; fi
    [[ ! -e $HOTEL_ROOT/client && ! -e $HOTEL_ROOT/client-themes ]]
    if grep -qs c7 "$VERSIONS_FILE"; then exit 1; fi
    : > "$TEST_DIR/terminal"
    answer 2
    download_releases
    no_terminal
    asked
    load_installer_files
    derive_settings
    write_client_config
    apply_client_themes "$HOTEL_ROOT/client-themes" "$HOTEL_ROOT/client"
    new_ui=$HOTEL_ROOT/client/configuration/ui-config.json
    [[ $(ls "$HOTEL_ROOT/client/themes") == cyberpunk && $(jq -c '."theme.choices"' "$new_ui") == '["cyberpunk"]' ]]
    [[ $(jq -c '[."theme.standard", ."theme.active"]' "$new_ui") == '[false,"cyberpunk"]' ]]
    [[ $(. "$STATE_FILE" && printf '%s' "$CLIENT_THEMES_OFF") == liquid-glass,standard ]]
    [[ -f $HOTEL_ROOT/client-themes/liquid-glass/theme.json ]]
    # A rerun keeps the choice and asks nothing.
    : > "$TEST_DIR/terminal"
    download_releases
    write_client_config
    apply_client_themes "$HOTEL_ROOT/client-themes" "$HOTEL_ROOT/client"
    if asked; then exit 1; fi
    [[ $(ls "$HOTEL_ROOT/client/themes") == cyberpunk ]]
    [[ $(jq -c '[."theme.standard", ."theme.active"]' "$new_ui") == '[false,"cyberpunk"]' ]]
)

printf 'Bash client theme checks passed\n' >&4
