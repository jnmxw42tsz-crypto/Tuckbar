#!/bin/bash
# Exercise the real argument, slice, host and report checks entirely offline.
# No executable is created, no app starts, and no Rosetta service is queried.
set -euo pipefail
unset CDPATH
here=$(cd "$(dirname "$0")" && pwd -P)
source "$here/Compatibility.sh"
fixture_version=$(plutil -extract CFBundleShortVersionString raw "$here/../Resources/Info.plist")
fixture_build=$(plutil -extract CFBundleVersion raw "$here/../Resources/Info.plist")
work=$(mktemp -d "${TMPDIR:-/tmp}/tuckbar-policy.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
bundle="$work/Test App.app"
mkdir -p "$bundle/Contents/MacOS"
touch "$bundle/Contents/Info.plist"
echo '--check-compatibility' > "$bundle/Contents/MacOS/Tuckbar"

plutil() {
    case "$2" in
        CFBundleIdentifier) echo local.tuckbar.MenuDrawer ;;
        CFBundleExecutable) echo Tuckbar ;;
        CFBundleShortVersionString) echo "$fixture_version" ;;
        CFBundleVersion) echo "$fixture_build" ;;
        LSMinimumSystemVersion) echo 12.0 ;;
        *) fail 'Unknown plist field' ;;
    esac
}
xcode-select() { :; }
bash() {
    [[ $1 == Tools/verify-universal.sh && $2 == "$app" && $# -le 3 ]] || fail 'Wrong bundle check.'
    echo "verify ${3:-universal}" >> "$work/log"
    if [[ $invalid_bundle == yes ]]; then echo 'Rejected bundle'; return 1; fi
}
lipo() {
    [[ $1 == "$exe" && $2 == -thin && $4 == -output ]] || fail 'Unexpected lipo arguments.'
    echo "inspect $3" >> "$work/log"
    if [[ $3 == "$missing_switch" ]]; then : > "$5"; else cp "$1" "$5"; fi
}
sw_vers() { echo "${short_os:-$fixture_os}"; }
uname() { echo "$fixture_cpu"; }
sysctl() {
    [[ "$*" == '-in sysctl.proc_translated' ]] || fail 'Unexpected sysctl.'
    [[ $fixture_translation != error ]] || return 1
    echo "$fixture_translation"
}
rosetta_installed() {
    echo 'check installation' >> "$work/log"
    [[ $installed == yes ]]
}
run_diagnostic() {
    echo "run $1" >> "$work/log"
    echo "Tuckbar $fixture_version ($fixture_build) arch=$1 macOS=$fixture_os mode=$reported_mode"
    if [[ $extra_line == yes ]]; then echo 'unexpected line'; fi
}

checks=0
missing_switch=''
extra_line=no
short_os=''
invalid_bundle=no
simulate() {
    local expected_status=$1 expected_message=$2 expected_calls=$3 status
    shift 3
    : > "$work/log"
    set +e
    (set -e; main "$@") > "$work/output" 2>&1
    status=$?
    set -e
    if [[ $status != "$expected_status" || $(paste -sd ',' "$work/log") != "$expected_calls" ]] ||
       ! grep -Fq "$expected_message" "$work/output"; then
        cat "$work/output" "$work/log" >&2
        fail "macOS $fixture_os / $fixture_cpu / $* expected status $expected_status, '$expected_message', '$expected_calls'. Got status $status."
    fi
    checks=$((checks + 1))
}
universal='verify universal,inspect arm64,inspect x86_64'
arm="$universal,run arm64"
intel="$universal,run x86_64"
thin='verify --arm64-only'
fixture_cpu=arm64
fixture_translation=0
fixture_os=27.2.1
reported_mode=hosted
installed=yes
simulate 0 'SKIP Rosetta  Native check only' "$arm" "$bundle"
simulate 0 'PASS Rosetta' "$arm,check installation,run x86_64" --rosetta "$bundle"
installed=no
simulate 0 'SKIP Rosetta  No installed' "$arm,check installation" "$bundle" --rosetta
simulate 0 'SKIP Rosetta  The arm64-only' "$thin,run arm64" "$bundle" --arm64-only --rosetta
reported_mode=mirror
simulate 2 'LIMITED native' "$arm" "$bundle"
grep -q '^PASS native ' "$work/output"
fixture_os=28.0.0
installed=yes
simulate 0 'SKIP Rosetta  macOS 28' "$arm" "$bundle" --rosetta
grep -q '^PASS native ' "$work/output"
grep -q '^LIMITED native ' "$work/output"
short_os=28.0
simulate 0 'SKIP Rosetta  macOS 28' "$arm" "$bundle"
short_os=''
simulate 0 'LIMITED native' "$thin,run arm64" --arm64-only "$bundle"
reported_mode=hosted
simulate 1 'FAIL Expected' "$arm" "$bundle"
reported_mode=mirror
fixture_os=29.1.0
simulate 0 'SKIP Rosetta  macOS 29' "$arm" --rosetta "$bundle"
fixture_cpu=x86_64
fixture_translation=1
simulate 0 'SKIP Rosetta  macOS 29' "$arm" "$bundle" --rosetta
fixture_os=26.7.0
reported_mode=classic
simulate 0 'PASS native' "$arm" "$bundle"
fixture_translation=''
simulate 0 'SKIP Rosetta  The Intel slice already ran natively' "$intel" "$bundle" --rosetta
simulate 1 'cannot run on Intel' "$thin" --arm64-only "$bundle"
fixture_translation=error
simulate 1 'Cannot establish' "$universal" "$bundle"
fixture_cpu=arm64
fixture_os=12.0.0
simulate 0 'PASS native' "$arm" "$bundle"
extra_line=yes
simulate 1 'Expected a single diagnostic line' "$arm" "$bundle"
extra_line=no
missing_switch=x86_64
simulate 1 'lacks the diagnostic switch' "$universal" "$bundle"
invalid_bundle=yes
simulate 1 'Rejected bundle' 'verify universal' "$bundle"
simulate 1 'Rejected bundle' "$thin" "$bundle" --arm64-only
simulate 64 'Usage' '' "$bundle" --rosetta --rosetta
simulate 64 'Usage' '' "$bundle" --unknown
echo "$checks offline compatibility policy checks passed."
