#!/bin/bash
# Exercise the packaged entry point without starting AppKit or opening a drawer.
set -euo pipefail
unset CDPATH ARCHPREFERENCE
export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C SYSTEM_VERSION_COMPAT=0

fail() { printf 'FAIL %s\n' "$*" >&2; exit 1; }
usage() { echo 'Usage: bash Tests/Compatibility.sh path/to/Tuckbar.app [--arm64-only] [--rosetta]' >&2; exit 64; }

verify_bundle() {
    local plist="$app/Contents/Info.plist" slice file
    [[ -f "$plist" && -f "$exe" && ! -L "$exe" ]] || fail 'Expected a Tuckbar app bundle.'
    [[ $(plutil -extract CFBundleIdentifier raw "$plist") == local.tuckbar.MenuDrawer &&
       $(plutil -extract CFBundleExecutable raw "$plist") == Tuckbar ]] || fail 'Unexpected app identity.'
    version=$(plutil -extract CFBundleShortVersionString raw "$plist")
    build=$(plutil -extract CFBundleVersion raw "$plist")
    [[ $version =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ && $build =~ ^[1-9][0-9]*$ ]] || fail 'Invalid app version.'
    [[ $(plutil -extract LSMinimumSystemVersion raw "$plist") == 12.0 ]] || fail 'Expected a macOS 12.0 minimum.'
    xcode-select -p >/dev/null 2>&1 || fail 'This check needs Xcode Command Line Tools.'
    local slices=(arm64)
    if (( arm64_only )); then
        bash Tools/verify-universal.sh "$app" --arm64-only
    else
        bash Tools/verify-universal.sh "$app"
        slices+=(x86_64)
    fi

    # A pre-1.4 executable would ignore the switch and launch the normal app.
    # Inspect every packaged slice before running any, even on an Intel Mac.
    for slice in "${slices[@]}"; do
        file=$exe
        if (( !arm64_only )); then
            file="$tmp/$slice"
            lipo "$exe" -thin "$slice" -output "$file"
        fi
        grep -aFq -e '--check-compatibility' "$file" ||
            fail "The $slice executable lacks the diagnostic switch. Rebuild Tuckbar first."
    done
}

native_architecture() {
    local cpu translated
    cpu=$(uname -m)
    case "$cpu" in
        arm64) ;;
        x86_64)
            # uname describes the shell. A translated shell still needs the
            # native arm64 slice. Intel kernels can omit this key (-i).
            translated=$(sysctl -in sysctl.proc_translated 2>/dev/null) ||
                fail 'Cannot establish whether the x86_64 shell is native.'
            case "$translated" in
                1) cpu=arm64 ;;
                0|'') ;;
                *) fail 'Unexpected shell translation status.' ;;
            esac ;;
        *) fail "Unexpected architecture $cpu." ;;
    esac
    printf '%s\n' "$cpu"
}

rosetta_installed() {
    # Require the Mac runtime files. RosettaLinux alone is insufficient.
    # Never launch an Intel process to find out whether Rosetta is installed.
    local oah=/Library/Apple/usr/libexec/oah
    [[ -f "$oah/libRosettaRuntime" && -f "$oah/runtime" && -x "$oah/runtime" ]]
}

run_diagnostic() {
    /usr/bin/arch "-$1" "$exe" --check-compatibility
}

check_runtime() {
    local arch=$1 label=$2 report prefix
    run_diagnostic "$arch" > "$tmp/report" || fail "The $label diagnostic could not run."
    IFS= read -r report < "$tmp/report" && cmp -s "$tmp/report" - <<< "$report" ||
        fail "Expected a single diagnostic line for $label."
    prefix="Tuckbar $version ($build) arch=$arch macOS=$full_os mode="
    if [[ "$report" != "${prefix}$mode" && ! ( $mode == hosted && "$report" == "${prefix}mirror" ) ]]; then
        fail "Expected '${prefix}$mode' but received '$report'."
    fi
    printf 'PASS %s  %s\n' "$label" "$report"
    if [[ "$report" == "${prefix}mirror" ]]; then
        printf 'LIMITED %s  Mirror mode leaves original icons visible in the menu bar.\n' "$label" >&2
        # Mirror is expected on 28+. On 27 it signals an unavailable host.
        if [[ $mode == hosted ]]; then result=2; fi
    fi
}

main() {
    local arg path='' arm64_only=0 rosetta=0 app exe version build os major full_os native mode result=0
    for arg in "$@"; do
        case "$arg" in
            --arm64-only) (( !arm64_only )) || usage; arm64_only=1 ;;
            --rosetta) (( !rosetta )) || usage; rosetta=1 ;;
            -*|'') usage ;;
            *) [[ -z "$path" ]] || usage; path=$arg ;;
        esac
    done
    [[ -n "$path" ]] || usage
    app=$(cd -- "$path" && pwd -P) || fail 'Cannot locate the app.'
    cd "$(dirname "${BASH_SOURCE[0]}")/.."
    exe="$app/Contents/MacOS/Tuckbar"
    tmp=$(mktemp -d "${TMPDIR:-/tmp}/tuckbar-compatibility.XXXXXXXX")
    trap 'rm -rf "$tmp"' EXIT
    verify_bundle

    os=$(sw_vers -productVersion)
    [[ $os =~ ^([0-9]+)\.([0-9]+)(\.([0-9]+))?$ ]] || fail "Unexpected macOS version $os."
    major=${BASH_REMATCH[1]}
    full_os="$major.${BASH_REMATCH[2]}.${BASH_REMATCH[4]:-0}"
    (( major >= 12 )) || fail 'Tuckbar requires macOS 12 or later.'
    if (( major < 27 )); then mode=classic
    elif (( major == 27 )); then mode=hosted
    else mode=mirror
    fi
    native=$(native_architecture) || exit 1
    if (( arm64_only )) && [[ $native == x86_64 ]]; then
        fail 'This arm64-only app cannot run on Intel. Use the universal build.'
    fi
    check_runtime "$native" native

    # https://support.apple.com/en-us/102527 limits Rosetta to certain older
    # games from macOS 28. Do not inspect the runtime unless eligible and opted in.
    if (( arm64_only )); then
        echo 'SKIP Rosetta  The arm64-only build has no Intel slice.'
    elif [[ $native == x86_64 ]]; then
        echo 'SKIP Rosetta  The Intel slice already ran natively.'
    elif (( major >= 28 )); then
        echo "SKIP Rosetta  macOS $major does not support Rosetta for Tuckbar."
    elif (( !rosetta )); then
        echo 'SKIP Rosetta  Native check only. Use --rosetta to request an Intel check.'
    elif ! rosetta_installed; then
        echo 'SKIP Rosetta  No installed Mac translation runtime detected.'
    else
        check_runtime x86_64 Rosetta
    fi
    return "$result"
}

# The offline policy tests source these functions and replace all host operations.
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then main "$@"; fi
