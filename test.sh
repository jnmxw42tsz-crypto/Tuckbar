#!/bin/bash
set -euo pipefail
unset CDPATH  # Always use this checkout, even when invoked from its parent.
cd "$(dirname "$0")"
out="$(mktemp -d "${TMPDIR:-/tmp}/tuckbar-check.XXXXXXXX")"
trap 'rm -rf "$out"' EXIT
cache="${CLANG_MODULE_CACHE_PATH:-${TMPDIR:-/tmp}/tuckbar-module-cache}"
minimum=$(plutil -extract LSMinimumSystemVersion raw Resources/Info.plist)
flags=(-swift-version 5 -warnings-as-errors -module-cache-path "$cache" -target "$(uname -m)-apple-macosx$minimum" -parse-as-library)
xcrun swiftc "${flags[@]}" Sources/BarLayout.swift Tests/BarGeometryTests.swift -o "$out/geometry"
"$out/geometry"
xcrun swiftc "${flags[@]}" Sources/ClassicLayout.swift Tests/ClassicLayoutTests.swift -o "$out/classic-layout"
"$out/classic-layout"
xcrun swiftc "${flags[@]}" Sources/BarPolicy.swift Sources/ClassicLayout.swift Sources/ClassicBar.swift \
    Tests/ClassicSessionTests.swift -o "$out/classic-session"
"$out/classic-session"
xcrun swiftc "${flags[@]}" Sources/BarInventory.swift Sources/BarPolicy.swift Tests/InventoryTests.swift -o "$out/inventory"
"$out/inventory"
xcrun swiftc "${flags[@]}" Sources/BarPolicy.swift Tests/ProbeTests.swift -o "$out/probes"
"$out/probes"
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
              Sources/MenuItems.swift Sources/ClassicMenuItems.swift Sources/MenuAccess.swift)
xcrun swiftc "${flags[@]}" "${menu_sources[@]}" Tests/DirectPressTests.swift -o "$out/direct-press"
"$out/direct-press"
xcrun swiftc "${flags[@]}" "${menu_sources[@]}" Tests/ClassicMenuTests.swift -o "$out/classic-menu"
"$out/classic-menu"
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
# Let the test build the same private row content offscreen, without ever
# showing a panel, changing menu bar items or installing event monitors.
cat Sources/Drawer.swift Tests/DrawerBadgeTests.swift > "$out/DrawerIntegration.swift"
xcrun swiftc "${flags[@]}" Sources/BarLayout.swift Sources/BadgeTotal.swift Sources/DockBadges.swift \
  Sources/StatusArtwork.swift "$out/DrawerIntegration.swift" -o "$out/drawer-badges"
"$out/drawer-badges"
xcrun swiftc "${flags[@]}" Tests/Fixtures/StatusFixture.swift -o "$out/status-fixture"
TUCKBAR_CHECK_SCALAR_IMAGE=1 "$out/status-fixture" --self-test
bash Tests/ReleaseTests.sh
