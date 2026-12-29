#!/bin/bash
# Exercise the controller without a status item, a GUI event loop, an AX
# request, the host bridge or a connection to Control Center preferences.
set -euo pipefail
unset CDPATH
umask 077
cd "$(dirname "$0")/.."
work="$(mktemp -d "${TMPDIR:-/tmp}/tuckbar-organizer-controller.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
cache="${CLANG_MODULE_CACHE_PATH:-${TMPDIR:-/tmp}/tuckbar-module-cache}"
minimum=$(plutil -extract LSMinimumSystemVersion raw Resources/Info.plist)

# Keep the controller's access control intact. Only this compilation unit
# sees the synthetic workspace, menu items and native switch backend.
cat Sources/AppController.swift Sources/NativeSelection.swift Sources/Visibility.swift \
    Tests/OrganizerControllerTests.swift > "$work/Controller.swift"
xcrun swiftc -swift-version 5 -warnings-as-errors -parse-as-library -module-cache-path "$cache" \
    -target "$(uname -m)-apple-macosx$minimum" \
    Sources/BarInventory.swift Sources/BarLayout.swift Sources/BarPolicy.swift Sources/ClassicLayout.swift \
    Sources/Mark.swift Sources/MenuHint.swift Sources/RowShortcut.swift Sources/SetupWindow.swift Sources/OrganizerPolicy.swift \
    Sources/NativeSession.swift Sources/NativeSwitches.swift "$work/Controller.swift" -o "$work/check"
"$work/check" "$work"
