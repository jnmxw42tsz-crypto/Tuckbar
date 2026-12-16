#!/bin/bash
# Check the final bundle without launching either architecture.
set -euo pipefail
export LC_ALL=C
app=${1:?Usage: bash Tools/verify-universal.sh Tuckbar.app}
exe="$app/Contents/MacOS/Tuckbar"
minimum=$(plutil -extract LSMinimumSystemVersion raw "$app/Contents/Info.plist")
[[ -f "$exe" && -x "$exe" ]] || { echo 'Missing Tuckbar executable or execute permission.' >&2; exit 1; }
case "$(lipo -archs "$exe")" in
    'arm64 x86_64'|'x86_64 arm64') ;;
    *) echo 'Expected a universal executable with arm64 and x86_64.' >&2; exit 1 ;;
esac
for arch in arm64 x86_64; do
    target=$(vtool -arch "$arch" -show-build "$exe" | awk '
        $1 == "platform" { platform = toupper($2) }
        $1 == "minos" { print platform, $2 }
    ')
    if [[ "$target" != "MACOS $minimum" ]]; then
        echo "Expected $arch deployment target MACOS $minimum, found '$target'." >&2
        exit 1
    fi
done
# Keep the release independent of screen recording. Check both slices in the
# actual deliverable, including dynamically named APIs. Ordinary AX images and
# the metadata-only CGWindowListCopyWindowInfo query are intentionally allowed.
if grep -aEq 'ScreenCaptureKit|SCScreenshotManager|SCShareableContent|CG(Preflight|Request)ScreenCaptureAccess|CGWindowListCreateImage|CGDisplay(CreateImage|StreamCreate)|AVCaptureScreenInput|NSScreenCaptureUsageDescription' "$exe" ||
   plutil -extract NSScreenCaptureUsageDescription raw "$app/Contents/Info.plist" >/dev/null 2>&1; then
    echo 'Unexpected screen capture reference in Tuckbar.' >&2
    exit 1
fi
codesign --verify --all-architectures --strict "$app"
printf 'Verified arm64 and x86_64 signatures and macOS %s deployment targets.\n' "$minimum"
