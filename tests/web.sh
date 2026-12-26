#!/usr/bin/env bash
# shellcheck disable=SC2034 # the overrides are read by the sourced install.sh functions
# Write the nginx site against fake nginx, systemctl and curl programs, and check what it serves.
set -Eeuo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
TEST_DIR=$(mktemp -d)
trap 'code=$?; if ((code)); then cat "$TEST_DIR/log" "$TEST_DIR/terminal" "$TEST_DIR/fake/calls" >&4 2> /dev/null; fi; rm -rf "$TEST_DIR"' EXIT
trap 'printf "Failed at line %s\n" "$LINENO" >&2' ERR
# shellcheck disable=SC1090
source <(sed '/^main "\$@"$/d' "$ROOT/install.sh")
exec 4>&1
exec 3> "$TEST_DIR/terminal"
exec > "$TEST_DIR/log" 2>&1

export FAKE_DIR=$TEST_DIR/fake
NGINX_DIR=$TEST_DIR/nginx
REAL_IP_CONF=$NGINX_DIR/conf.d/cloudflare-real-ip.conf
SSL_DIR=$TEST_DIR/ssl
HOTEL_ROOT=$TEST_DIR/hotel
SITE=$NGINX_DIR/sites-available/hotel.conf
UNIT_DIR=$TEST_DIR/systemd
mkdir -p "$UNIT_DIR" "$TEST_DIR/fakebin" "$FAKE_DIR" "$NGINX_DIR/conf.d" "$NGINX_DIR/sites-available" "$NGINX_DIR/sites-enabled"
for program in systemctl ufw chown; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "$FAKE_DIR/calls"\n' "$program" > "$TEST_DIR/fakebin/$program"
done
printf '#!/usr/bin/env bash\necho "nginx $*" >> "$FAKE_DIR/calls"\nif [ "$1" = -v ]; then echo "nginx version: nginx/1.26.3" >&2; fi\nif [ "$1" = -t ] && [ -f "$FAKE_DIR/nginx-rejects" ]; then exit 1; fi\n' > "$TEST_DIR/fakebin/nginx"
printf '#!/usr/bin/env bash\necho "curl $*" >> "$FAKE_DIR/calls"\nexit 7\n' > "$TEST_DIR/fakebin/curl"
chmod +x "$TEST_DIR/fakebin/"*
export PATH=$TEST_DIR/fakebin:$PATH
configure_firewall() { echo 'configure_firewall' >> "$FAKE_DIR/calls"; }
configure_remote_database() { echo 'configure_remote_database' >> "$FAKE_DIR/calls"; }

expect_site() { grep -qxF -- "$1" "$SITE" || { echo "expected in the site: $1"; cat "$SITE"; exit 1; }; }
game_block() { sed -n "\#location = $1 {#,\#^    }#p" "$SITE"; }
expect_game() { grep -qxF -- "$1" <<< "$(game_block "$2")" || { echo "expected in the game connection: $1"; game_block "$2"; exit 1; }; }
run_web() { : > "$FAKE_DIR/calls"; : > "$TEST_DIR/terminal"; derive_settings; configure_web; }

DOMAIN=example.com GUIDE_TOKEN=guidetoken12

# The game connection on the hotel's own name: nginx hands the visitor's address to the emulator.
WS_URL=wss://example.com/ws
run_web
expect_game '        if ($http_origin != "https://example.com") { return 403; }' /ws
expect_game '        proxy_pass http://127.0.0.1:2096;' /ws
expect_game '        proxy_set_header X-Real-IP $remote_addr;' /ws
expect_game '        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;' /ws
# Behind Cloudflare, $remote_addr is the visitor only because nginx restores it first.
grep -qx 'real_ip_header CF-Connecting-IP;' "$REAL_IP_CONF"
expect_site '    server_name example.com;'
expect_site '    listen 443 ssl;'
# Camera photos and room thumbnails come from the emulator's photo folder; nothing else under /camera/ is served.
expect_site '    location ~ "^/camera/(?:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}(?:_small)?|thumbnail/[0-9]+)\.png$" {'
expect_site "        root $HOTEL_ROOT;"
expect_site '        try_files $uri =404;'
expect_site '    location /camera/ { return 404; }'
# Browsers check the client's start page, settings, plugins and themes on each load, so a changed file reaches players on the next load.
expect_site '        location ~ ^/client/(index\.html|configuration/|plugins/|themes/) { expires -1; }'
# Avatar images come from the avatar folder; a missing one is drawn by the camera service.
expect_site '    location /avatars/ {'
expect_site '        try_files $uri @avatar;'
expect_site '    location @avatar_missing {'
# Built website files never change under the same name, so browsers keep them for a year; images and fonts for a day.
grep -A3 -xF '    location /build/ {' "$SITE" | grep -qxF '        expires 1y;'
grep -A3 -xF '    location /assets/ {' "$SITE" | grep -qxF '        expires 1d;'
grep -q 'zone=plusemu_avatars' "$NGINX_DIR/conf.d/plusemu-limits.conf"
[ -L "$NGINX_DIR/sites-enabled/hotel.conf" ]
grep -qx 'configure_firewall' "$FAKE_DIR/calls"
grep -qx 'configure_remote_database' "$FAKE_DIR/calls"

