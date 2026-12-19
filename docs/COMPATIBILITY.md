# Tuckbar compatibility

Tuckbar targets macOS 12 Monterey and later. The universal app includes native code for Apple silicon and Intel Macs. The arm64 ZIP contains only Apple silicon code. A startup check reports which mode the app selects. Desktop checks cover the tray and menus.

[Apple’s Rosetta guidance](https://support.apple.com/en-us/102527) describes the warning shown when an Intel component runs on Apple silicon. General-purpose translation ends after macOS 27. The limited exception for older games does not apply to Tuckbar. Build 14 sets [LSRequiresNativeExecution](https://developer.apple.com/documentation/bundleresources/information-property-list/lsrequiresnativeexecution) for both packages. Finder uses the native executable. If an earlier universal copy has **Open using Rosetta** checked, clear the checkbox.

## Modes and coverage

| System | Mode | Evidence |
| --- | --- | --- |
| macOS 12 through 15 | `classic` | Divider behavior has automated coverage. Desktop checks remain open. |
| macOS Tahoe 26 | `classic` | Placement and duplicate icons still need desktop checks on 26.3.1 and 26.7. |
| macOS 27 with the [menu bar interface](../Sources/MenuVisibility.m) | `hosted` | Build 14 selected this mode on Apple silicon running macOS 27.2.1. See the build-specific checks below. |
| macOS 28 or later | `mirror` | Simulated coverage only. Build 14 skips the private interface and native switch recovery. The second row is designed to leave original icons visible. |
| macOS 27 without that interface | `mirror` | The second row should leave original icons visible. Desktop verification remains open. |

## Tuckbar 1.4.3 build 14

**Packaged apps.** The Apple silicon and universal ZIPs were extracted and checked on Apple silicon running macOS 27.2.1. Both passed ad hoc signature, minimum deployment target, screen capture reference and native startup checks. The arm64 executable contains only Apple silicon code. The universal executable contains arm64 and x86_64. Both selected hosted mode without Rosetta. Neither package has a Developer ID signature or Apple notarization.

**Installed app.** After renewing Device Control and Data Access for the installed arm64 build, reopening Tuckbar showed **Open Row** in the overview. That action opened one row with nine selectable items and an options button. Escape closed the row. After Command-W closed the overview, Tuckbar was still running with no open windows. Accessibility reported a single Tuckbar tray button offering `AXPress`. This check did not click that button.

**Automated checks.** The offscreen tests cover reopening the overview, dismissing setup, restoring the tray, organizing icons, resolving a temporary placeholder to a verified button, cancellation before dispatch and the single-attempt limit. Simulated macOS 28 and 29 sessions skipped private host discovery and native switch access during startup, pause, resume and quit. A pending recovery record was preserved. On simulated macOS 27, restoration remained available even when the hosted interface was absent.

**Still to test.** Native Intel hardware, a real macOS 28 desktop, installation from a browser download, changes to actual Control Center switches and their restoration, and live ChatGPT and WeChat dot transitions remain unverified. The reported duplicate icons on Tahoe still need a check on the affected Mac.

### Earlier 1.4.3 preview checks

- On build 12, each extracted app launched separately through Launch Services without an architecture override. Each ran as arm64 and presented a tray button and setup window. Both closed without any new grant.
- An earlier preview checked two already visible app icons. One click on Cockpit Tools opened an anchored window that was then closed. A single WARP click produced no verifiable new anchored window. These checks did not exercise either app through the hidden row. They used button identity, window geometry and top-level roles without reading popover contents.
- macOS exposed two disposable test buttons as separate apps alongside the four-circle Control Center group. This check left all per-app switches untouched.

## Tuckbar 1.4.2 build 8

The universal ZIP passed signature and deployment target checks for both architectures. Its extracted app selected hosted mode on macOS 27.2.1 both natively on Apple silicon and under Rosetta. The native automated suite passed. A startup check does not exercise live menu actions.

The release adds a check for unsupported primary actions, a separate explanation for system controls and localized labels for recognized Control Center groups. An explicit Option gesture on a system control does not invoke its regular action. A label is only used to choose artwork. Button identity is checked separately.

The [direct action tests](../Tests/DirectPressTests.swift) cover explicit refusals, menu-only apps, stale replies, missing action lists and cancellation. The [offscreen drawer](../Tests/DrawerBadgeTests.swift) checks mouse and keyboard input. [Group label tests](../Tests/ItemPresentationTests.swift) cover English and Simplified Chinese and reject malformed or mismatched identifiers. These tests use synthetic examples.

## Tuckbar 1.4.2 build 7

The following observations apply to **build 7 on Apple silicon running macOS 27.2.1**. Later revisions and the final download need separate checks, even if they share the same version number.

- The installed app matched the packaged files and its running signature matched the installed copy. The build used an ad hoc signature. After the upgrade from 1.4.1, Accessibility access needed to be granted again. Pinning and live icon preferences were preserved.
- Two disposable app buttons moved into the second row. A normal click opened and closed the selected button’s menu once. Both originals stayed hidden.
- When the selected button lacked a secondary menu, right-clicking it returned only its original icon. The helper received no extra action. Option-click also returned just the selected icon.
- Activating the temporary original once through Accessibility opened and closed one menu. Both icons returned to the hidden group. Each expected layout was confirmed by three consecutive complete menu bar readings.

The [isolated click test](../Tests/Integration/README.md#check-temporary-access-to-one-app) separately verified cancellation and the 12-second idle return. It supplied a primary refusal directly to the controller. The secondary refusal came from a test button. These checks leave third-party menus, live notification changes, native Intel hardware and upgrades from a browser download open for testing.

## Custom Control Center groups

On macOS 27.2.1, a custom group lost its accessibility button while the filter was active. Adding its individual menu identifier to the list of allowed apps left it hidden. The main Control Center panel contained no button for opening that group. Tuckbar keeps other apps hidden in this case.

## Earlier results

**1.4.1 build 6** passed startup checks in hosted mode on macOS 27.2.1, both natively on Apple silicon and under Rosetta. Both test runs passed the layout, discovery, artwork, badge, click and offline packaging suites. The two architectures also passed type checking with the macOS 15.4 and 26.0 SDKs. Rosetta exercises Intel code on Apple silicon.

The [crowded menu bar simulation](../Tests/ClassicSessionTests.swift) reproduced a duplicate-icon problem from 1.4 and checked overflow, protected slots, changes in tray width and late verification. An [isolated button](../Tests/Integration/README.md#test-the-classic-extras-bar-separately) supplied changing artwork and accepted one primary action. Those tests leave full divider placement on older systems unverified. The [1.3 validation record](VALIDATION.md) covers an earlier release.

## Check another build

Run the [compatibility script](../Tests/Compatibility.sh) from the project root with Xcode Command Line Tools installed.

```sh
bash Tests/Compatibility.sh build/Tuckbar.app
```

For an Apple silicon-only build, use the matching check.

```sh
bash build.sh --arm64-only
bash Tests/Compatibility.sh build/arm64/Tuckbar.app --arm64-only
```

The script verifies the expected architectures, deployment targets and signatures. By default it runs only the native startup diagnostic. This does not open the tray or request Accessibility access. Developers can explicitly add `--rosetta` for a universal build on Apple silicon running macOS 27 or earlier with Rosetta already installed. That opt-in diagnostic can trigger Apple’s Intel compatibility warning. On macOS 28 and later, the script skips it without probing the translation service.

| Result | Meaning |
| --- | --- |
| `PASS` | The diagnostic matched the build, architecture, system and expected mode. |
| `SKIP` | The Rosetta check did not run. |
| `LIMITED` | The app selected mirror mode. Originals remain visible. This is expected on 28 and later (exit 0). A missing host on 27 is reported separately (exit 2). |
| `FAIL` | Investigate the reported check before claiming support. |

For desktop testing, follow the [functional checklist](../CONTRIBUTING.md#check-the-affected-behavior). In divider mode, check both automatic and manual placement with a pinned button. In hosted mode, use two disposable buttons and confirm only the chosen original appears. In mirror mode, confirm both originals stay visible. Check restoration after quitting in every mode.

Report the build, macOS version, architecture, mode and outcomes. Mark skipped checks as pending.
