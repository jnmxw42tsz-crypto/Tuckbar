#!/bin/bash
# Building never starts a QA app. Running always uses the selected prebuilt apps.
set -euo pipefail
unset CDPATH
umask 077

blocked() { printf '%s\n' "$*" >&2; exit 2; }
usage() { blocked "Usage: bash Tests/Integration/run.sh --build|--run DIRECTORY [Controller|Artwork|Click|Native|Classic|all]"; }
[[ $# -ge 2 && $# -le 3 && -n "$2" ]] || usage
mode=$1
case "$mode" in --build|--run) ;; *) usage ;; esac
case "${3:-all}" in
    # The two status suites share fixtures. Run the click suite between
    # them to allow the workspace to retire the first pair of helpers.
    all) suites=(Controller Click Artwork) ;;
    Controller|Artwork|Click|Native|Classic) suites=("$3") ;;
    *) usage ;;
esac
case "$2" in /*) out=$2 ;; *) out=$PWD/$2 ;; esac
if [[ "$mode" == --build && ! -e "$out" && ! -L "$out" ]]; then mkdir -m 700 "$out"; fi
[[ -d "$out" && -O "$out" && ! -L "$out" && "$(stat -f '%Lp' "$out")" == 700 ]] ||
    blocked "Choose a private directory that you own, such as one created by mktemp -d."
out="$(cd "$out" && pwd -P)"
cd "$(dirname "$0")/../.."
minimum=$(plutil -extract LSMinimumSystemVersion raw Resources/Info.plist)
target="$(uname -m)-apple-macosx$minimum"

need_status=0
need_click=0
classic_only=0
for suite in "${suites[@]}"; do
    case "$suite" in
        Click) need_click=1 ;;
        Artwork|Controller) need_status=1 ;;
        Classic) classic_only=1 ;;
    esac
done

verify_app() {
    local app=$1 id=$2 name=$3
    local plist="$app/Contents/Info.plist" exe="$app/Contents/MacOS/$name" info
    [[ -d "$app" && ! -L "$app" && -f "$plist" && ! -L "$plist" && -f "$exe" && -x "$exe" && ! -L "$exe" ]] ||
        blocked "Missing expected QA bundle or executable for $id."
    plutil -lint "$plist" >/dev/null || blocked "Invalid property list for $id."
    [[ "$(plutil -extract CFBundleIdentifier raw "$plist")" == "$id" &&
       "$(plutil -extract CFBundleExecutable raw "$plist")" == "$name" ]] ||
        blocked "Unexpected QA bundle identity for $id."
    [[ "$(plutil -extract LSMinimumSystemVersion raw "$plist")" == "$minimum" ]] ||
        blocked "Unexpected minimum system version for $id."
    codesign --verify --strict "$app" || blocked "Signature verification failed for $id."
    info="$(codesign -d --verbose=2 "$app" 2>&1)" || blocked "Could not inspect the signature for $id."
    grep -Fqx "Identifier=$id" <<< "$info" || blocked "Unexpected signing identifier for $id."
}

verify_products() {
    local dir=$1 suite
    for suite in "${suites[@]}"; do
        verify_app "$dir/Tuckbar${suite}QA.app" "local.tuckbar.${suite}QA" "Tuckbar${suite}QA"
    done
    if (( need_status || classic_only )); then
        verify_app "$dir/primary/TuckbarStatusFixture.app" local.tuckbar.StatusFixture TuckbarStatusFixture
    fi
    if (( need_status )); then
        verify_app "$dir/delayed/TuckbarStatusFixture.app" local.tuckbar.StatusFixture.delayed TuckbarStatusFixture
    fi
    if (( need_click )); then
        verify_app "$dir/click/TuckbarClickFixture.app" local.tuckbar.ClickFixture TuckbarClickFixture
        verify_app "$dir/click/TuckbarClickSentinel.app" local.tuckbar.ClickSentinel TuckbarClickSentinel
    fi
}

if [[ "$mode" == --run ]]; then
    verify_products "$out"
    if (( classic_only )); then
        # This isolated suite only queries its own child. It never installs
        # a visibility filter or sends events to the regular Tuckbar app.
        echo "Classic checks may briefly show one temporary fixture icon." >&2
        exec "$out/TuckbarClassicQA.app/Contents/MacOS/TuckbarClassicQA"
    fi
    echo "Live checks temporarily change menu bar visibility and can show test drawers, menus and popovers." >&2
    for suite in "${suites[@]}"; do
        # Each QA app also checks the production bundle ID and existing
        # Accessibility access before starting its helpers.
        if pgrep -x -u "$(id -u)" Tuckbar >/dev/null 2>&1; then
            blocked "Quit the running copy of Tuckbar before starting live checks."
        fi
        echo "Running $suite checks"
        exe="$out/Tuckbar${suite}QA.app/Contents/MacOS/Tuckbar${suite}QA"
        if [[ "$suite" == Native ]]; then
            "$exe"
        elif [[ "$suite" == Click ]]; then
            "$exe" "$out/click/TuckbarClickFixture.app/Contents/MacOS/TuckbarClickFixture"
        else
            status_path="TuckbarStatusFixture.app/Contents/MacOS/TuckbarStatusFixture"
            "$exe" "$out/primary/$status_path" "$out/delayed/$status_path"
        fi
    done
    exit 0
fi

[[ -z "$(ls -A "$out")" ]] || blocked "Choose a new or empty private directory for the QA build."
for suite in "${suites[@]}"; do
    [[ -f "Tests/Integration/${suite}Tests.swift" ]] || blocked "Missing $suite test source."
done
work="$(mktemp -d "$out/.compile.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
products="$work/products"
mkdir "$products"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-${TMPDIR:-/tmp}/tuckbar-module-cache}"
if (( need_status || classic_only )); then
    bash Tests/Fixtures/build.sh "$products/primary" >/dev/null
fi
if (( need_status )); then
    bash Tests/Fixtures/build.sh "$products/delayed" delayed >/dev/null
fi
if (( need_click )); then bash Tests/Fixtures/build-click.sh "$products/click" >/dev/null; fi

shared=()
flags=(-swift-version 5 -target "$target" -warnings-as-errors -parse-as-library
       -O -whole-module-optimization -module-cache-path "$CLANG_MODULE_CACHE_PATH")
if (( classic_only )); then
    shared=(Sources/BarPolicy.swift Sources/BarInventory.swift Sources/BadgeTotal.swift Sources/DockBadges.swift
            Sources/MenuItems.swift Sources/ClassicMenuItems.swift Sources/MenuAccess.swift Sources/OriginalAnchor.swift
            Sources/StatusArtwork.swift Sources/ArtworkReader.swift)
else
    xcrun clang -fobjc-arc -target "$target" -Wall -Wextra -Werror -O2 \
        -c Sources/MenuVisibility.m -o "$work/MenuVisibility.o"
    for source in Sources/*.swift; do
        case "$source" in
            Sources/main.swift|Sources/AppController.swift|Sources/Drawer.swift|Sources/MenuItems.swift|Sources/LiveArtwork.swift)
                continue ;;
        esac
        shared+=("$source")
    done
    shared+=("$work/MenuVisibility.o")
    flags+=(-import-objc-header Sources/MenuVisibility.h)
fi
for suite in "${suites[@]}"; do
    name="Tuckbar${suite}QA"
    id="local.tuckbar.${suite}QA"
    app="$products/$name.app"
    plist="$app/Contents/Info.plist"
    mkdir -p "$app/Contents/MacOS"
    cp Resources/Info.plist "$plist"
    plutil -replace CFBundleIdentifier -string "$id" "$plist"
    for key in CFBundleExecutable CFBundleName CFBundleDisplayName; do
        plutil -replace "$key" -string "$name" "$plist"
    done
    plutil -remove CFBundleIconFile "$plist"
    source="Tests/Integration/${suite}Tests.swift"
    if (( !classic_only )); then
        # Keep private helpers inside the hosted test compilation unit.
        cat Sources/AppController.swift Sources/MenuItems.swift Sources/LiveArtwork.swift \
            Sources/Drawer.swift Tests/Integration/QuietDrawer.swift "$source" > "$work/$name.swift"
        source="$work/$name.swift"
    fi
    xcrun swiftc "${flags[@]}" "${shared[@]}" "$source" -o "$app/Contents/MacOS/$name"
    codesign --force --sign - --identifier "$id" "$app"
done
verify_products "$products"
for product in "$products"/*; do mv "$product" "$out/"; done
printf 'Built and verified %s in %s\n' "${suites[*]}" "$out"
