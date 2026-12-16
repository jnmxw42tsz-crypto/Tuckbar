#!/bin/bash
# Exercise the packaged entry point without starting AppKit or opening a drawer.
set -euo pipefail
unset CDPATH ARCHPREFERENCE
export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C SYSTEM_VERSION_COMPAT=0

fail() { printf 'FAIL %s\n' "$*" >&2; exit 1; }
[[ $# == 1 ]] || { echo 'Usage: bash Tests/Compatibility.sh path/to/Tuckbar.app' >&2; exit 64; }
app=$(cd -- "$1" && pwd -P) || fail 'Cannot locate the app.'
cd "$(dirname "$0")/.."
plist="$app/Contents/Info.plist"
exe="$app/Contents/MacOS/Tuckbar"
[[ -f "$plist" && -f "$exe" && ! -L "$exe" ]] || fail 'Expected a Tuckbar app bundle.'
[[ $(plutil -extract CFBundleIdentifier raw "$plist") == local.tuckbar.MenuDrawer &&
   $(plutil -extract CFBundleExecutable raw "$plist") == Tuckbar ]] || fail 'Unexpected app identity.'
version=$(plutil -extract CFBundleShortVersionString raw "$plist")
build=$(plutil -extract CFBundleVersion raw "$plist")
[[ $version =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ && $build =~ ^[1-9][0-9]*$ ]] || fail 'Invalid app version.'
[[ $(plutil -extract LSMinimumSystemVersion raw "$plist") == 12.0 ]] || fail 'Expected a macOS 12.0 minimum.'
xcode-select -p >/dev/null 2>&1 || fail 'This check needs Xcode Command Line Tools.'
bash Tools/verify-universal.sh "$app"

# A pre-1.4 executable would ignore the switch and launch the normal app.
# Check both slices before running either, including on a native Intel Mac.
tmp=$(mktemp -d "${TMPDIR:-/tmp}/tuckbar-compatibility.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
for slice in arm64 x86_64; do
    lipo "$exe" -thin "$slice" -output "$tmp/$slice"
    grep -aFq -e '--check-compatibility' "$tmp/$slice" ||
        fail "The $slice executable lacks the diagnostic switch. Rebuild Tuckbar first."
done

os=$(sw_vers -productVersion)
[[ $os =~ ^([0-9]+)\.([0-9]+)(\.([0-9]+))?$ ]] || fail "Unexpected macOS version $os."
major=${BASH_REMATCH[1]}
full_os="$major.${BASH_REMATCH[2]}.${BASH_REMATCH[4]:-0}"
(( major >= 12 )) || fail 'Tuckbar requires macOS 12 or later.'
mode=classic
if (( major >= 27 )); then mode=hosted; fi
result=0

check_runtime() {
    local arch=$1 label=$2 report prefix
    /usr/bin/arch "-$arch" "$exe" --check-compatibility > "$tmp/report" ||
        fail "The $label diagnostic could not run."
    IFS= read -r report < "$tmp/report" && cmp -s "$tmp/report" - <<< "$report" ||
        fail "Expected a single diagnostic line for $label."
    prefix="Tuckbar $version ($build) arch=$arch macOS=$full_os mode="
    if [[ "$report" == "${prefix}$mode" ]]; then
        printf 'PASS %s  %s\n' "$label" "$report"
    elif [[ $mode == hosted && "$report" == "${prefix}mirror" ]]; then
        printf 'LIMITED %s  %s\n' "$label" "$report" >&2
        echo 'The hosted interface is unavailable. The second row can run without hiding icons.' >&2
        result=2
    else
        fail "Expected '${prefix}$mode' but received '$report'."
    fi
}

# A translated shell identifies itself as x86_64 on an Apple silicon Mac.
native=$(uname -m)
translated=$(sysctl -in sysctl.proc_translated 2>/dev/null || true)
if [[ $translated == 1 ]]; then native=arm64; fi
[[ $native == arm64 || $native == x86_64 ]] || fail "Unexpected architecture $native."
check_runtime "$native" native
if [[ $native == arm64 ]]; then
    # The oah directory alone can contain only RosettaLinux. Never probe an
    # absent Mac runtime by attempting to start an Intel process.
    if [[ $translated == 1 || ( $major -le 27 && -s /Library/Apple/usr/libexec/oah/libRosettaRuntime ) ]]; then
        check_runtime x86_64 Rosetta
    else
        echo 'SKIP Rosetta  No installed Mac translation runtime detected.'
    fi
fi
exit "$result"
