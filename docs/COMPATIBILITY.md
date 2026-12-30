# Tuckbar compatibility

Tuckbar targets macOS 12 Monterey and later. The universal app includes native code for Apple silicon and Intel Macs. The arm64 ZIP contains only Apple silicon code. A startup check reports which mode the app selects. Desktop checks cover the tray and menus.

[Apple’s Rosetta guidance](https://support.apple.com/en-us/102527) describes the warning shown when an Intel component runs on Apple silicon. [Info.plist](../Resources/Info.plist) sets [LSRequiresNativeExecution](https://developer.apple.com/documentation/bundleresources/information-property-list/lsrequiresnativeexecution) for both packages. Finder uses the native executable. If an earlier universal copy has **Open using Rosetta** checked, clear the checkbox.

## Modes and coverage

| System | Mode | Evidence |
| --- | --- | --- |
| macOS 12 through 15 | `classic` | Divider behavior has automated coverage. Desktop checks remain open. |
| macOS Tahoe 26 | `classic` | Placement and duplicate icons still need desktop checks on 26.3.1 and 26.7. |
| macOS 27 with the [menu bar interface](../Sources/MenuVisibility.m) | `hosted` | Builds 14–22 selected this mode on Apple silicon running macOS 27.2.1. |
| macOS 28 or later | `mirror` | Simulated coverage only. Builds 14–22 skip the private interface and native switch recovery. The second row leaves original icons visible. |
| macOS 27 without that interface | `mirror` | The second row should leave original icons visible. Desktop verification remains open. |

## Tuckbar 1.4.4 build 22

**Refresh and clicks.** [Controller tests](../Tests/OrganizerControllerTests.swift) cover late iStat helpers with the organizer open and closed, interrupted app lookups, permission loss and changes to a temporary menu icon. The drawer waits for a confirmed hide. [Button tests](../Tests/DirectPressTests.swift) check that a different icon cannot take over a click by inheriting a name.

**Badges and layout.** [Image tests](../Tests/ArtworkReaderTests.swift) cover cleared ChatGPT, Codex and WeChat dots when image data conflicts. [Native sessions](../Tests/NativeSessionTests.swift) respect manual switch changes observed in the organizer. [Classic layout tests](../Tests/ClassicSessionTests.swift) cover uncertain button positions on secondary displays.

**Desktop check on macOS 27.2.1, Apple silicon.** After upgrading from build 21, we renewed Accessibility access. The permission survived a relaunch, and clicking the tray opened the row both before and after relaunch. At all 100 individually checked refreshes (50 with ⌘R and 50 with the refresh button), the organizer showed one locked iStat Menus entry and no duplicate in the second row. These included 20 checks with iStat selected in search results and 40 after relaunch.

CPU usage, temperature and battery remained in the menu bar at all 100 checks and at the end of six separate bursts of five ⌘R presses. About two and a half minutes after we closed the organizer, all three readings were still present. CPU usage and temperature had changed. Sampling can miss brief flicker. The final menu bar read took about 36 seconds, so these checks do not establish response time.

**Packages and limits.** Both ZIPs passed signature, deployment target and native startup checks. The universal ZIP also passed an Intel startup check under Rosetta. The automated checks above use simulated apps, switches and displays. Real notification changes, third-party menu actions, native switch recovery, iStat restarts, multiple displays, Intel hardware, Tahoe and macOS 28 still need desktop checks for this build.

## Tuckbar 1.4.4 build 21

**Tray and organizer.** The row can open after tray recovery. A second shortcut cancels it even while the button is missing. A newer tray or organizer action cancels a pending clock click. The organizer rechecks missing iStat entries and validates the app under a drag before moving it. [Controller tests](../Tests/OrganizerControllerTests.swift) also check the actual list sent to a simulated host when an iStat helper lacks a bundle URL.

**Buttons and badges.** Tuckbar waits for a complete group before hiding it. The [inventory](../Tests/InventoryTests.swift) and [direct press](../Tests/DirectPressTests.swift) tests check that a sibling cannot take over a removed button by reusing its identifier. [Image tests](../Tests/StatusArtworkTests.swift) cover explicit dot clears on opaque and transparent icons. Late counts from a terminated app are discarded.

**Slow apps.** A scheduled [launch retry](../Tests/ProbeTests.swift) gets up to 400 ms within a 450 ms scan. Classic discovery gives the first two owners in each rotating pass up to 600 ms each within the existing scan limit. An individual discovery request still times out after 80 ms. A slow or incomplete group may stay visible until a later refresh.

**Optional native hiding.** A running pinned helper protects its parent’s switch even before it publishes a button. The [session tests](../Tests/NativeSessionTests.swift) cover manual changes, two sessions and interrupted writes. These tests use separate simulated stores. A concurrent edit after the final comparison is still possible.

**Desktop check on macOS 27.2.1, Apple silicon.** After upgrading from build 20, we renewed Accessibility access. It survived a relaunch. Across 80 individual refreshes (45 with ⌘R and 35 with the refresh button), the organizer showed one locked iStat Menus entry and no duplicate in the second row. The CPU, temperature and battery readings stayed in the menu bar at every check. These checks included 20 with a search result selected and 30 after relaunch.

We also pressed ⌘R in four bursts of five. The meters were present after each burst and again about two minutes later. We checked the end of each burst, so a brief flicker between checks could go unnoticed. The tray opened the row before and after relaunch.

**Packages and limits.** Both ZIPs passed signature, deployment target and native startup checks. The universal app also passed an Intel startup check under Rosetta. Tests for missing process data and badge changes use simulated inputs. Intel hardware, Tahoe, macOS 28, multiple displays, real notification changes, third-party menu actions and native switch recovery still need desktop checks for this build.

## Tuckbar 1.4.4 build 20

**iStat Menus.** The organizer keeps one locked entry while iStat rebuilds its menu buttons. A missing Accessibility value is inconclusive. After two complete empty readings, Tuckbar checks once more before retiring the entry. It drops a confirmed exit or replacement immediately. This recovery applies only to the locked meter entry. It does not change the targets for menu clicks.

**Coverage.** [Reader tests](../Tests/ClassicMenuTests.swift) distinguish missing data from an explicit empty list. [Organizer tests](../Tests/OrganizerControllerTests.swift) cover a missing workspace entry, failed process lookup, rapid refresh, delayed recovery and exit during a retry.

**Desktop check on macOS 27.2.1, Apple silicon.** After upgrading from build 19, we renewed Accessibility access and verified that it survived a relaunch. We checked the organizer and menu bar after 60 refreshes, 40 before quitting and 20 after reopening Tuckbar. We used ⌘R 40 times and the refresh button 20 times. All 60 checks showed one locked iStat entry and the CPU, temperature and battery meters in the menu bar. Ten checks also preserved the search and selected result. The tray opened the second row before and after relaunch. Neither iStat nor the custom Control Center group appeared in the row.

**Packages and limits.** Both app ZIPs passed signature, deployment target and native startup checks. The universal app also passed the Intel startup check under Rosetta. We have yet to test this build on Intel hardware, Tahoe, macOS 28 or multiple displays. Third-party menu actions, live notification changes and per-app system switches were outside this desktop check.

## Tuckbar 1.4.4 build 19

**Organizer and visibility.** Repeated refreshes share one pending iStat read. Multiple meter helpers produce one locked entry. Partial groups stay visible, including apps with several processes and helpers sharing a native switch. Incomplete startup scans get one extra delayed check. A user pause survives a mode change, renewed permission or a failed switch restore during the same session. When the clock temporarily releases the bar, removing the last item requires two complete readings from both the menu bar and the app.

**Clicks and notifications.** The controller checks the foreground button before suggesting a manual click. A delayed reply cannot override a later user click. The native switch tests include a relaunch and a new menu helper during a temporary reveal. [Live icon tests](../Tests/LiveArtworkTests.swift) cover reopening the row, reordering siblings, delayed replies and reused process IDs. Generated images cover hard and soft edges, tiny ambiguous shapes, conflicting counts and stale badges after a clear.

**Test scope.** The [controller](../Tests/OrganizerControllerTests.swift) uses simulated apps, menus, permissions and a temporary switch store. The [drawer](../Tests/DrawerBadgeTests.swift) and [organizer](../Tests/IconOrganizerTests.swift) tests run offscreen. Desktop checks for this build remain open, including WARP, Cockpit Tools, live notifications, actual Control Center switches, Intel hardware and multi-display layouts.

## Tuckbar 1.4.4 build 18

**Organizer.** While the window is open, Tuckbar checks for a new iStat helper and waits for a real menu button before adding its locked row. A slow launch gets two retries. With **Show All Items** active, refreshing the list leaves hiding paused. A closed app leaves immediately. A missing button needs two complete readings. Repeated refresh requests share a trailing scan.

**Clicks and notifications.** If a second button inherits the original button’s identifier while both still exist, Tuckbar declines the ambiguous click. The organizer keeps the selected app in view during reordering and ignores repeated move keys and actions from a closed window. The second row uses all available space before scrolling.

**Test scope.** [Controller tests](../Tests/OrganizerControllerTests.swift) simulate macOS 26, 27 and 28. [Artwork tests](../Tests/StatusArtworkTests.swift) use generated PNG and TIFF samples to distinguish colored crosses from dots, clear soft-edged blue dots, and reject conflicting numbers. They do not establish how a specific installed version of ChatGPT or WeChat reports live notifications.

**Desktop check on macOS 27.2.1, Apple silicon.** After an upgrade from build 17, the new copy needed its Accessibility grant renewed. The grant survived a restart. The organizer showed one locked iStat row at each of 40 individual refresh checks and after each of two five-key bursts. Ten checks preserved the active search and selection. Opening the second row from the overview worked before and after restart. Neither the locked meter nor the hidden custom Control Center group appeared there. The native options menu entered its tracking loop, but the automation could not verify individual menu commands. Direct tray clicks and third-party menu actions remain untested in this build.

Both ZIPs passed local signature, deployment target and native startup checks. The universal app includes an Intel slice. Desktop checks on Intel hardware, Tahoe and macOS 28 remain open.

## Tuckbar 1.4.4 build 17

The [build 17 pre-release](https://github.com/jnmxw42tsz-crypto/Tuckbar/releases/tag/v1.4.4-build17) fixes a disappearing row in **Organize Icons**. **Refresh Icons** keeps a verified iStat Menus row through incomplete reads. Tuckbar checks again after 350 ms and removes the row when the owner exits or both complete reads find no visible meter. A slow relaunch may need another refresh. The [controller tests](../Tests/OrganizerControllerTests.swift) simulate late replies, missing buttons and process replacement.

On Apple silicon running macOS 27.2.1, the organizer showed one locked iStat row after each of 40 refreshes across two launches. Ten refreshes preserved the search and selection. Two further bursts of five ⌘R presses each ended with one row. The second row contained no duplicate iStat button. After the upgrade, renewing Accessibility access for the installed copy restored the organizer. Access persisted across a restart. Both app packages passed the native startup check. Intel hardware remains untested.

## Tuckbar 1.4.4 build 16

The **v1.4.4 pre-release** omits hidden [custom Control Center groups](#custom-control-center-groups) from both the second row and the organizer. A visible group may appear as a locked item in the **Menu Bar** column. The change preserves filtering for other apps and leaves the optional native hiding setting unchanged.

**Automated checks.** The offline suite passed. [Regression tests](../Tests/OrganizerControllerTests.swift) reproduced the old behavior on build 15. On build 16 the hidden group stayed out of the row and preview before and after the first layout check. The other controls, app filter, saved pins and badge tracking were preserved. Both architectures passed type checking with the macOS 15.4 and 26.0 SDKs.

**Packaged apps.** Both ZIPs passed SHA-256 verification. The extracted apps passed ad hoc signature and macOS 12.0 deployment checks. Their startup diagnostics selected `hosted` mode on Apple silicon running macOS 27.2.1. The diagnostic exits before opening the tray.

To access a hidden group, choose **Show All Items**, use its original menu bar button, then choose **Resume Hiding**. See the [desktop checklist](../CONTRIBUTING.md#check-the-affected-behavior) for the checks to repeat on this build.

## Tuckbar 1.4.4 build 15

**Earlier local preview.** Both build 15 app ZIPs passed SHA-256 checks. The extracted apps passed signature and deployment target checks for macOS 12.0. Both used ad hoc signatures and lacked Developer ID signing and Apple notarization. On Apple silicon running macOS 27.2.1, both startup diagnostics ran natively as `arm64` and selected `hosted` mode. The diagnostic exits before opening the tray.

**Automated checks.** The offline suite and packaging rehearsal passed. The source passed type checking for `arm64` and `x86_64` with the macOS 15.4 and 26.0 SDKs. The tests below use fixture data.

| Area | What the tests exercise |
| --- | --- |
| [Menu bar entry](../Tests/OrganizerControllerTests.swift) | Delayed creation at launch, replacement of a visible button, restoration after a missing image or detached action, loss during discovery and interrupted reloads. A single missed poll preserves an active filter. A second consecutive miss releases the filter while the tray recovers. Paused sessions stay paused. |
| [Overview and organizer](../Tests/IconOrganizerTests.swift) | A pending row request, empty and paused states, dismissal, selection after a move, stale drag and double-click callbacks, and English and Simplified Chinese controls. |
| [Second row](../Tests/DrawerBadgeTests.swift) | Keyboard selection during scrolling, type-to-select, first-responder changes, actions after closing, and stable targets during badge updates. [Shortcut tests](../Tests/RowShortcutTests.swift) use synthetic events and a substitute for system registration. |
| [Classic layout](../Tests/ClassicSessionTests.swift) | Conflicting visibility reports, displacement under a narrow divider, movement between occupied slots, rollback and verified overflow. |
| [Temporary originals](../Tests/OriginalAnchorTests.swift) | A missing or rebuilding extras bar, identity checks, conflicting owners and one-action dispatch. [Simulated WARP and Cockpit Tools](../Tests/OrganizerControllerTests.swift) cover primary, secondary and display-only requests, timed return and a second app instance. The [direct action tests](../Tests/DirectPressTests.swift) cover late replies and a refused system action. |
| [Status artwork](../Tests/StatusArtworkTests.swift) | Synthetic PNG and TIFF images with blue or red dots, explicit clears and conflicting labels. A subsequent fresh sample can show the dot again. Numeric totals use separate evidence. |

**Desktop check on macOS 27.2.1, Apple silicon.** After a local upgrade from build 14, Accessibility still appeared enabled. The new app recognized the grant after the old Tuckbar entry was removed and the installed app was added again. Opening the row from the overview worked three times. Home, End, arrow keys, name selection and Escape worked. The organizer showed both columns, filtered by name and cleared the search without moving apps. Closing the overview left one instance running.

**Still unverified on the desktop.** Direct tray clicks, the row’s options menu, global shortcuts, VoiceOver, dragging, input methods, third-party menus, live notifications, native switch changes and recovery, and upgrading from a browser download still need testing. Desktop coverage is also pending on Tahoe 26.3.1 and 26.7, Intel Macs and macOS 28.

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

In an earlier check on macOS 27.2.1, a custom group lost its accessibility button while the filter was active. Adding its individual menu identifier to the list of allowed apps left it hidden. The main Control Center panel contained no button for opening that group. This explains why build 16 omits the hidden group.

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