# A game address of its own gets its own server with the same headers.
WS_URL=wss://ws.example.com/game
run_web
expect_site '    server_name ws.example.com;'
expect_game '        proxy_set_header X-Real-IP $remote_addr;' /game
expect_game '        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;' /game

# An update gives the PHP website of an older site these rules once, with its connection limit, and leaves a Rust website alone.
php_site() { printf '%s\n' 'server {' '    location /housekeeping {' '    }' '' '    location / {' "$1" '        try_files $uri $uri/ /index.php?$query_string;' '    }' '    location ~ /\.(?!well-known) { deny all; }' '}' > "$SITE"; }
php_site '        limit_conn plusemu_conn 50;'
: > "$FAKE_DIR/calls"
add_website_cache_rule
grep -A3 -xF '    location /build/ {' "$SITE" | grep -qxF '        expires 1y;'
grep -A3 -xF '    location /assets/ {' "$SITE" | grep -qxF '        expires 1d;'
grep -A1 -xF '    location /assets/ {' "$SITE" | grep -qxF '        limit_conn plusemu_conn 50;'
[ "$(sed -n '/location \/assets\//,$p' "$SITE" | grep -cxF '    location / {')" = 1 ]
grep -qx 'systemctl reload nginx' "$FAKE_DIR/calls"
add_website_cache_rule
[ "$(grep -cxF '    location /build/ {' "$SITE")" = 1 ]
# The switch to the Rust website then replaces them along with the rest of the PHP part.
use_rust_website
[ "$(grep -cxF '    location /build/ {' "$SITE")" = 0 ]
[ "$(grep -cxF '    location /assets/ {' "$SITE")" -le 1 ]
# A site without the connection limit zone gets the rules without the limit.
php_site ''
add_website_cache_rule
if grep -A1 -xF '    location /assets/ {' "$SITE" | grep -qF limit_conn; then echo 'a limit without its zone'; exit 1; fi
# A Rust website, a site from the first installers without a housekeeping block, and a site nginx refuses stay as they were.
for kind in rust first refused; do
    php_site ''
    case $kind in
        rust) printf '%s\n' "$RUST_WEBSITE_MARK" >> "$SITE" ;;
        first) sed -i '/location \/housekeeping {/,/^    }$/d' "$SITE" ;;
        refused) touch "$FAKE_DIR/nginx-rejects" ;;
    esac
    cp "$SITE" "$TEST_DIR/site-before"
    add_website_cache_rule || [ "$kind" = refused ]
    cmp "$SITE" "$TEST_DIR/site-before"
    rm -f "$FAKE_DIR/nginx-rejects"
done

# An update lets the web server save logos on a hotel whose installer made no logo folder.
: > "$FAKE_DIR/calls"
refresh_installed_hotel
[ -d "$HOTEL_ROOT/cms/public/assets/images/generated-logos" ]
grep -qxF "chown www-data:www-data $HOTEL_ROOT/cms/public/assets/images/generated-logos" "$FAKE_DIR/calls"

# An update lets the emulator survive the end of one of its processes, once and without a restart.
printf '[Unit]\nDescription=PlusEMU hotel emulator\n\n[Service]\nUser=plusemu\nRestart=always\n' > "$UNIT_DIR/plusemu.service"
: > "$FAKE_DIR/calls"
refresh_installed_hotel
refresh_installed_hotel
[ "$(sed -n '/^\[Service\]$/,$p' "$UNIT_DIR/plusemu.service")" = $'[Service]\nOOMPolicy=continue\nUser=plusemu\nRestart=always' ]
[ "$(grep -c '^systemctl' "$FAKE_DIR/calls")" = 1 ]
grep -qx 'systemctl daemon-reload' "$FAKE_DIR/calls"
# A service file without a place for the setting gives a warning.
printf '[Unit]\n' > "$UNIT_DIR/plusemu.service"
: > "$TEST_DIR/terminal"
refresh_installed_hotel
grep -q 'Could not add OOMPolicy=continue' "$TEST_DIR/terminal"
# An owner's own choice stays.
printf '[Service]\nOOMPolicy=stop\n' > "$UNIT_DIR/plusemu.service"
refresh_installed_hotel
[ "$(cat "$UNIT_DIR/plusemu.service")" = $'[Service]\nOOMPolicy=stop' ]

printf 'Bash web server checks passed\n' >&4
