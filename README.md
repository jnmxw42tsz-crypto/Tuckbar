<p align="center"><img src="docs/icon.png" width="88" height="88" alt=""></p>
<h1 align="center">Tuckbar</h1>
<p align="center">Open your Mac’s menu bar icons in a second row.</p>
<p align="center"><strong>English</strong> · <a href="README.zh-CN.md">简体中文</a></p>

<p align="center"><strong>Tuckbar 1.4.3 · Build 14</strong> · <a href="https://github.com/jnmxw42tsz-crypto/Tuckbar/releases/tag/v1.4.3">Pre-release notes</a></p>
<p align="center"><strong><a href="https://github.com/jnmxw42tsz-crypto/Tuckbar/releases/download/v1.4.3/Tuckbar-1.4.3-macOS-arm64.zip">Download for Apple silicon (ZIP)</a></strong> · <strong><a href="https://github.com/jnmxw42tsz-crypto/Tuckbar/releases/download/v1.4.3/Tuckbar-1.4.3-macOS-universal.zip">Download Universal (Intel and Apple silicon)</a></strong></p>
<p align="center"><a href="https://github.com/jnmxw42tsz-crypto/Tuckbar/releases/download/v1.4.3/Tuckbar-1.4.3-macOS-arm64.zip.sha256">Apple silicon SHA-256</a> · <a href="https://github.com/jnmxw42tsz-crypto/Tuckbar/releases/download/v1.4.3/Tuckbar-1.4.3-macOS-universal.zip.sha256">Universal SHA-256</a> · <a href="https://github.com/jnmxw42tsz-crypto/Tuckbar/releases/download/v1.4.3/Tuckbar-v1.4.3-source.zip">Source code (ZIP)</a> · <a href="https://github.com/jnmxw42tsz-crypto/Tuckbar/releases/download/v1.4.3/Tuckbar-v1.4.3-source.zip.sha256">Source SHA-256</a></p>

![The tray above six sample icons and a settings button. The same example count appears on the tray and chat icon.](docs/preview.svg)

*Illustration with sample icons and an example unread count.*

Tuckbar groups extra menu bar icons behind a single button. Click it to open a second row, then click an icon to open the app’s own menu or popover. Live meters such as iStat Menus stay in the system bar.

Both downloads target **macOS 12 Monterey and later**. On macOS 28 and later, mirror mode keeps the original icons visible while the second row is available. See the [compatibility notes](docs/COMPATIBILITY.md) for test coverage.

## Install and grant access

