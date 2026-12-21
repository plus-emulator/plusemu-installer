#!/usr/bin/env bash
# shellcheck disable=SC2034 # the overrides are read by the sourced install.sh functions
# Set up the camera service against fake npm, npx, runuser and systemctl programs, and check what it writes.
set -Eeuo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
TEST_DIR=$(mktemp -d)
trap 'code=$?; if ((code)); then cat "$TEST_DIR/log" "$TEST_DIR/terminal" "$TEST_DIR/calls" >&4 2> /dev/null; fi; rm -rf "$TEST_DIR"' EXIT
trap 'printf "Failed at line %s\n" "$LINENO" >&2' ERR
# shellcheck disable=SC1090
source <(sed '/^main "\$@"$/d' "$ROOT/install.sh")
exec 4>&1
exec 3> "$TEST_DIR/terminal"
exec > "$TEST_DIR/log" 2>&1

HOTEL_ROOT=$TEST_DIR/hotel
CAMERA_ENV=$TEST_DIR/etc/camera.env
CAMERA_BROWSERS=$TEST_DIR/browsers
CAMERA_APPARMOR=$TEST_DIR/apparmor
mkdir -p "$TEST_DIR/fakebin" "$HOTEL_ROOT/emulator/Config" "$HOTEL_ROOT/emulator/CameraRenderer"
for program in npm npx apparmor_parser nginx; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s/calls"\n' "$program" "$TEST_DIR" > "$TEST_DIR/fakebin/$program"
done
# Under `sudo ... | tee`, a child that reads the terminal is stopped for good, so npx must not get the terminal.
printf '#!/usr/bin/env bash\necho "npx $* stdin=$(readlink /proc/self/fd/0)" >> "%s/calls"\n' "$TEST_DIR" > "$TEST_DIR/fakebin/npx"
chmod +x "$TEST_DIR/fakebin/"*
export PATH=$TEST_DIR/fakebin:$PATH
SANDBOX=works
runuser() { echo "runuser $*" >> "$TEST_DIR/calls"; [ "$SANDBOX" = works ]; }
chown() { :; }
install() { if [ "$1" = -d ]; then mkdir -p "${@: -1}"; fi; }
port_answers() { [ "$1" = 3921 ]; }
UNIT_DIR=$TEST_DIR/systemd
mkdir "$UNIT_DIR"
# shellcheck source=tests/services.sh
. "$ROOT/tests/services.sh"
config=$HOTEL_ROOT/emulator/Config/config.json
env_value() { sed -n "s/^$1=//p" "$CAMERA_ENV"; }

