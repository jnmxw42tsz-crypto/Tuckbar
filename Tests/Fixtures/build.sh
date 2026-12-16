#!/bin/bash
set -euo pipefail
unset CDPATH
src="$(cd "$(dirname "$0")" && pwd)"
out="${1:-$(mktemp -d "${TMPDIR:-/tmp}/tuckbar-fixture.XXXXXXXX")}"
id=local.tuckbar.StatusFixture
case "${2:-}" in
    "") ;;
    delayed) id="$id.delayed" ;;
    *) echo "Usage: build.sh [output-directory] [delayed]" >&2; exit 2 ;;
esac
mkdir -p "$out"
out="$(cd "$out" && pwd)"
if [[ -e "$out/TuckbarStatusFixture.app" ]]; then
    echo "Choose a fresh fixture output directory." >&2
    exit 1
fi
stage="$(mktemp -d "$out/.fixture.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/TuckbarStatusFixture.app"
mkdir -p "$app/Contents/MacOS"
cp "$src/Info.plist" "$app/Contents/"
plutil -replace CFBundleIdentifier -string "$id" "$app/Contents/Info.plist"
exe="Contents/MacOS/TuckbarStatusFixture"
minimum=$(plutil -extract LSMinimumSystemVersion raw "$app/Contents/Info.plist")
xcrun swiftc -swift-version 5 -parse-as-library -warnings-as-errors \
    -module-cache-path "${CLANG_MODULE_CACHE_PATH:-${TMPDIR:-/tmp}/tuckbar-module-cache}" \
    -target "$(uname -m)-apple-macosx$minimum" "$src/StatusFixture.swift" -o "$app/$exe"
codesign --sign - --force --identifier "$id" "$app"
codesign --verify --strict "$app"
mv "$app" "$out/"
printf '%s\n' "$out/TuckbarStatusFixture.app/$exe"
