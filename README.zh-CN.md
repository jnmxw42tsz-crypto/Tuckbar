<p align="center"><img src="docs/icon.png" width="88" height="88" alt=""></p>
<h1 align="center">Tuckbar</h1>
<p align="center">点一下托盘，在 Mac 菜单栏下方展开第二排图标。</p>
<p align="center"><a href="README.md">English</a> · <strong>简体中文</strong></p>
<p align="center"><strong><a href="https://github.com/jnmxw42tsz-crypto/Tuckbar/releases/download/v1.4.1/Tuckbar-1.4.1-macOS-universal.zip">下载 Tuckbar 1.4.1 通用版（ZIP，2.2 MiB）</a></strong> · <a href="https://github.com/jnmxw42tsz-crypto/Tuckbar/releases/tag/v1.4.1">预发布说明</a> · <a href="https://github.com/jnmxw42tsz-crypto/Tuckbar/releases/download/v1.4.1/Tuckbar-1.4.1-macOS-universal.zip.sha256">SHA-256 校验文件</a></p>

![托盘按钮下方有六个示例图标和一个设置按钮。托盘和聊天图标显示同一个示例未读数。](docs/preview.svg)

*图标和未读数字均为示例。*

Tuckbar 自动把多余的菜单栏图标收进一个托盘按钮。点开托盘，再点第二排里的图标，即可打开对应应用的菜单或弹窗。iStat Menus 的实时读数会保留在系统菜单栏。

通用版面向 **macOS 12 Monterey 及以上版本**，包含 Apple 芯片与 Intel 两种架构的原生代码。在 macOS 27.2.1 上，原生和 Rosetta 启动检查均已通过。Tahoe、较早版本系统和 Intel 真机的验证进度见[兼容性记录](docs/COMPATIBILITY.md)。

## 安装与授权

