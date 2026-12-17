#!/usr/bin/env bash
set -Eeuo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck disable=SC1090
source <(sed '/^main "\$@"$/d' "$root/install.sh")
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
exec 3> "$dir/terminal"

# shellcheck disable=SC2034
TOTAL_STEPS=4
for action in Download Install Start Check; do
    step "$action" >> "$dir/log"
done
grep -qF '[#####---------------] [1/4]' "$dir/terminal"
grep -qF '[##########----------] [2/4]' "$dir/terminal"
grep -qF '[####################] [4/4]' "$dir/terminal"
grep -qF '[4/4] Check' "$dir/log"
if grep -q $'\e' "$dir/log"; then exit 1; fi
echo 'Step progress passed.'
