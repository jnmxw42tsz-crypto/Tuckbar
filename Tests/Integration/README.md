# Live menu bar checks

Start with `bash test.sh` for the offscreen tests. The optional Classic check builds for the current Mac on macOS 12 or later. The hosted suites require the supported macOS 27 menu bar. They temporarily change menu bar visibility and may show test icons, menus or popovers. Test drawers are transparent and ignore mouse input. Leave the menu bar alone while the checks run.

## Test the classic extras bar separately

`Classic` is opt-in and excluded from `all`. It can run while Tuckbar is open. Use a fresh private folder and leave this fixture closed until the runner starts it.

```sh
classic=$(mktemp -d "${TMPDIR:-/tmp}/tuckbar-classic.XXXXXXXX")
bash Tests/Integration/run.sh --build "$classic" Classic
bash Tests/Integration/run.sh --run "$classic" Classic
```

The runner checks its own existing Accessibility access without prompting. A missing grant prints `SKIP` and exits with status 2 before starting the helper. Once authorized, the runner launches a single helper that may briefly show a test icon. It checks the child's bundle, executable, PID and menu item identifier, requests one primary action through Tuckbar's normal click path and counts the child's replies through shutdown. The helper removes the icon before exiting. The runner never applies a visibility filter.

To check the live icon reader in the same isolated process, run the following command. It uses a temporary button that changes from clear to blue, red and back to clear. The test checks the image bytes supplied by the button, rejects ambiguous images and verifies recovery before the single click. This requires no screen recording and does not interact with messaging apps.

```sh
TUCKBAR_CLASSIC_ARTWORK=1 bash Tests/Integration/run.sh --run "$classic" Classic
```

On macOS 27 or later, the system may withhold the helper's extras bar. In that case the runner reports `SKIP` without sending a click. A passing result reports separately whether macOS supplied a frame. The action check alone cannot verify divider placement or physical Intel hardware.

## Build hosted checks without launching

From the project root, use the Xcode Command Line Tools to build the test apps in a fresh private folder. On some Macs, helpers launched from a temporary directory expose their controls through Accessibility but never appear in the system bar. If you have write access to `/Applications`, you can choose a separate temporary folder there for the native slot checks.

```sh
qa=$(mktemp -d /Applications/TuckbarQA.XXXXXXXX)
bash Tests/Integration/run.sh --build "$qa" all
```

For a build outside Applications, use `qa=$(mktemp -d "${TMPDIR:-/tmp}/tuckbar-qa.XXXXXXXX")` instead. Keep the test folder separate from any installed copy of Tuckbar.

## Run a verified hosted build

Quit the regular copy of Tuckbar first. Each test app needs existing Accessibility access. The runner checks bundle identifiers, executable names and signatures before launching. It does not grant permissions, replace Tuckbar or quit your apps.

```sh
bash Tests/Integration/run.sh --run "$qa" all
```

`all` includes the following three suites. Use one name in place of `all` to build or run a single suite.

| Suite | What it checks |
| --- | --- |
| `Controller` | A first button delayed by 12 seconds, adding, removing and restoring a second button while hidden, live icon updates, display placement, pinning, relaunch, pause and resume |
| `Artwork` | Changes to images exposed by the synthetic menu items |
| `Click` | Primary and secondary actions, menus, popovers and slow responses. Use the option below to check refusals. |

The click helpers and the primary artwork helper request a position near the right edge in their own settings. This gives them a better chance of receiving real controls on a crowded display. Click checks require two distinct, nonoverlapping controls before hiding and again after restoration. An unresolved slot alone is insufficient.

### Check temporary access to one app

Use the verified Click test build above. For this test, use a private test directory under Applications. A helper in a temporary folder may be able to register its icon before filtering but get no slot back during a selective reveal. The availability check does not start helpers or ask for permissions.

```sh
"$qa/TuckbarClickQA.app/Contents/MacOS/TuckbarClickQA" --check-availability
TUCKBAR_CHECK_TEMPORARY_ICON=only bash Tests/Integration/run.sh --run "$qa" Click
```

The focused run hides two disposable icons. One is deliberately absent from the drawer catalog. It checks cancellation, Option-click, the idle return, a primary refusal supplied at the controller boundary, and a real secondary refusal from a fixture with no menu action. It requires three consecutive complete host readings at each expected layout and checks the helpers for unintended actions. The fixture receives events through the transparent drawer buttons. No pointer movement or real desktop click is required. The visible feedback panel and outside-click monitoring are disabled during this isolated check.

Use `TUCKBAR_CHECK_TEMPORARY_ICON=1` to run these checks after the normal Click suite.

### Check an already running app on a crowded bar

After building the controller, use the following command on a display with little space for additional icons.

```sh
TUCKBAR_CHECK_CROWDED_BAR=1 bash Tests/Integration/run.sh --run "$qa" Controller
```

