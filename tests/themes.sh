#!/usr/bin/env bash
# Build the website themes against fake npm and mariadb programs, and check which builds run.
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

cms=$TEST_DIR/cms
mkdir -p "$TEST_DIR/fakebin" "$cms/resources/themes/atom" "$cms/resources/themes/dusk" "$cms/resources/themes/official" "$cms/resources/themes/custom"
printf '{"scripts": {"build:atom": "x", "build:dusk": "x", "build:official": "x"}}\n' > "$cms/package.json"
printf '#!/usr/bin/env bash\necho "npm $*" >> "%s/calls"\n[ "$2" != "build:${FAIL_THEME:-none}" ]\n' "$TEST_DIR" > "$TEST_DIR/fakebin/npm"
printf '#!/usr/bin/env bash\ncat "%s/db-answer"\n' "$TEST_DIR" > "$TEST_DIR/fakebin/mariadb"
chmod +x "$TEST_DIR/fakebin/"*
export PATH=$TEST_DIR/fakebin:$PATH

builds() { grep '^npm run' "$TEST_DIR/calls" | paste -sd ' ' -; }

# Every theme with a build script gets built, so any of them can be switched on in housekeeping.
# The active theme comes last: older websites share one build folder, and the last build wins it.
: > "$TEST_DIR/calls"
(cd "$cms" && build_website_themes official)
[ "$(builds)" = "npm run build:atom npm run build:dusk npm run build:official" ] || { echo "unexpected builds: $(builds)"; exit 1; }

: > "$TEST_DIR/calls"
(cd "$cms" && build_website_themes atom)
[ "$(builds)" = "npm run build:dusk npm run build:official npm run build:atom" ] || { echo "unexpected builds: $(builds)"; exit 1; }

# A theme that fails to build only warns, so the active theme still gets built.
: > "$TEST_DIR/calls"
(cd "$cms" && FAIL_THEME=official build_website_themes dusk)
[ "$(builds)" = "npm run build:atom npm run build:official npm run build:dusk" ] || { echo "unexpected builds: $(builds)"; exit 1; }
grep -q 'official' "$TEST_DIR/terminal" || { echo "expected a warning about the official theme"; exit 1; }

# The active theme must build, or the website cannot show its pages.
if (cd "$cms" && FAIL_THEME=dusk build_website_themes dusk); then echo "expected a failed active theme to stop the installer"; exit 1; fi

# The installer asks for the theme by number or name. Enter keeps dusk.
TTY=/dev/stdin
pick() { printf '%s\n' "$@" | { HOTEL_THEME=''; select_theme > /dev/null; printf '%s' "$HOTEL_THEME"; }; }
[ "$(pick 1)" = atom ] || { echo "1 should pick atom"; exit 1; }
[ "$(pick 2)" = dusk ] || { echo "2 should pick dusk"; exit 1; }
[ "$(pick 3)" = official ] || { echo "3 should pick official"; exit 1; }
[ "$(pick Official)" = official ] || { echo "a theme name should pick that theme"; exit 1; }
[ "$(pick '')" = dusk ] || { echo "Enter should keep dusk"; exit 1; }
[ "$(pick 7 3)" = official ] || { echo "an unknown answer should ask again"; exit 1; }
[ "$(PLUSEMU_THEME=3 pick 1)" = official ] || { echo "PLUSEMU_THEME should answer the question"; exit 1; }
if (PLUSEMU_THEME=purple pick 1); then echo "an unknown PLUSEMU_THEME should stop the installer"; exit 1; fi
# An unattended run without a terminal keeps dusk.
TTY=$TEST_DIR/missing
HOTEL_THEME=''; select_theme
[ "$HOTEL_THEME" = dusk ] || { echo "an unattended run should keep dusk"; exit 1; }

# A new website gets the chosen theme. A finished one keeps the theme its owner chose in housekeeping.
echo 0 > "$TEST_DIR/db-answer"
[ "$(HOTEL_THEME=official atom_theme_option)" = "--theme=official" ] || { echo "a new website should get the chosen theme"; exit 1; }
[ "$(HOTEL_THEME='' atom_theme_option)" = "--theme=dusk" ] || { echo "a new website without a choice should start on dusk"; exit 1; }
echo 1 > "$TEST_DIR/db-answer"
[ -z "$(HOTEL_THEME=official atom_theme_option)" ] || { echo "a finished website should keep its theme"; exit 1; }

echo "themes: ok" >&4
