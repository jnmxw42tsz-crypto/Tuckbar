# Tuckbar 1.4.1 compatibility

The universal app targets macOS 12 Monterey and later on Intel and Apple silicon Macs that support the installed system. A successful command-line check means the executable loaded and selected the expected menu bar mode. Opening a real menu and restoring its icon need a separate desktop test.

## Verification matrix

**1.4.1 build 6 · 16 December 2026.** The local test Mac runs macOS 27.2.1 (26B131) on Apple silicon. The reported duplicate icons were on an M3 Pro running Tahoe 26.7. There has been no desktop test of this build on that Mac or the separate M2 running Tahoe 26.3.1.

| System | Processor or runtime | Expected mode | Startup check | Desktop check |
| --- | --- | --- | --- | --- |
| macOS 12 Monterey | Intel and Apple silicon | `classic` | Pending | Pending |
| macOS 13 Ventura through 15 Sequoia | Intel and Apple silicon | `classic` | Pending | Pending |
| macOS Tahoe 26.3.1 | M2 | `classic` | Pending | Pending |
| macOS Tahoe 26.7 | M3 Pro | `classic` | Pending | Retest original duplicate report |
| macOS 27.2.1 | Apple silicon | `hosted` | Passed | Isolated button and offscreen row only |
| macOS 27.2.1 | Intel code under Rosetta | `hosted` | Passed | Pending |

Rosetta runs Intel code on Apple silicon using the current operating system. Native Intel and older macOS checks remain separate. The [1.3 validation record](VALIDATION.md) covers an earlier build.

### What passed locally

- The app and both executable slices specify macOS 12.0. The extracted app matched the local build, including the license and localized resources. The signature is ad hoc. The app has no Apple notarization ticket.
- The startup diagnostic reported build 6 and selected `hosted` on both architectures. It exits before creating a tray button. Both architectures also passed type checking against the macOS 15.4 and 26.0 SDKs.
- Both native and translated runs of `bash test.sh` passed the layout, discovery, badge, artwork, click and offline release suites. Drawer tests include 1× and 2× icon geometry, 26 badge updates and 19 state transitions. Distribution tools in the release tests are simulated.
- The [simulated crowded bar](../Tests/ClassicSessionTests.swift) reproduced a visible group also appearing in the row with the 1.4 logic. With evidence for three existing overflow buttons, the new simulation keeps all six in the row and confirms three newly moved buttons. A separate test omits position and visibility data for three buttons that could occupy unknown slots. Only the three verified moves appear in that row. The same tests reject failed placement, a lost protected slot and a late verification result. They cover a missing wide divider window, a changing tray width and an extra added by an already running owner.
- On the local desktop the [isolated Classic fixture](../Tests/Integration/README.md#test-the-classic-extras-bar-separately) changed its button image from clear to blue to red and back to clear. The production reader rejected two competing image sources, recovered the single image and delivered one primary action. The helper exited cleanly. The test did not change the user’s menu bar layout or send actions to chat apps.
- The static loader found bundled marks for both ChatGPT clients and WeChat, plus a neutral wordmark in iKuuuVPN. These assets are read locally and are not redistributed. A read-only WeChat test verified a real numeric menu source against a single badge and the total in an offscreen row. Removing the test subscription cleared both. No actual number was recorded.
- A separate fixture verified that a transparent gray glyph can show an explicit, owner-reported dot while retaining its original shading. No dot is added to colored artwork or when the signal is absent or conflicting.
- The release check rejects references to known screen capture APIs in the executable and a screen capture permission description in the app. Tuckbar reads window geometry and owner-provided artwork without recording or capturing the screen.

A real notification changing and clearing in ChatGPT or WeChat remains unverified. Synthetic color changes and removing a test subscription cannot establish that behavior. Full desktop checks on Tahoe still need to confirm automatic placement, startup clicks, real menus and popovers, pinning and restoration.

## Check a built app

From the project root on a Mac with Xcode Command Line Tools, run the following command against a trusted build. Substitute the path to the app being tested if needed.

```sh
bash Tests/Compatibility.sh "build/Tuckbar.app"
```

The script verifies both architectures, deployment targets and signatures. It runs `--check-compatibility` before Tuckbar starts its interface, without asking for Accessibility access or changing menu bar settings. On Apple silicon it also checks the Intel executable when it detects [Rosetta](https://support.apple.com/en-us/102527). It never requests an installation.

- **PASS** means the app version, build, processor, macOS version and mode match. A **SKIP** leaves the Rosetta check untested.
- **LIMITED** means macOS 27 or later lacks Tuckbar’s hosted interface. In `mirror` mode the row is available and Tuckbar leaves the original icons in place. The script exits with status 2.
- **FAIL** means the bundle or diagnostic needs investigation. Record the failed step before claiming support for that Mac.

## Optional checks on another Mac

Use the same build on each Mac. If Command Line Tools are available, run the command above with the matching project files. For the desktop check, quit any other copy of Tuckbar and pause competing menu bar managers first.

1. Open Tuckbar normally. Review the Accessibility request. Once access is granted, click the tray during startup. After placement settles, compare the two rows and check for duplicates. Right-click and choose **Copy Hiding Status** to record the outcome without app names or badge values.
2. On macOS 12–26, check the divider with an ordinary app icon on its left and a pinned icon on its right. Verify that Tuckbar, Apple controls and any iStat meters stay accessible. Check a second arrangement with a protected item among the app icons.
3. Open a menu and a popover from the row. Each click should trigger one action. Check a secondary menu if the app offers one.
4. Pin and unpin an app, launch another app with a menu bar icon, then try **Show All Items** and **Resume Hiding**. In `mirror` mode, verify that the originals remain available throughout.
5. If a second display is available, switch displays and check the row’s position. Quit Tuckbar and confirm the system bar is restored.

Record the build, macOS version, processor, mode and the outcome of each check. Leave out private labels, screenshots and unread counts.