# A new hotel gets a camera password and a photo folder that nginx serves.
echo '{"Camera":{"RendererUrl":"http://127.0.0.1:3921/render","Bearer":"","OutputDirectory":"camera"}}' > "$config"
chmod 600 "$config"
camera_settings "$config"
bearer=$(jq -r .Camera.Bearer "$config")
[ "${#bearer}" = 48 ]
[ "$(jq -r .Camera.OutputDirectory "$config")" = "$HOTEL_ROOT/camera" ]
[ "$(jq -r .Camera.RendererUrl "$config")" = http://127.0.0.1:3921/render ]
[ "$(stat -c %a "$config")" = 600 ]

# A rerun or an update keeps them, and the owner's own settings too.
camera_settings "$config"
[ "$(jq -r .Camera.Bearer "$config")" = "$bearer" ]
jq '.Camera.OutputDirectory = "/srv/photos"' "$config" > "$config.new" && mv "$config.new" "$config"
camera_settings "$config"
[ "$(jq -r .Camera.OutputDirectory "$config")" = /srv/photos ]
jq '.Camera.OutputDirectory = "camera"' "$config" > "$config.new" && mv "$config.new" "$config"

# An emulator release without the camera service skips the step.
install_camera
grep -q 'Skipped: this PlusEMU release has no camera service yet' "$TEST_DIR/terminal"
[ ! -e "$CAMERA_ENV" ]

# The service reads the installer's hotel files and the installed client, with the emulator's password.
: > "$TEST_DIR/terminal"
touch "$HOTEL_ROOT/emulator/CameraRenderer/server.mjs"
: > "$TEST_DIR/stdin"
install_camera < "$TEST_DIR/stdin"
grep -q 'Players can take photos (service plusemu-camera)' "$TEST_DIR/terminal"
[ "$(env_value CAMERA_RENDERER_SECRET)" = "$bearer" ]
[ "$(env_value CAMERA_ASSET_LAYOUT)" = hotel-files ]
[ "$(env_value CAMERA_ASSET_ROOT)" = "$HOTEL_ROOT/hotel-files" ]
[ "$(env_value CAMERA_IMAGES_ROOT)" = "$HOTEL_ROOT/hotel-files/c_images" ]
[ "$(env_value CAMERA_MEDIA_ROOT)" = "$HOTEL_ROOT/camera" ]
[ "$(env_value CAMERA_PAGE_ROOT)" = "$HOTEL_ROOT/client" ]
[ "$(env_value CAMERA_UI_CONFIG)" = "$HOTEL_ROOT/client/configuration/ui-config.json" ]
[ "$(env_value CAMERA_CHROMIUM_SANDBOX)" = 1 ]
[ "$(stat -c %a "$CAMERA_ENV")" = 600 ]
grep -qx "WorkingDirectory=$HOTEL_ROOT/emulator/CameraRenderer" "$UNIT_DIR/plusemu-camera.service"
grep -qx "EnvironmentFile=$CAMERA_ENV" "$UNIT_DIR/plusemu-camera.service"
grep -qx 'User=plusemu' "$UNIT_DIR/plusemu-camera.service"
grep -q 'npm ci --omit=dev' "$TEST_DIR/calls"
grep -q 'npx playwright install --with-deps --only-shell chromium stdin=/dev/null' "$TEST_DIR/calls"
grep -q 'systemctl restart plusemu-camera' "$TEST_DIR/calls"

# After an update, the camera runs again with the files of the new emulator. A camera that the owner stopped stays stopped.
: > "$TEST_DIR/calls"
(add_camera_route() { :; }; add_avatar_route() { echo avatars >> "$TEST_DIR/calls"; }; website_avatars() { echo avatars >> "$TEST_DIR/calls"; }
    refresh_camera
    grep -qx avatars "$TEST_DIR/calls"
    grep -q 'systemctl restart plusemu-camera' "$TEST_DIR/calls"
    grep -q 'The camera is running' "$TEST_DIR/terminal"
    systemctl disable --now plusemu-camera
    : > "$CAMERA_ENV"
    : > "$TEST_DIR/calls"
    refresh_camera
    if grep -qx avatars "$TEST_DIR/calls"; then echo 'a stopped camera changed the avatar images'; exit 1; fi
    [ "$(env_value CAMERA_RENDERER_SECRET)" = "$bearer" ]
    [ -e "$TEST_DIR/stopped/plusemu-camera" ] && [ -e "$TEST_DIR/disabled/plusemu-camera" ]
    grep -q 'it stays stopped' "$TEST_DIR/terminal"
    systemctl enable --now plusemu-camera)

# Where Chromium cannot use its sandbox, the service runs without it.
SANDBOX=fails
install_camera
[ "$(env_value CAMERA_CHROMIUM_SANDBOX)" = 0 ]

# A failed setup warns and lets the rest of the install go on.
: > "$TEST_DIR/terminal"
port_answers() { return 1; }
sleep() { :; }
install_camera
grep -q 'The camera could not be set up, so photos do not work yet' "$TEST_DIR/terminal"

# An update to an emulator without the camera service turns the service off.
rm "$HOTEL_ROOT/emulator/CameraRenderer/server.mjs"
: > "$TEST_DIR/calls"
refresh_camera
grep -q 'systemctl disable --now plusemu-camera' "$TEST_DIR/calls"

# A site from an older installer gets the photo route before the hotel files, and keeps the owner's own lines.
NGINX_DIR=$TEST_DIR/nginx
site=$NGINX_DIR/sites-available/hotel.conf
mkdir -p "$NGINX_DIR/sites-available"
cat > "$site" <<'EOF'
server {
    # my own note
    location = /api/badges/leaderboard { proxy_pass http://127.0.0.1:8080; }

    # Furniture, clothes, badges and texts.
    location /hotel-files/ {
        expires 7d;
    }
}
EOF
original=$(cat "$site")
: > "$TEST_DIR/calls"
add_camera_route
grep -qxF '    # my own note' "$site"
grep -qxF '    location /camera/ { return 404; }' "$site"
grep -qxF "        root $HOTEL_ROOT;" "$site"
[ "$(grep -n '/camera/ { return 404' "$site" | cut -d: -f1)" -lt "$(grep -n 'Furniture, clothes' "$site" | cut -d: -f1)" ]
grep -qF '\.png$" {' "$site"
grep -q 'systemctl reload nginx' "$TEST_DIR/calls"
# A second run changes nothing.
routed=$(cat "$site")
add_camera_route
[ "$(cat "$site")" = "$routed" ]
# A site nginx rejects goes back to what it was.
printf '%s\n' "$original" > "$site"
nginx() { [ "$1" != -t ]; }
! add_camera_route
[ "$(cat "$site")" = "$original" ]
unset -f nginx
# A site without the hotel files location is left alone.
printf 'server {\n}\n' > "$site"
! add_camera_route
[ "$(cat "$site")" = "$(printf 'server {\n}')" ]

# --install-camera sets up the camera on an installed hotel, and restarts the emulator only for a new password.
printf '%s\n' "$original" > "$site"
STATE_FILE=$TEST_DIR/etc/hotel.env
LOCK_FILE=$TEST_DIR/lock
LOG=$TEST_DIR/camera.log
printf "LOCAL='no'\n" > "$STATE_FILE"
touch "$HOTEL_ROOT/emulator/Plus Emulator" && chmod +x "$HOTEL_ROOT/emulator/Plus Emulator"
preflight() { :; }
wait_for_emulator() { :; }
port_answers() { [ "$1" = 3921 ]; }
echo '{"Camera":{"Bearer":"","OutputDirectory":"camera"}}' > "$config"
(main --install-camera) && exit 1 # no camera in this emulator release yet
grep -q 'Your PlusEMU version has no camera yet' "$TEST_DIR/terminal"
touch "$HOTEL_ROOT/emulator/CameraRenderer/server.mjs"
: > "$TEST_DIR/calls"
(main --install-camera)
bearer=$(jq -r .Camera.Bearer "$config")
[ "${#bearer}" = 48 ]
[ "$(env_value CAMERA_RENDERER_SECRET)" = "$bearer" ]
grep -q 'systemctl restart plusemu$' "$TEST_DIR/calls"
grep -q 'systemctl restart plusemu-camera' "$TEST_DIR/calls"
grep -qxF '    location /camera/ { return 404; }' "$site"
grep -q 'Players can take photos now' "$TEST_DIR/terminal"
: > "$TEST_DIR/calls"
(main --install-camera)
[ "$(jq -r .Camera.Bearer "$config")" = "$bearer" ]
if grep -q 'systemctl restart plusemu$' "$TEST_DIR/calls"; then echo 'the emulator restarted without a new password'; exit 1; fi
[ "$(grep -c '/camera/ { return 404' "$site")" = 1 ]

printf 'Bash camera checks passed\n' >&4