The test pauses grouping, keeps previously discovered apps in their native positions for this run and starts a helper. Two readings must find one collapsed slot, no directly usable host button and the same single control in the helper’s extras bar. After grouping resumes, the test checks the recovered identity and clicks only that fixture once. It reports a skip if a native button becomes available before recovery. No other app’s position preference changes.

### Exercise both image formats

After building `all` or `Artwork`, enable both extra checks for one run. The diagnostic compares the verified host and owner handles. The scalar check independently reads an image supplied as a single data value, verifies the colors in the actual drawer, then removes the image and restores the default array. It reports a skip if the system only exports the array.

```sh
TUCKBAR_ARTWORK_DIAGNOSTICS=1 TUCKBAR_CHECK_SCALAR_IMAGE=1 bash Tests/Integration/run.sh --run "$qa" Artwork
```

## Recover a pin with no native button

Run this separate case with the helper under `/tmp`. On some systems the helper has a native slot while hiding is paused, then loses it when filtering resumes. Leave another supported menu bar app running so the filter has an item to hide. Set the flag only for this run.

```sh
missing=$(mktemp -d /tmp/TuckbarMissingPin.XXXXXXXX)
bash Tests/Integration/run.sh --build "$missing" Controller
TUCKBAR_CHECK_MISSING_PIN=1 bash Tests/Integration/run.sh --run "$missing" Controller
```

The helper launches without a button while hiding is paused. It publishes the button only after the filter is active. Two independent readings must find the helper’s control and no native slot. The test checks the localized warning and accessibility text, then repeats the process with an unpin while paused. One drawer button must trigger exactly one helper action.

The test reports `SKIP` if no other app can be hidden or macOS gives the helper a native slot under the filter. Run the regular Controller suite separately to verify native pinning.

### When the controller also has no native slot

A complete reading needs a live menu bar button. If you have write access to `/Applications`, use the `$missing` build above to run just the controller there. This checks both bundles, leaves the helper in `/tmp` and removes the temporary controller copy on exit. The original build stays in place.

```sh
(
  set -eu
  helper="${missing:?}/primary/TuckbarStatusFixture.app"
  host=$(mktemp -d /Applications/TuckbarPinQA.XXXXXXXX)
  controller="$host/TuckbarControllerQA.app"
  trap 'rm -rf "${host:?}/TuckbarControllerQA.app" && rmdir "$host"' EXIT
  ditto "$missing/TuckbarControllerQA.app" "$controller"
  codesign --verify --strict "$controller"
  codesign --verify --strict "$helper"
  [ "$(plutil -extract CFBundleIdentifier raw "$controller/Contents/Info.plist")" = local.tuckbar.ControllerQA ]
  [ "$(plutil -extract CFBundleIdentifier raw "$helper/Contents/Info.plist")" = local.tuckbar.StatusFixture ]
  TUCKBAR_CHECK_MISSING_PIN=1 "$controller/Contents/MacOS/TuckbarControllerQA" \
    "$helper/Contents/MacOS/TuckbarStatusFixture"
)
```

## Optional checks with running apps

**Select `Native` explicitly. It is never part of `all`.** This suite temporarily hides, pins and restores supported ChatGPT, Codex and WeChat controls. It checks the artwork those apps expose and whether iStat Menus stays in the bar. It checks available actions without clicking these apps. Its output includes app identifiers, versions, button counts and status categories. Review it before sharing.

```sh
native=$(mktemp -d "${TMPDIR:-/tmp}/tuckbar-native.XXXXXXXX")
bash Tests/Integration/run.sh --build "$native" Native
bash Tests/Integration/run.sh --run "$native" Native
```

The Native suite reports SKIP with status 2 when it cannot verify any supported chat control. A pass requires exercising the drawer and checking restoration.

For a setup with three iStat Menus buttons, run this extra check while the messaging apps stay hidden. It looks for the same action-capable controls across several readings and compares accessible titles, values and value descriptions in memory for about seven seconds. The output reports whether each field changed and omits the readings themselves. Static labels or unavailable fields can leave this check inconclusive even when the graphic is updating.

```sh
TUCKBAR_CHECK_ISTAT_UPDATES=1 bash Tests/Integration/run.sh --run "$native" Native
```

## Results

Each suite exits with `0` for success, `1` for a failed check or `2` for a blocked start. Review skipped checks separately. A fixture can verify image updates even when a messaging app exposes no readable status.

The controller checks placement on up to two connected displays without moving the pointer. Removing a sibling requires a complete group from the owning app, followed by two consistent observations of the change. The controller also tests the same sequence after unpinning when the host and owner provide identical buttons. It reports a skip if that identity check fails. Changing the primary display, disconnecting a screen and clicking real iStat controls are manual checks. Remove the temporary test folders when finished and reopen your regular copy of Tuckbar.
