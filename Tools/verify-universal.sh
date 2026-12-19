#!/bin/bash
# Check the final bundle without launching either architecture.
set -euo pipefail
export LC_ALL=C
usage() { echo 'Usage: bash Tools/verify-universal.sh Tuckbar.app [--arm64-only]' >&2; exit 64; }
[[ $# == 1 || ( $# == 2 && $2 == --arm64-only ) ]] || usage
[[ -n $1 && $1 != -* ]] || usage
app=$1
exe="$app/Contents/MacOS/Tuckbar"
minimum=$(plutil -extract LSMinimumSystemVersion raw "$app/Contents/Info.plist")
[[ -f "$exe" && -x "$exe" ]] || { echo 'Missing Tuckbar executable or execute permission.' >&2; exit 1; }
actual=$(lipo -archs "$exe")
if [[ ${2:-} == --arm64-only ]]; then
    [[ $actual == arm64 ]] || { echo 'Expected an arm64-only executable.' >&2; exit 1; }
    slices=(arm64)
else
    case "$actual" in
        'arm64 x86_64'|'x86_64 arm64') ;;
        *) echo 'Expected a universal executable with arm64 and x86_64.' >&2; exit 1 ;;
    esac
    slices=(arm64 x86_64)
fi
for arch in "${slices[@]}"; do
    target=$(vtool -arch "$arch" -show-build "$exe" | awk '
        $1 == "platform" { platform = toupper($2) }
        $1 == "minos" { print platform, $2 }
    ')
    if [[ "$target" != "MACOS $minimum" ]]; then
        echo "Expected $arch deployment target MACOS $minimum, found '$target'." >&2
        exit 1
    fi
done
# Keep the release independent of screen recording. Check every slice in the
# actual deliverable, including dynamically named APIs. Ordinary AX images and
# the metadata-only CGWindowListCopyWindowInfo query are intentionally allowed.
if grep -aEq 'ScreenCaptureKit|SCScreenshotManager|SCShareableContent|CG(Preflight|Request)ScreenCaptureAccess|CGWindowListCreateImage|CGDisplay(CreateImage|StreamCreate)|AVCaptureScreenInput|NSScreenCaptureUsageDescription' "$exe" ||
   plutil -extract NSScreenCaptureUsageDescription raw "$app/Contents/Info.plist" >/dev/null 2>&1; then
    echo 'Unexpected screen capture reference in Tuckbar.' >&2
    exit 1
fi
codesign --verify --all-architectures --strict "$app"
printf 'Verified signatures and macOS %s deployment targets for %s.\n' "$minimum" "${slices[*]}"
