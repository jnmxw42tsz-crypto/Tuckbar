#!/bin/bash
set -euo pipefail
unset CDPATH  # Always use this checkout, even when invoked from its parent.
cd "$(dirname "$0")"
if (( $# > 1 )) || [[ $# == 1 && "$1" != --unit-only ]]; then
    echo "Usage: bash test.sh [--unit-only]" >&2
    exit 2
fi
if [[ "${1:-}" == --unit-only ]]; then
    # Keep this path independent of Git and the optional CFPreferences backend.
    export TUCKBAR_TEST_NATIVE_PREFERENCES=0
fi
bash Tests/CompatibilityPolicyTests.sh
out="$(mktemp -d "${TMPDIR:-/tmp}/tuckbar-check.XXXXXXXX")"
trap 'rm -rf "$out"' EXIT
cache="${CLANG_MODULE_CACHE_PATH:-${TMPDIR:-/tmp}/tuckbar-module-cache}"
minimum=$(plutil -extract LSMinimumSystemVersion raw Resources/Info.plist)
flags=(-swift-version 5 -warnings-as-errors -module-cache-path "$cache" -target "$(uname -m)-apple-macosx$minimum" -parse-as-library)
xcrun swiftc "${flags[@]}" Sources/BarLayout.swift Tests/BarGeometryTests.swift -o "$out/geometry"
"$out/geometry"
xcrun swiftc "${flags[@]}" Sources/main.swift Tests/LaunchTests.swift -o "$out/launch"
"$out/launch"
"$out/launch"
cat Sources/SetupWindow.swift Tests/SetupWindowTests.swift > "$out/SetupWindow.swift"
xcrun swiftc "${flags[@]}" "$out/SetupWindow.swift" -o "$out/setup-window"
"$out/setup-window"
xcrun swiftc "${flags[@]}" Sources/RowShortcut.swift Tests/RowShortcutTests.swift -o "$out/row-shortcut"
"$out/row-shortcut"
xcrun swiftc "${flags[@]}" Sources/ClassicLayout.swift Tests/ClassicLayoutTests.swift -o "$out/classic-layout"
"$out/classic-layout"
xcrun swiftc "${flags[@]}" Sources/BarPolicy.swift Sources/ClassicLayout.swift Sources/ClassicBar.swift \
    Tests/ClassicSessionTests.swift -o "$out/classic-session"
"$out/classic-session"
xcrun swiftc "${flags[@]}" Sources/BarInventory.swift Sources/BarPolicy.swift Tests/InventoryTests.swift -o "$out/inventory"
"$out/inventory"
xcrun swiftc "${flags[@]}" Sources/BarPolicy.swift Tests/ProbeTests.swift -o "$out/probes"
"$out/probes"
native_sources=(Sources/BarPolicy.swift Sources/NativeSwitches.swift)
xcrun swiftc "${flags[@]}" "${native_sources[@]}" Tests/NativeSwitchesTests.swift -o "$out/native-switches"
"$out/native-switches"
xcrun swiftc "${flags[@]}" "${native_sources[@]}" Sources/NativeSession.swift \
    Tests/NativeSessionTests.swift -o "$out/native-session"
"$out/native-session"
xcrun swiftc "${flags[@]}" "${native_sources[@]}" Sources/NativeSelection.swift \
    Tests/NativeSelectionTests.swift -o "$out/native-selection"
"$out/native-selection"
# The fixture injects a mock chooser, bookmark store and preference backend
# through file-private interfaces. Keep them private in production.
cat Sources/NativeSwitchAccess.swift Tests/NativeSwitchAccessTests.swift > "$out/NativeSwitchAccess.swift"
xcrun swiftc "${flags[@]}" "${native_sources[@]}" Sources/NativeSession.swift "$out/NativeSwitchAccess.swift" -o "$out/native-switch-access"
"$out/native-switch-access"
cat Sources/IconOrganizer.swift Tests/IconOrganizerTests.swift > "$out/IconOrganizer.swift"
xcrun swiftc "${flags[@]}" "$out/IconOrganizer.swift" -o "$out/icon-organizer"
"$out/icon-organizer"
xcrun swiftc "${flags[@]}" Sources/BarPolicy.swift Sources/ClassicLayout.swift Sources/IconOrganizer.swift \
    Sources/OrganizerPolicy.swift Tests/OrganizerPolicyTests.swift -o "$out/organizer-policy"
"$out/organizer-policy"
bash Tests/OrganizerControllerTests.sh
cat Sources/Visibility.swift Tests/TemporaryVisibilityTests.swift > "$out/TemporaryVisibility.swift"
xcrun swiftc "${flags[@]}" Sources/BarPolicy.swift "$out/TemporaryVisibility.swift" -o "$out/temporary-visibility"
"$out/temporary-visibility"
xcrun swiftc "${flags[@]}" Sources/BarPolicy.swift Sources/BadgeTotal.swift Sources/DockBadges.swift Tests/BadgeTests.swift -o "$out/badges"
"$out/badges"
xcrun swiftc "${flags[@]}" Sources/BadgeTotal.swift Sources/DockBadges.swift Tests/BadgeStateTests.swift -o "$out/badge-state"
"$out/badge-state"
xcrun swiftc "${flags[@]}" Sources/BadgeTotal.swift Sources/BadgeCenter.swift Tests/AppearanceRegression.swift -o "$out/appearance"
"$out/appearance"
menu_sources=(Sources/BarPolicy.swift Sources/BarInventory.swift Sources/BadgeTotal.swift Sources/DockBadges.swift
              Sources/MenuItems.swift Sources/ClassicMenuItems.swift Sources/MenuAccess.swift Sources/OriginalAnchor.swift)
xcrun swiftc "${flags[@]}" "${menu_sources[@]}" Tests/DirectPressTests.swift -o "$out/direct-press"
"$out/direct-press"
xcrun swiftc "${flags[@]}" "${menu_sources[@]}" Tests/ClassicMenuTests.swift -o "$out/classic-menu"
"$out/classic-menu"
xcrun swiftc "${flags[@]}" "${menu_sources[@]}" Tests/OriginalAnchorTests.swift -o "$out/original-anchor"
"$out/original-anchor"
xcrun swiftc "${flags[@]}" Sources/Mark.swift Tests/MarkTests.swift -o "$out/mark"
"$out/mark"
xcrun swiftc "${flags[@]}" Sources/StatusGlyph.swift Tests/StatusGlyphTests.swift -o "$out/status-glyphs"
"$out/status-glyphs"
xcrun swiftc "${flags[@]}" Sources/StatusGlyph.swift Sources/ItemPresentation.swift \
  Tests/ItemPresentationTests.swift -o "$out/item-presentation"
"$out/item-presentation" -AppleLanguages '(en)'
"$out/item-presentation" -AppleLanguages '(zh-Hans)'
xcrun swiftc "${flags[@]}" Sources/BarPolicy.swift Sources/BadgeTotal.swift Sources/StatusArtwork.swift \
  Tests/StatusArtworkTests.swift -o "$out/status-artwork"
"$out/status-artwork"
xcrun swiftc "${flags[@]}" Sources/BarPolicy.swift Sources/BarInventory.swift Sources/BadgeTotal.swift \
  Sources/StatusArtwork.swift Sources/ArtworkReader.swift Tests/ArtworkReaderTests.swift -o "$out/artwork-reader"
"$out/artwork-reader"
cat Sources/LiveArtwork.swift Tests/LiveArtworkTests.swift > "$out/LiveArtwork.swift"
xcrun swiftc "${flags[@]}" Sources/BarInventory.swift Sources/BadgeTotal.swift Sources/StatusArtwork.swift \
  "$out/LiveArtwork.swift" -o "$out/live-artwork"
"$out/live-artwork"
# Let the test build the same private row content offscreen, without ever
# showing a panel, changing menu bar items or installing event monitors.
cat Sources/Drawer.swift Tests/DrawerBadgeTests.swift > "$out/DrawerIntegration.swift"
xcrun swiftc "${flags[@]}" Sources/BarLayout.swift Sources/BadgeTotal.swift Sources/DockBadges.swift \
  Sources/StatusArtwork.swift "$out/DrawerIntegration.swift" -o "$out/drawer-badges"
"$out/drawer-badges"
xcrun swiftc "${flags[@]}" Tests/Fixtures/StatusFixture.swift -o "$out/status-fixture"
TUCKBAR_CHECK_SCALAR_IMAGE=1 "$out/status-fixture" --self-test
if [[ "${1:-}" != --unit-only ]]; then bash Tests/ReleaseTests.sh; fi
