#!/usr/bin/env bash
set -Eeuo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck disable=SC1090
source <(sed '/^main "\$@"$/d' "$root/install.sh")

# Stop at the first installer operation, before any system or hotel changes.
preflight() { exit 42; }
camera_main() { exit 43; }
air_main() { exit 44; }
language_main() { exit 45; }
client_themes_main() { exit 46; }
manager_main() { exit 47; }
remote_database_main() { exit 48; }
# shellcheck disable=SC2034
STATE_FILE=$root/install.sh

expect_status() {
    local expected=$1 status=0
    shift
    (main "$@") > /dev/null 3>&1 || status=$?
    if [ "$status" != "$expected" ]; then
        echo "install.sh $* returned $status, expected $expected" >&2
        exit 1
    fi
}

for action in --rollback --rust --install-camera --with-air --themes --language=nl --website-theme=official --install-manager --update-manager --setup-backups; do
    expect_status 1 update --check "$action"
    expect_status 1 update "$action" --check
    expect_status 1 update --assets "$action"
done
expect_status 1 update --language de --check
expect_status 1 update --language --check
expect_status 1 update --language de --themes
expect_status 1 update --website-theme
expect_status 1 update --website-theme --yes
expect_status 1 update --website-theme habbo
expect_status 1 update --website-theme official --themes
expect_status 1 --website-theme official
expect_status 1 update --rust --rollback --yes
expect_status 1 update --with-air --unknown
expect_status 1 --install-camera --local
expect_status 1 --local --install-camera
expect_status 1 --remote-database off --rust
expect_status 42 update --check --assets --yes
expect_status 42 update --with-assets --check
expect_status 42 update --rust --yes
expect_status 42 update --website-theme official --yes
expect_status 42 update --website-theme=Dusk
expect_status 42 --local --rust --with-air --language nl
expect_status 43 --install-camera
expect_status 44 update --with-air
expect_status 45 update --language nl
expect_status 46 update --themes
expect_status 47 update --install-manager
expect_status 48 --remote-database off
echo 'Installer command checks passed.'
