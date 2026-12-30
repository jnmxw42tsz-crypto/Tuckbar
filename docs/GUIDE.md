# Tuckbar user guide

[Home](../README.md) · [简体中文](GUIDE.zh-CN.md) · [1.4.4 pre-release · Build 21](https://github.com/jnmxw42tsz-crypto/Tuckbar/releases/tag/v1.4.4-build21)

## Install or update

Requires macOS 12 Monterey or later. Download **one** ZIP. The release includes SHA-256 checksums.

| Mac | Download |
| --- | --- |
| Apple silicon | [Tuckbar-1.4.4-build21-macOS-arm64.zip](https://github.com/jnmxw42tsz-crypto/Tuckbar/releases/download/v1.4.4-build21/Tuckbar-1.4.4-build21-macOS-arm64.zip) |
| Intel, Apple silicon or unsure | [Tuckbar-1.4.4-build21-macOS-universal.zip](https://github.com/jnmxw42tsz-crypto/Tuckbar/releases/download/v1.4.4-build21/Tuckbar-1.4.4-build21-macOS-universal.zip) |

> [!IMPORTANT]
> This build has an ad hoc signature. It lacks Developer ID signing and Apple notarization. macOS may block it. See [Apple’s guide to downloaded apps](https://support.apple.com/en-us/102445).

1. Quit the old copy of Tuckbar and pause other menu bar managers.
2. Unzip the download, move `Tuckbar.app` to **Applications** and open it there.
3. Allow **Tuckbar** to use Accessibility. Setup continues automatically. Updates may require a new grant.

| macOS | Where to grant access |
| --- | --- |
| 12 | System Preferences → Security & Privacy → Privacy → Accessibility |
| 13–26 | System Settings → Privacy & Security → Accessibility |
| 27 | System Settings → Privacy & Security → Device Control and Data Access |

## Choose your icons

Right-click the three-dot tray and select **Organize Icons…**. Moving an app moves all its buttons. Tuckbar remembers your choices. Locks explain why some items, including live meters like iStat Menus, stay in the menu bar.

iStat Menus has one locked entry for all its meters. The readings stay in the menu bar. If iStat is running but the entry is missing, close the second row and leave **Organize Icons** open. Tuckbar checks again about every six seconds until it finds a meter. Press **⌘R** to check immediately.

On macOS 27, **Waiting for icons** means an app has more buttons than Tuckbar can currently read. The app stays visible while Tuckbar retries. Press **⌘R** to check again after the app finishes opening.

| Action | In the organizer |
| --- | --- |
| Move to the second row | Drag right, click **+** or press **→**. |
| Keep in the menu bar | Drag left, click **−** or press **←**. |
| Switch sides | Double-click a movable app. |
| Find an app | Press **⌘F** and type a name or bundle ID. In build 21, **Return** or **↓** selects an exact match first, including locked entries. |
| Refresh or close | **⌘R** refreshes. **Esc** clears the search, then closes. **⌘W** closes directly. |

For a quick exception, right-click the tray and check an app under **Keep in Menu Bar**. Its unread count leaves the tray total. **Show All Items** pauses hiding for this session, even if you change hiding modes or renew access. Choose **Resume Hiding** to apply your changes.

## Use the second row

Click the tray to open or close the row. To use **⌃⌥⌘T** from any app, enable **Toggle Row with ⌃⌥⌘T** in the tray menu. The shortcut is off by default. If it shows **Unavailable**, check for conflicts and toggle it off and on.

| Action | With the row open |
| --- | --- |
| Move | Scroll, use **←** or **→**, or press **Tab** or **Shift-Tab**. **Home** and **End** jump to either end. |
| Find by name | Type the first letters or digits. Repeat a letter to cycle through matches. Pause 0.8 seconds to start over. |
| Open a menu | Click, press **Return** or **Space**, or right-click for a secondary menu where supported. |
| Open options | Click the sliders at the end of the row or right-click the tray. |
| Close | Press **Esc** or click outside. |

Reopen Tuckbar from **Applications** or choose **About Tuckbar**. Choose **Open Row** to open the row as soon as Tuckbar finds the icons. If the row is empty, choose **Organize Icons…**. **Done** leaves Tuckbar running. **Open at Login** requires macOS 13 or later. **Quit Tuckbar** attempts to restore the originals.

## How hiding works

**macOS 12–26.** A divider hides one continuous group to its left. To set the boundary, choose **Adjust Divider…**, then ⌘-drag the divider just past the icons to hide. Keep the tray, pinned apps, meters and system controls to its right. Choose **Resume Hiding**. If placement fails, Tuckbar restores the originals. For duplicates, try **Place Divider Automatically**.

**macOS 27.** Hosted mode hides icons by app through a [private macOS interface](../Sources/MenuVisibility.m). If unavailable, or on macOS 28 and later, mirror mode keeps the originals visible alongside the second row.

**Custom Control Center groups.** When macOS hides a group such as the four-circle button, Tuckbar omits it from the second row and the organizer. Other apps stay hidden as configured. When the original button is visible, it may appear with a lock in the organizer’s **Menu Bar** column because macOS manages it.

### Optional native hiding on macOS 27

Tuckbar never enables **Use macOS Native App Hiding** automatically. If you turn it on in hosted mode, Tuckbar changes verified third-party menu bar switches so Control Center and its groups can stay visible. Apps without separate switches may stay visible too.

This feature is experimental. Select only `group.com.apple.controlcenter.plist` when prompted, or cancel to keep the current mode. Tuckbar stores a file access bookmark and recovery record locally. It tries to restore changes on quit or after an interruption. If recovery is pending, open **Options** and choose **Retry Recovery** or **Choose Control Center Preferences…**. Full Disk Access is unnecessary.

## Troubleshooting

- **Repeated permission prompts.** Open the copy in Applications. Toggle Tuckbar’s access off and on. If the prompt stays open, remove only the old Tuckbar entry with **−**, then use **+** to add `/Applications/Tuckbar.app`. Reopen Tuckbar and choose **Open Row** to check access.
- **Missing tray.** Reopen Tuckbar and choose **Try Again** if prompted. Hiding waits for a usable tray button.
- **Need a hidden Control Center group?** Right-click the tray, choose **Show All Items** and use the original group button in the menu bar. Choose **Resume Hiding** when done.
- **Missing app icon.** Choose **Show All Items**. Check the app’s icon setting and **System Settings → Menu Bar → Allow in the Menu Bar** where available. Choose **Resume Hiding** to rescan.
- **A menu won’t open.** Move any window covering the menu bar out of the way. Reopen the row after an app restarts or its button changes. Tuckbar avoids repeating a click when the result is uncertain.
- **Intel or Rosetta warning.** Use the universal ZIP on Intel. On Apple silicon, select Tuckbar in Finder, press **⌘I** and clear **Open using Rosetta** if checked. See [Apple’s Rosetta guide](https://support.apple.com/en-us/102527).

Some popovers, including WARP and Cockpit Tools, need their original button. In hosted mode, **Option-click** the icon or press **Option-Return** or **Option-Space**, then click the original if needed. This works for a single running app instance with one verified button and enough room, excluding system controls. The icon returns to the row after about 12 idle seconds or 30 seconds after a click.

## Live icons, counts and privacy

**Prefer Live Icons** is on by default. Tuckbar requests button images while the row is open and clears its image cache on close. A static symbol or app icon fills in when needed. Small teal numbers distinguish buttons from the same app.

To keep a cleared badge from returning when the row reopens, Tuckbar keeps a short fingerprint of the last badge reading in memory for each watched button. Removing the button from the row, turning off live icons or quitting clears that history.

The tray counts each [supported messaging app](../Sources/BadgeTotal.swift) in the row once, up to `99+`. WeChat can supply a number in its menu button’s title or status label. Tuckbar skips conflicting readings. After a positive Dock count, the Dock takes priority until WeChat restarts.

ChatGPT and Codex blue dots and WeChat red dots can appear when the app supplies the image or label. Dots alone add zero. ChatGPT and Codex are excluded from the total.

Accessibility lets Tuckbar identify buttons, read available labels, images and counts, and request menu actions. Tuckbar observes mouse presses and releases to dismiss the row, return temporary icons and handle the clock. Divider checks use window levels and bounds. All processing stays on your Mac. Tuckbar takes no screenshots, makes no recordings and uploads no data. Screen Recording access is unnecessary.

## Build and get help

With recent Xcode Command Line Tools installed, run these commands in the folder containing `build.sh`.

```sh
bash test.sh --unit-only
bash build.sh
bash Tests/Compatibility.sh build/Tuckbar.app
```

The universal app goes to `build/Tuckbar.app`. For Apple silicon only, run `bash build.sh --arm64-only` to create `build/arm64/Tuckbar.app`.

[Report a problem](https://github.com/jnmxw42tsz-crypto/Tuckbar/issues) with steps to reproduce it. On macOS 12–26, **Copy Hiding Status** copies the app and OS versions, placement result and icon totals.

[Compatibility](COMPATIBILITY.md) · [Contributing](../CONTRIBUTING.md) · [Release procedure](RELEASING.md) · [MIT license](../LICENSE)
