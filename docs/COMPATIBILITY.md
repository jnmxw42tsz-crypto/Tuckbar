# Tuckbar compatibility

The universal app targets macOS 12 Monterey and later on Apple silicon and Intel. A startup check confirms which mode the app selects. Desktop checks cover what happens when you use the tray.

## Modes and coverage

| System | Mode | Evidence |
| --- | --- | --- |
| macOS 12 through 15 | `classic` | Divider behavior has automated coverage. Desktop checks remain open. |
| macOS Tahoe 26 | `classic` | Placement and duplicate icons still need desktop checks on 26.3.1 and 26.7. |
| macOS 27 or later with the [menu bar interface](../Sources/MenuVisibility.m) | `hosted` | Build 8 targets this mode. The desktop checks below identify the exact build tested. |
| macOS 27 or later without that interface | `mirror` | The second row should leave original icons visible. Desktop verification remains open. |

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

The script checks both architectures, deployment targets and signatures. It runs the startup diagnostic without opening the tray or requesting Accessibility access.

| Result | Meaning |
| --- | --- |
| `PASS` | The diagnostic matched the build, architecture, system and expected mode. |
| `SKIP` | The Rosetta check did not run. |
| `LIMITED` | Hosted mode is unavailable. The app selected mirror mode and the script exits with status 2. |
| `FAIL` | Investigate the reported check before claiming support. |

For desktop testing, follow the [functional checklist](../CONTRIBUTING.md#check-the-affected-behavior). In divider mode, check both automatic and manual placement with a pinned button. In hosted mode, use two disposable buttons and confirm only the chosen original appears. In mirror mode, confirm both originals stay visible. Check restoration after quitting in every mode.

Report the build, macOS version, architecture, mode and outcomes. Mark skipped checks as pending.