[下载通用版 ZIP](https://github.com/jnmxw42tsz-crypto/Tuckbar/releases/download/v1.4.1/Tuckbar-1.4.1-macOS-universal.zip)，解压即可得到 `Tuckbar.app`，无需安装 Xcode 或自行编译。

> [!IMPORTANT]
> 此预发布版使用临时签名，尚未使用 Developer ID 签名，也未经 Apple 公证。macOS 可能会阻止打开。[查看 Apple 的安全说明](https://support.apple.com/zh-cn/102445)

1. 退出旧版 Tuckbar，暂停其他菜单栏管理工具。
2. 双击 ZIP 解压，将 `Tuckbar.app` 拖到「应用程序」文件夹，再从那里打开。
3. 按提示为 **Tuckbar** 开启「辅助功能」权限。点菜单栏里三个小点下方带托盘的图标，即可展开第二排。Tuckbar 不常驻程序坞。

| 系统版本 | 授权位置 |
| --- | --- |
| macOS 12 Monterey | 系统偏好设置 → 安全性与隐私 → 隐私 → 辅助功能 |
| macOS 13 至 26，含 Tahoe | 系统设置 → 隐私与安全性 → 辅助功能 |
| macOS 27 | 系统设置 → 隐私与安全 → 设备控制和数据访问 |

## 选择哪些图标留在菜单栏

右击托盘，选「保留在菜单栏」。勾选某个应用后，它的原始按钮由 macOS 管理，第二排和未读总数都会排除这个应用。Tuckbar 会记住你的选择。要同时保留两个聊天应用的原始提醒，可以选「在顶栏保留 ChatGPT 和微信实时图标」。

**在 macOS 12 至 26 上**，Tuckbar 每次只能收起分隔线左侧一段相邻的图标。它会检查分隔线位置，并确认托盘、勾选保留的应用、系统控件和实时读数仍可用。如果你在检查期间点了托盘，检查结束后第二排会自动打开。第二排显示确认收起的按钮，以及原本就超出顶栏显示范围的可用按钮。放置失败时会恢复原图标，第二排仍保留已识别的溢出按钮。应用没有提供按钮位置时，Tuckbar 会核对应用自己报告的可见按钮列表。如果仍无法确定图标是否已在顶栏，第二排可能暂时不显示它。

Tuckbar 默认自动放置分隔线。右击托盘可以查看收起了几个图标、原本就溢出了几个。选择「自动放置分隔线」可以清除手动位置并重试。需要自定范围时再按以下步骤操作。

1. 右击托盘，选「调整分隔线…」。
2. 按住 Command（⌘），把竖线拖到想收起的图标右侧。让 Tuckbar、勾选保留的应用、系统控件和实时读数都留在竖线右侧。
3. 选「恢复隐藏」。日后想重新交给 Tuckbar 安排，选「自动放置分隔线」。

**在 macOS 27 及以后版本上**，Tuckbar 会尝试通过[系统菜单栏的非公开接口](Sources/MenuVisibility.m)收起图标。接口不可用时，第二排仍能显示支持的按钮，原图标会留在菜单栏。

## 常用操作

| 想做什么 | 操作 |
| --- | --- |
| 展开或收起第二排 | 点托盘。按 Esc 或点其他位置也能收起 |
| 打开菜单 | 点图标。支持辅助菜单的应用也可以右击，或按住 Control 点按 |
| 浏览较长的第二排 | 滚动，或用左右方向键、Tab 和 Shift-Tab 移动。按回车或空格打开 |
| 打开选项 | 右击托盘，或点第二排末尾的滑块按钮 |
| 菜单弹到了屏幕外 | 选「显示所有项目」，用顶栏原始图标打开菜单，用完后选「恢复隐藏」 |
| 随登录启动 | macOS 13 及以上版本可在托盘菜单中勾选「登录时打开」 |
| 停止收起图标 | 选「退出 Tuckbar」，让原图标回到系统菜单栏 |

## 实时图标与未读数字

「优先显示实时图标」默认开启。以前明确关过的用户会保留原设置。开启后，Tuckbar 仅在第二排展开时[向应用请求对应按钮的当前图像](Sources/ArtworkReader.swift)。如果图像缺失、过期或无法确定对应的按钮，就使用[应用自带的静态菜单栏图案](Sources/StatusGlyph.swift)或应用图标。静态图案只能保留应用的样式，不能反映实时状态。例如，iKuuu 的标志不表示是否已连接。收起第二排后会丢弃实时图像。青绿色的小数字用于区分同一应用的多个按钮。

托盘汇总第二排中[受支持的消息应用](Sources/BadgeTotal.swift)的未读数。每个应用只计算一次，超过 99 时显示 `99+`。微信可以通过菜单栏按钮或程序坞角标提供数字。程序坞一旦显示有效正数，微信本次运行期间就以程序坞为准。单独的圆点不计入总数，ChatGPT 和 Codex 也不参与汇总。

[1.4.1 版的本机测试](docs/COMPATIBILITY.md)中，临时按钮的图像依次从无提示变为蓝点、红点，再恢复无提示。独立测试也核对了一次微信提供的真实未读数字。ChatGPT 蓝点和微信纯红点的真实出现与消失仍有待实测。若需要随时看到原始提醒，建议选「保留在菜单栏」。

## 权限与隐私

Tuckbar 通过辅助功能识别按钮、读取可用的标签、图像和未读数，并执行你点按的菜单操作。它还会检测鼠标点按，以便关闭第二排和处理系统时钟。在 macOS 12 至 26 上，判断分隔线位置时只读取状态栏窗口的层级、位置和大小。Tuckbar 不录屏、不截屏，也不请求屏幕录制权限。以上信息都在本机处理，无需打开聊天窗口或上传数据。

## 常见问题

- **提示系统版本过低。** 1.3 版要求 macOS 27。请安装上方的 1.4.1 通用版，并从「应用程序」打开新副本。macOS 12 至 26 会使用分隔线模式。
- **仍然提示授权。** 确认打开的是「应用程序」里的版本。先关闭再打开 Tuckbar 的辅助功能权限。若仍无效，只移除旧的 Tuckbar 条目，再添加 `/Applications/Tuckbar.app`。
- **两排里都找不到某个图标。** 先选「显示所有项目」，检查应用自己的菜单栏图标设置。若系统提供「系统设置 → 菜单栏 → 允许在菜单栏显示」，也检查对应开关。选「恢复隐藏」可以重新识别。
- **两排都出现同一个图标。** 在 macOS 12 至 26 上，右击托盘，选择「自动放置分隔线」。如果还有重复，选择「复制收起状态」即可取得应用与系统版本、收起结果和图标数量。无需提供截图。在更新的系统上，「第二排 · 原图标仍在顶栏」表示正在使用镜像模式。

## 从源码构建

在 Mac 上准备好 Git 和较新的 Xcode 命令行工具。下载并解压源码，或克隆本仓库。在终端进入包含 `build.sh` 的文件夹，依次运行以下命令。

```sh
bash test.sh
bash build.sh
```

脚本使用本机的 Swift 和 Clang，不下载额外依赖，也不会替换已安装的应用。构建完成后会生成 **`build/Tuckbar.app`**。打开托盘前，可以先运行[兼容性检查](docs/COMPATIBILITY.md)。

## 开发与许可

[贡献指南](CONTRIBUTING.md) · [兼容性记录](docs/COMPATIBILITY.md) · [验证记录](docs/VALIDATION.md) · [发布流程](docs/RELEASING.md)

Tuckbar 的代码和自制图标采用 [MIT 许可证](LICENSE)，构建出的应用也附有许可证副本。其他应用的图案从本机读取，相应权利归各自所有者。
