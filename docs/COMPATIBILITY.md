# Tuckbar 1.4 compatibility

The universal app targets macOS 12 Monterey and later on Intel and Apple silicon Macs that support the installed system. A successful command-line check means the executable loaded and selected the expected menu bar mode. Opening a real menu and restoring its icon need a separate desktop test.

## Verification matrix

**1.4 build 5 · 16 December 2026**. The local test Mac runs macOS 27.2.1 (26B131) on Apple silicon. The target M2 Mac running Tahoe 26.3.1 was unavailable for testing.

| System | Processor or runtime | Expected mode | Command-line check | Desktop check |
| --- | --- | --- | --- | --- |
| macOS 12 Monterey | Intel and Apple silicon | `classic` | Pending | Pending |
| macOS 13 Ventura through 15 Sequoia | Intel and Apple silicon | `classic` | Pending | Pending |
| macOS 26 Tahoe, including 26.3.1 | Intel and Apple silicon | `classic` | Pending | Pending |
| macOS 27.2.1 | Apple silicon | `hosted` | Passed | Isolated fixture only |
| macOS 27.2.1 | Intel code under Rosetta | `hosted` | Passed | Pending |

The [1.3 validation record](VALIDATION.md) covers an earlier build. Rosetta runs Intel code on Apple silicon using the current Mac’s operating system. Native Intel and older macOS checks remain separate.

### What passed locally

- The extracted application matched the build byte for byte, including its executable, local signature, license and localized resources. Both CPU slices passed strict signature checks. The bundle and both executable slices specify macOS 12.0. The compatibility check rejected an unchanged 1.3 bundle with a 27.0 minimum before attempting to launch it.
- The extracted executable completed its startup diagnostic on both architectures. Each reported build 5 and selected `hosted` on macOS 27.2.1. The diagnostic exits before creating a tray button. The application uses an ad hoc signature and has no Apple notarization ticket.
- Both native and translated runs of `bash test.sh` passed the same 4,598 numbered checks, 26 drawer badge updates and 19 state transitions. They also passed the simulated divider lifecycle, artwork provider and offline packaging tests. The distribution tools in the release tests are simulated.
- The mode selector chose `classic` for major versions 12 through 26 without evaluating the hosted interface. Simulated layouts included a 37-point menu bar, stacked displays, protected meters, placement failure, owner changes and recovery after an unanswered scan. These tests cannot establish how a physical Tahoe menu bar will place a divider.
- An isolated native desktop check located a temporary fixture’s own status button, obtained its frame and delivered exactly one primary action. The fixture exited after the check. It did not operate the installed copy of Tuckbar or hide other applications’ icons.

The full app’s first launch, actual folding, menu and popover placement, pinning and restoration on Tahoe still need a desktop check. Real ChatGPT blue-dot and WeChat dot-only transitions also remain unverified. The color transitions in the test suite use generated samples.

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

1. Open Tuckbar normally. Review the Accessibility request. Once access is granted, check that the tray opens the second row.
2. On macOS 12–26, check the divider with an ordinary app icon on its left and a pinned icon on its right. Verify that Tuckbar, Apple controls and any iStat meters stay accessible. Check a second arrangement with a protected item among the app icons.
3. Open a menu and a popover from the row. Each click should trigger one action. Check a secondary menu if the app offers one.
4. Pin and unpin an app, launch another app with a menu bar icon, then try **Show All Items** and **Resume Hiding**. In `mirror` mode, verify that the originals remain available throughout.
5. If a second display is available, switch displays and check the row’s position. Quit Tuckbar and confirm the system bar is restored.

Record the build, macOS version, processor, mode and the outcome of each check. Leave out private labels, screenshots and unread counts.
