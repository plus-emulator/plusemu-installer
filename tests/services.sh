# shellcheck shell=bash
# A systemctl for the tests. Every service runs and starts with the server, until something stops or disables it.
# BROKEN_SERVICES do not start, UNENABLED_SERVICES cannot be set to start with the server, and the state of UNREADABLE_SERVICES cannot be read. The calls that change something go to $TEST_DIR/calls.
mkdir -p "$TEST_DIR/stopped" "$TEST_DIR/disabled"
BROKEN_SERVICES='' UNENABLED_SERVICES='' UNREADABLE_SERVICES=''
systemctl() {
    local action=$1 arg now=0 code=0 services=()
    for arg in "${@:2}"; do
        case $arg in
            --now) now=1 ;;
            -*) ;;
            *) services+=("$arg") ;;
        esac
    done
    if [[ $action == @(show|is-active) && " $UNREADABLE_SERVICES " == *" ${services[-1]} "* ]]; then echo 'Failed to connect to bus' >&2; return 1; fi
    case $action in
        show) echo 4321; return 0 ;;
        is-active)
            if [ -e "$TEST_DIR/stopped/${services[0]}" ]; then echo inactive; return 3; fi
            echo active
            return 0 ;;
        is-enabled)
            if [ -e "$TEST_DIR/disabled/${services[0]}" ]; then echo disabled; return 1; fi
            echo enabled
            return 0 ;;
    esac
    printf 'systemctl %s\n' "$*" >> "$TEST_DIR/calls"
    for arg in "${services[@]}"; do
        case $action in
            enable) if [[ " $UNENABLED_SERVICES " == *" $arg "* ]]; then code=1; else rm -f "$TEST_DIR/disabled/$arg"; fi ;;
            disable) touch "$TEST_DIR/disabled/$arg" ;;
        esac
        case $action-$now in
            stop-* | disable-1)
                if [ ! -e "$TEST_DIR/stopped/$arg" ]; then
                    touch "$TEST_DIR/stopped/$arg"
                    if [ "$arg" = plusemu ] && declare -F emulator_stops > /dev/null; then emulator_stops; fi
                fi ;;
            start-* | restart-* | enable-1)
                if [[ " $BROKEN_SERVICES " == *" $arg "* ]]; then touch "$TEST_DIR/stopped/$arg"; code=1; else rm -f "$TEST_DIR/stopped/$arg"; fi ;;
        esac
    done
    return "$code"
}
service_runs() { [ ! -e "$TEST_DIR/stopped/$1" ]; }
# The hotels in the tests have no camera.
stopped_services() { ls -I plusemu-camera "$TEST_DIR/stopped"; }
disabled_services() { ls -I plusemu-camera "$TEST_DIR/disabled"; }
# The tables of a hotel that a backup must have, as mariadb-dump writes them.
# shellcheck disable=SC2016 # the backticks are SQL
hotel_tables() { printf 'CREATE TABLE `%s` (\n  id INT\n);\n' users rooms items furniture; }
