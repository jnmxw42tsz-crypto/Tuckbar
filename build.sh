#!/bin/bash
set -euo pipefail
unset CDPATH  # Always use this checkout, even when invoked from its parent.
# Match the release script's input order regardless of the caller's language.
export LC_ALL=C TZ=UTC
cd "$(dirname "$0")"
usage() { echo 'Usage: bash build.sh [output-directory] [--arm64-only]' >&2; exit 64; }
build_dir=''
arm_only=0
for arg in "$@"; do
    case "$arg" in
        --arm64-only) (( !arm_only )) || usage; arm_only=1 ;;
        -*|'') usage ;;
        *) [[ -z "$build_dir" ]] || usage; build_dir=$arg ;;
    esac
done
if (( arm_only )); then
    build_dir=${build_dir:-"$PWD/build/arm64"}
    slices=(arm64)
else
    build_dir=${build_dir:-"$PWD/build"}
    slices=(arm64 x86_64)
fi
bundle_id=local.tuckbar.MenuDrawer
if [[ "$(plutil -extract CFBundleIdentifier raw Resources/Info.plist)" != "$bundle_id" ]]; then
    echo "Unexpected Tuckbar bundle identifier. Check Resources/Info.plist." >&2
    exit 1
fi
mkdir -p "$build_dir"
stage="$(mktemp -d "$build_dir/.tuckbar.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
cache="${CLANG_MODULE_CACHE_PATH:-${TMPDIR:-/tmp}/tuckbar-module-cache}"
app="$stage/Tuckbar.app"
contents="$app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"
cp Resources/Info.plist "$contents/Info.plist"
plutil -lint "$contents/Info.plist"
if [[ -f LICENSE ]]; then
    cp LICENSE "$contents/Resources/LICENSE"
fi
for locale in Resources/*.lproj; do
    plutil -lint "$locale/InfoPlist.strings"
    cp -R "$locale" "$contents/Resources/"
done
# Only the icon generator runs on the build host. All shipped slices use
# the exact deployment target that Launch Services reads from the bundle.
minimum=$(plutil -extract LSMinimumSystemVersion raw "$contents/Info.plist")
flags=(-swift-version 5 -module-cache-path "$cache" -warnings-as-errors)
xcrun swiftc "${flags[@]}" -target "$(uname -m)-apple-macosx$minimum" Tools/MakeIcon.swift -o "$stage/MakeIcon"
"$stage/MakeIcon" "$stage/Tuckbar.iconset" "$contents/Resources/Tuckbar.icns"
for arch in "${slices[@]}"; do
    target="$arch-apple-macosx$minimum"
    mkdir "$stage/$arch"
    xcrun clang -fobjc-arc -target "$target" -Wall -Wextra -Werror -O2 \
        -c Sources/MenuVisibility.m -o "$stage/$arch/MenuVisibility.o"
    xcrun swiftc "${flags[@]}" -target "$target" -parse-as-library -O -whole-module-optimization \
        -import-objc-header Sources/MenuVisibility.h Sources/*.swift "$stage/$arch/MenuVisibility.o" \
        -o "$stage/$arch/Tuckbar"
done
if (( arm_only )); then
    cp "$stage/arm64/Tuckbar" "$contents/MacOS/Tuckbar"
else
    lipo -create "$stage/arm64/Tuckbar" "$stage/x86_64/Tuckbar" -output "$contents/MacOS/Tuckbar"
fi
# A regular build is always local. Only Tools/release.sh can request Developer ID signing.
codesign --force --sign - --identifier "$bundle_id" "$app"
if (( arm_only )); then
    bash Tools/verify-universal.sh "$app" --arm64-only
else
    bash Tools/verify-universal.sh "$app"
fi
if [[ -e "$build_dir/Tuckbar.app" ]]; then
    if [[ "$(plutil -extract CFBundleIdentifier raw "$build_dir/Tuckbar.app/Contents/Info.plist")" != "$bundle_id" ]]; then
        echo "The destination contains an unrelated application." >&2
        exit 1
    fi
    mv "$build_dir/Tuckbar.app" "$stage/previous.app"
fi
if ! mv "$app" "$build_dir/Tuckbar.app"; then
    if [[ -d "$stage/previous.app" ]]; then mv "$stage/previous.app" "$build_dir/Tuckbar.app"; fi
    exit 1
fi
printf 'Built %s/Tuckbar.app\n' "$build_dir"
