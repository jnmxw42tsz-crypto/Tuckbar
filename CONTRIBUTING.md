# Contributing to Tuckbar

Describe the shortest steps that reproduce the problem. For a menu item, divider or badge change, add a focused example in `Tests/` using fictional data.

## Find the relevant code

- `Sources/AppController.swift` handles setup, discovery and restoration. `ClassicLayout.swift` selects the menu bar mode and checks which icons can safely move together.
- On macOS 12 through 26, `ClassicMenuItems.swift` finds original buttons through Accessibility. `ClassicBar.swift` checks the window level and bounds of status items before hiding a continuous group to the left of the divider. Keep these checks local and free of screen capture.
- On macOS 27, `Visibility.swift` and `MenuVisibility.m` use the hosted menu bar when available. Mirror mode keeps originals visible when the interface is missing or when macOS is 28 or later. `MenuItems.swift` and `MenuAccess.swift` handle discovery and actions.
- `BarPolicy.swift` defines pinning and iStat exclusions. `BarInventory.swift` reconciles the buttons reported by the host and their owners.
- `Drawer.swift` displays the row. `ArtworkReader.swift`, `LiveArtwork.swift`, `StatusArtwork.swift` and `StatusGlyph.swift` handle live images and fallbacks. `DockBadges.swift`, `BadgeCenter.swift` and `BadgeTotal.swift` track unread counts.

## Test and build

**1.4.3 build 14** targets macOS 12.0 on Apple silicon and Intel. Use Git and recent Xcode Command Line Tools. From the project root, run the following commands.

```sh
bash test.sh
bash build.sh
bash Tests/Compatibility.sh build/Tuckbar.app
```

The first command runs tests for the current processor, renders the row offscreen and rehearses packaging in a temporary Git repository. Distribution tools are simulated. The second builds a universal app with an ad hoc signature. The third verifies both architectures and deployment targets, then checks mode selection on the current Mac without opening the tray. A pass leaves divider placement, clicks and restoration untested. See [compatibility](docs/COMPATIBILITY.md) for the desktop checks.

Keep the minimum version in [Info.plist](Resources/Info.plist) and the [fixture plist](Tests/Fixtures/Info.plist) consistent. Guard newer APIs for both the installed SDK and the deployment target. The [release checks](Tests/ReleaseTests.sh) cover missing architectures, mismatched deployment targets, lost executable permissions and distribution signatures.

The optional [live suites](Tests/Integration/README.md) require separate test apps with Accessibility access. Run `Classic` explicitly to check a temporary helper. The hosted checks can change menu bar visibility and require the regular copy of Tuckbar to be closed. Record skipped checks in the [compatibility notes](docs/COMPATIBILITY.md).

## Check the affected behavior

Quit the regular copy before opening a development build. For a [signed upgrade check](docs/RELEASING.md), use the upgraded copy in Applications throughout. Record any new Accessibility prompt.

1. On macOS 12 through 26, try **Adjust Divider…**. Command-drag the divider to the right of a group of app icons, keeping the tray, system controls and meters on its right. Choose **Resume Hiding**, then test **Place Divider Automatically**.
2. Use **Keep in Menu Bar** on an app inside the group. Confirm the tray, pinned apps, system controls and meters stay accessible. If Tuckbar cannot verify a safe group before or after hiding, it should leave or restore the originals and keep only previously detected overflow in the row. Check **Copy Hiding Status** without sharing any personal details.
3. On macOS 27, record whether the hosted interface is available. On macOS 28 or later, expect mirror mode. Check that originals stay visible in mirror mode.
4. Open a menu and a popover once each. If either opens offscreen, use **Show All Items** and the original button. Check **Resume Hiding**, the all-pinned menu, and **Open at Login** on macOS 13 or later.
5. With **Prefer Live Icons** on, check a real transition from clear to active and back, including after reopening the row. An unavailable image should fall back to a static icon. A dot adds zero. A supported numeric badge counts once and clears after pinning.
6. Close the overview with Command-W and confirm the tray stays available. Reopen Tuckbar from Applications and try **Open Row**. Check **Organize Icons…** with dragging and the keyboard.
7. If possible, change the main display, disconnect and reconnect a display, and relaunch the affected app. Quit Tuckbar and confirm the original controls return.

Report the build, macOS version, processor, mode and any skipped checks. Separate Rosetta results from tests on Intel hardware. Label historical 1.3 observations by version. Leave out personal paths, account names, messages and real unread counts.

Contribute only code and artwork you can share under the [MIT license](LICENSE). Use synthetic icons for tests and keep installed third-party assets out of the repository.
