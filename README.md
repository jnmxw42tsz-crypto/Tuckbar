<p align="center"><img src="docs/icon.png" width="88" height="88" alt=""></p>
<h1 align="center">Tuckbar</h1>
<p align="center">Open your Mac’s menu bar icons in a second row.</p>
<p align="center"><strong>English</strong> · <a href="README.zh-CN.md">简体中文</a></p>

![The tray above six sample icons and a settings button. The same example count appears on the tray and chat icon.](docs/preview.svg)

*Illustration with sample icons and an example unread count.*

**1.4 pre-release · Source only · MIT**

Tuckbar groups extra menu bar icons behind a single button. Click it to open a second row, then click an icon to open the app’s own menu or popover. Live meters such as iStat Menus stay in the system bar.

The universal build targets **macOS 12 Monterey and later** on Apple silicon and Intel. Native and Rosetta startup checks passed on macOS 27.2.1. [See the compatibility matrix](docs/COMPATIBILITY.md) for the desktop checks still needed on Tahoe, earlier systems and Intel hardware.

## Build from source

Use a Mac with Git and recent Xcode Command Line Tools. Download and extract the source ZIP or clone the repository. Open Terminal in the folder containing `build.sh` and run the following commands.

```sh
bash test.sh
bash build.sh
```

The scripts use the local Swift and Clang tools. They download no packages and leave installed apps alone. The result is **`build/Tuckbar.app`**. You can [check compatibility](docs/COMPATIBILITY.md) before opening the tray.

## Install and grant access

1. Quit any older copy of Tuckbar and pause other menu bar managers.
2. Move `build/Tuckbar.app` to **Applications** and open it there. Look for three dots over a tray in the menu bar. Tuckbar has no permanent Dock icon.
3. Follow the prompt to enable **Accessibility** for **Tuckbar**. Once authorized, Tuckbar automatically looks for buttons it can group.

| macOS | Where to grant access |
| --- | --- |
| 12 Monterey | System Preferences → Security & Privacy → Privacy → Accessibility |
| 13 through 26, including Tahoe | System Settings → Privacy & Security → Accessibility |
| 27 | System Settings → Privacy & Security → Device Control and Data Access |

A local build has an ad hoc signature. macOS may block a copy downloaded or transferred from another Mac. If that happens, build from trusted source on the destination Mac or use a Developer ID-signed, notarized release when available. Keep macOS security protections enabled.

## Choose what stays in the menu bar

Right-click the tray and choose **Keep in Menu Bar**. Check an app to leave its original buttons under macOS control and exclude it from the row and unread total. Tuckbar remembers the preference. To keep both chat indicators visible, choose **Keep ChatGPT and WeChat Live in Menu Bar**.

**On macOS 12 through 26**, Tuckbar can hide one continuous group of icons to the left of a divider. It checks the divider position and confirms that the tray, pinned apps, system controls and meters stay accessible. If it cannot verify the layout, it leaves or restores the originals and shows supported buttons in the second row.

Tuckbar positions the divider automatically. If you need to adjust the group, follow these steps.

1. Right-click the tray and choose **Adjust Divider…**.
2. Hold Command and drag the vertical line to the right of the icons to hide. Keep the tray, pinned apps, system controls and meters to its right.
3. Choose **Resume Hiding**. To reset the position later, choose **Place Divider Automatically**.

**On macOS 27 or later**, Tuckbar uses the system’s [private menu bar interface](Sources/MenuVisibility.m) when available. If it’s unavailable, the second row mirrors supported buttons and leaves the originals visible.

## Use the second row

| To | Action |
| --- | --- |
| Open or close the row | Click the tray. Esc or a click outside also closes it. |
| Open an item | Click the icon. Right-click or Control-click requests a secondary menu if supported. |
| Navigate a long row | Scroll or use ←, →, Tab and Shift-Tab. Press Return or Space to activate. |
| Open options | Right-click the tray or click the sliders at the end of the row. |
| Reach a menu that opened offscreen | Choose **Show All Items**, use the original icon, then choose **Resume Hiding**. |
| Start with your Mac | On macOS 13 or later, enable **Open at Login** in the tray menu. |
| Stop grouping | Choose **Quit Tuckbar** to release the original icons. |

## Live icons and unread counts

**Prefer Live Icons** is off by default. With it enabled, Tuckbar requests each button’s current image while the row is open. If the image is missing, ambiguous or stale, it uses the app’s [static menu bar symbol](Sources/StatusGlyph.swift) or app icon. Closing the row discards live images. Small teal numbers distinguish multiple buttons from the same app.

The tray counts each [supported messaging app](Sources/BadgeTotal.swift) in the row once. Totals above 99 display as `99+`. WeChat can provide a number through the menu button or Dock badge. After a positive Dock reading, Tuckbar uses the Dock for that running instance. A dot alone adds zero. ChatGPT and Codex never add to the total.

In [1.3 testing](docs/VALIDATION.md), idle ChatGPT 26.1212.32238 and WeChat 4.1.5 supplied static symbols. Real ChatGPT blue-dot and WeChat dot-only transitions remain unverified. Use **Keep in Menu Bar** if seeing the original indicator matters.

## Access and privacy

Accessibility lets Tuckbar identify buttons, read available labels, images and counts, and request the action you click. It observes clicks to dismiss the row and handle the clock. On macOS 12 through 26, the divider check uses only the window level and bounds of status items. This happens locally without capturing the screen, opening conversations or uploading data.

## Troubleshooting

- **macOS says the app requires a newer version.** Version 1.3 required macOS 27. Build 1.4 from this source and open the new copy in Applications. On macOS 12–26 the app selects divider mode.
- **Tuckbar still asks for access.** Confirm you opened the installed copy. Toggle its permission off and on. If needed, remove only the old Tuckbar entry and add `/Applications/Tuckbar.app` again.
- **An icon is missing.** Choose **Show All Items** and check the app’s own icon preference. Where available, check **System Settings → Menu Bar → Allow in the Menu Bar**. Choose **Resume Hiding** to rescan.
- **A button appears in both rows.** Check the tray menu for **Second row · Originals visible**. On macOS 12 through 26, try [adjusting the divider](#choose-what-stays-in-the-menu-bar).

## Development and license

[Contributing](CONTRIBUTING.md) · [Compatibility](docs/COMPATIBILITY.md) · [Validation record](docs/VALIDATION.md) · [Release procedure](docs/RELEASING.md)

The [MIT license](LICENSE) covers Tuckbar’s code and original artwork. Each build includes a copy. Other apps’ icons are loaded locally and remain the property of their respective owners.