For a Mac with an M-series chip, download the [**Apple silicon ZIP**](https://github.com/jnmxw42tsz-crypto/Tuckbar/releases/download/v1.4.3/Tuckbar-1.4.3-macOS-arm64.zip). For Intel Macs, or if you’re unsure which chip you have, choose the [**universal ZIP**](https://github.com/jnmxw42tsz-crypto/Tuckbar/releases/download/v1.4.3/Tuckbar-1.4.3-macOS-universal.zip). Install one copy. Both run natively without Rosetta or Xcode.

If macOS warns about an Intel app becoming incompatible with macOS 28, select the app in Finder and press **⌘I**. For an older universal copy of Tuckbar, clear **Open using Rosetta** if it is checked. Build 14 asks Finder to use the native version automatically. [Apple explains the warning and how to identify Intel apps.](https://support.apple.com/en-us/102527)

> [!IMPORTANT]
> This pre-release uses an ad hoc signature. It has no Developer ID signature or Apple notarization, so macOS may block it. [Apple’s guide to opening downloaded apps](https://support.apple.com/en-us/102445)

1. Quit any older copy of Tuckbar and pause other menu bar managers.
2. Double-click the ZIP, drag `Tuckbar.app` to **Applications**, then open it from there.
3. Grant **Tuckbar** Accessibility access when prompted. macOS may ask again after an update. Click the tray with three dots in the menu bar to open the second row. Tuckbar has no permanent Dock icon.

| macOS | Where to grant access |
| --- | --- |
| 12 Monterey | System Preferences → Security & Privacy → Privacy → Accessibility |
| 13 through 26, including Tahoe | System Settings → Privacy & Security → Accessibility |
| 27 | System Settings → Privacy & Security → Device Control and Data Access |

**Can’t find the tray?** If Tuckbar is running, open it again from Applications and choose **Open Row**. If you see **Options** instead, use **Organize Icons…** to add apps or **Resume Hiding** to end a pause. Closing the overview keeps Tuckbar running.

## Choose what stays in the menu bar

Right-click the tray and choose **Organize Icons…**. Drag an app right to include it in the second row or left to take it out. The **+** and **−** buttons and arrow keys do the same thing. Search by name or press **⌘R** to refresh. The organizer lists apps with detected menu bar buttons. Locked entries explain why they cannot move separately.

For a quick exception, right-click the tray and choose **Keep in Menu Bar**. Check an app to leave its original buttons under macOS control and exclude it from the row and unread total. Tuckbar remembers the preference. To keep both chat indicators visible, choose **Keep ChatGPT and WeChat Live in Menu Bar**.

**On macOS 12 through 26**, Tuckbar can hide one continuous group of icons to the left of a divider. It checks the divider position and confirms that the tray, pinned apps, system controls and meters stay accessible. A click during setup waits for these checks to finish. The row includes the buttons Tuckbar confirmed it moved and accessible overflow buttons. If placement fails, Tuckbar restores the originals and keeps previously detected overflow available. If an app supplies no button position, Tuckbar checks the app’s own list of visible buttons. An item can be absent from the row while its position remains uncertain.

Tuckbar positions the divider automatically. Right-click the tray to see how many icons it moved and how many were already outside the bar. **Place Divider Automatically** resets a manual position and retries. For a custom boundary, follow these steps.

1. Right-click the tray and choose **Adjust Divider…**.
2. Hold Command and drag the vertical line to the right of the icons to hide. Keep the tray, pinned apps, system controls and meters to its right.
3. Choose **Resume Hiding**. To reset the position later, choose **Place Divider Automatically**.

**On macOS 27**, Tuckbar can hide icons by app through the system’s [private menu bar interface](Sources/MenuVisibility.m). In this **hosted mode**, you can temporarily return a single app’s icon to the menu bar. On macOS 28 and later, Tuckbar uses mirror mode until this private interface is verified on that system, so the second row remains available while original icons stay visible.

### Optional macOS-native app hiding

In hosted mode on macOS 27, right-click the tray and choose **Use macOS Native App Hiding**. This experimental mode changes only verified third-party app switches so Control Center and its four-circle group can stay in the menu bar. Apps without an independent switch may stay there too. Changing and restoring these switches still needs desktop testing.

On first use, Tuckbar asks you to select the Control Center preferences file `group.com.apple.controlcenter.plist`. Cancel to keep your current mode. Tuckbar saves a file access bookmark and recovery record locally so it can try to restore its changes on quit or after an interruption. If recovery is pending, right-click the tray and choose **Retry Recovery** or **Choose Control Center Preferences…**. Full Disk Access is unnecessary.

## Use the second row

| To | Action |
| --- | --- |
| Open or close the row | Click the tray. Esc or a click outside also closes it. |
| Open an item | Click the icon. Right-click or Control-click requests a secondary menu if supported. |
| Navigate a long row | Scroll or use ←, →, Tab and Shift-Tab. Press Return or Space to activate. |
| Open options | Right-click the tray or click the sliders at the end of the row. |
| Show one original icon temporarily | In hosted mode, Option-click the icon in the row. With the keyboard, select it and press Option+Return or Option+Space. |
| Start with your Mac | On macOS 13 or later, enable **Open at Login** in the tray menu. |
| Stop grouping | Choose **Quit Tuckbar** to release the original icons. |

### Show one original icon in the menu bar

On macOS 27 in hosted mode, **Option-click an app in the second row** to put its original icon back temporarily. Click that icon in the menu bar to open it. Your other hidden icons stay tucked away, and your **Keep in Menu Bar** choices stay the same.

For WARP and Cockpit Tools, a regular click first brings back the original button and checks its position and owner. If a safe click is possible, Tuckbar tries once. If you see the icon but no popover, click the original yourself. On macOS 28 and later, use the original directly in the menu bar.

If an app offers only a menu action, Tuckbar uses it once. When an app explicitly reports that it doesn’t support a click or right-click, Tuckbar tries to show the original icon automatically. You can then click it yourself. If left alone, the icon hides again after about 12 seconds. Clicking it extends the timer to about 30 seconds. Clicking elsewhere, choosing a menu item or reopening the row hides it sooner.

Tuckbar needs to verify that the app has a single menu bar button and that there’s space for it. System controls and apps with multiple buttons don’t support this shortcut. It’s also unavailable in divider mode on macOS 12 through 26. If Tuckbar can’t show just that icon, it won’t switch to **Show All Items**.

**Custom Control Center groups** can lose their clickable button when macOS hides them. Option-clicking a system control explains this limit without pressing it. To use the original group in that case, choose **Show All Items** from the tray menu. Other hidden items also return until you choose **Resume Hiding**.

## Live icons and unread counts

**Prefer Live Icons** starts on. A saved choice to turn it off is respected. With it enabled, Tuckbar [asks the app for the verified button’s current image](Sources/ArtworkReader.swift) while the row is open. If the image is missing, ambiguous or stale, it uses the app’s [static menu bar symbol](Sources/StatusGlyph.swift) or app icon. A bundled symbol preserves the app’s design but cannot show changing state on its own. The iKuuu wordmark, for example, conveys no connection status. Closing the row discards live images. Small teal numbers distinguish multiple buttons from the same app.

The tray counts each [supported messaging app](Sources/BadgeTotal.swift) in the row once. Totals above 99 display as `99+`. WeChat can provide a number through the menu button or Dock badge. After a positive Dock reading, Tuckbar uses the Dock for that running instance. A dot alone adds zero. ChatGPT and Codex never add to the total.

Some apps provide only a static icon or a number. If you need to see an app’s own notification dot or live status at all times, choose **Keep in Menu Bar**.

## Access and privacy

Accessibility lets Tuckbar identify buttons, read available labels, images and counts, and request the action you click. It observes mouse presses and releases to dismiss the row, hide a temporary icon again and handle the clock. On macOS 12 through 26, the divider check uses only the window level and bounds of status items. Tuckbar uses no screen recording or screenshots. It processes these signals locally, without opening conversations or uploading data.

## Troubleshooting

- **macOS says the app is incompatible.** Check that your Mac runs macOS 12 or later and that you opened the updated copy in Applications. Intel Macs require the universal ZIP.
- **Tuckbar still asks for access.** Confirm you opened the installed copy. Toggle its permission off and on. If needed, remove only the old Tuckbar entry and add `/Applications/Tuckbar.app` again.
- **An icon is missing.** Choose **Show All Items** and check the app’s own icon preference. Where available, check **System Settings → Menu Bar → Allow in the Menu Bar**. Choose **Resume Hiding** to rescan.
- **An icon still appears in both rows.** On macOS 12 through 26, right-click the tray and choose **Place Divider Automatically**. If the problem persists, **Copy Hiding Status** copies just the app and macOS versions, the placement result and icon totals. No screenshot is needed. On newer systems, **Second row · Originals visible** indicates mirror mode.

## Build from source

Use a Mac with Git and recent Xcode Command Line Tools. Download and extract the [1.4.3 source ZIP](https://github.com/jnmxw42tsz-crypto/Tuckbar/releases/download/v1.4.3/Tuckbar-v1.4.3-source.zip). In Terminal, open the folder containing `build.sh` and run the following commands.

```sh
bash test.sh
bash build.sh
```

For an Apple silicon-only build, run `bash build.sh --arm64-only`. It writes `build/arm64/Tuckbar.app`, separate from the universal build.

The scripts use the local Swift and Clang tools. They download no packages and leave installed apps alone. The default universal build is **`build/Tuckbar.app`**. You can [check compatibility](docs/COMPATIBILITY.md) before opening the tray.

## Development and license

[Contributing](CONTRIBUTING.md) · [Compatibility](docs/COMPATIBILITY.md) · [1.3 validation record](docs/VALIDATION.md) · [Release procedure](docs/RELEASING.md)

The [MIT license](LICENSE) covers Tuckbar’s code and original artwork. Each build includes a copy. Other apps’ icons are loaded locally and remain the property of their respective owners.
