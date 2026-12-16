#!/bin/bash
# Build both isolated helpers and print the target executable for ClickTests.
set -euo pipefail
unset CDPATH
umask 077
src="$(cd "$(dirname "$0")" && pwd)"
out="${1:-$(mktemp -d "${TMPDIR:-/tmp}/tuckbar-click.XXXXXXXX")}"
mkdir -p "$out"
if [[ ! -O "$out" || -L "$out" || "$(stat -f '%Lp' "$out")" != 700 ]]; then
    echo "Choose a private click fixture directory that you own." >&2
    exit 1
fi
out="$(cd "$out" && pwd -P)"
for name in TuckbarClickFixture TuckbarClickSentinel; do
    if [[ -e "$out/$name.app" || -L "$out/$name.app" ]]; then
        echo "Choose a fresh click fixture output directory." >&2
        exit 1
    fi
done
stage="$(mktemp -d "$out/.click.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
minimum=$(plutil -extract LSMinimumSystemVersion raw "$src/Info.plist")
xcrun swiftc -swift-version 5 -parse-as-library -warnings-as-errors \
    -module-cache-path "${CLANG_MODULE_CACHE_PATH:-${TMPDIR:-/tmp}/tuckbar-module-cache}" \
    -target "$(uname -m)-apple-macosx$minimum" "$src/ClickFixture.swift" -o "$stage/helper"
for role in ClickFixture ClickSentinel; do
    name="Tuckbar$role"
    app="$stage/$name.app"
    id="local.tuckbar.$role"
    plist="$app/Contents/Info.plist"
    mkdir -p "$app/Contents/MacOS"
    cp "$src/Info.plist" "$plist"
    plutil -replace CFBundleIdentifier -string "$id" "$plist"
    plutil -replace CFBundleName -string "$name" "$plist"
    plutil -replace CFBundleExecutable -string "$name" "$plist"
    cp "$stage/helper" "$app/Contents/MacOS/$name"
    codesign --force --sign - --identifier "$id" "$app"
    codesign --verify --strict "$app"
done
mv "$stage/"*.app "$out/"
printf '%s\n' "$out/TuckbarClickFixture.app/Contents/MacOS/TuckbarClickFixture"
