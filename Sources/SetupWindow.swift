import AppKit
import SwiftUI

enum SetupPage {
    case permission
    case failure(String)
    case unsupported
    case overview(OverviewState)
}

enum OverviewAction { case openRow, organize, resume, options }

struct OverviewState: Equatable {
    enum Phase { case discovering, ready, paused, recovery }
    let phase: Phase
    let icons: [NSImage]
    let bartenderRunning: Bool
    let note: String?

    var canOpen: Bool { phase == .discovering || (phase == .ready && !icons.isEmpty) }

    func accepts(_ action: OverviewAction) -> Bool {
        switch action {
        case .openRow: return canOpen
        case .organize: return phase == .paused || phase == .ready
        case .resume: return phase == .paused
        case .options: return true
        }
    }
}

private final class SetupPanel: NSWindow {
    var onQuit: (() -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased()
        if key == "q" && modifiers == .command, let onQuit {
            onQuit()
            return true
        }
        if (event.keyCode == 53 && modifiers.isEmpty) ||
            (key == "w" && modifiers == .command) {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
final class SetupWindow: NSObject, NSWindowDelegate {
    private let window = SetupPanel(
        contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable],
        backing: .buffered, defer: false
    )
    private let onCancel: () -> Void
    private let onAuthorize: () -> Void
    private let onRetry: () -> Void
    private let onQuit: () -> Void
    private let onOverview: (OverviewAction) -> Void

    init(onCancel: @escaping () -> Void, onAuthorize: @escaping () -> Void,
         onRetry: @escaping () -> Void, onQuit: @escaping () -> Void,
         onOverview: @escaping (OverviewAction) -> Void) {
        self.onCancel = onCancel
        self.onAuthorize = onAuthorize
        self.onRetry = onRetry
        self.onQuit = onQuit
        self.onOverview = onOverview
        super.init()
        window.title = "Tuckbar"
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.onQuit = onQuit
        window.delegate = self
    }

    var isVisible: Bool { window.isVisible || window.isMiniaturized }
    private var overview: OverviewState?
    private var presentation = 0
    var isOverview: Bool { overview != nil }

    func present(_ page: SetupPage) {
        presentation &+= 1
        render(page)
        bringForward()
    }

    /// Background discovery can finish while this window is minimized or
    /// another application is frontmost. Update in place without activating.
    func updateOverview(_ next: OverviewState) {
        guard isVisible, let overview, overview != next else { return }
        render(.overview(next))
    }

    private func render(_ page: SetupPage) {
        if case let .overview(state) = page { overview = state } else { overview = nil }
        // A permission grant or tray recovery can dismiss a prompt while
        // its action is queued. Never deliver it to a later presentation.
        let token = presentation
        let current = { [weak self] in self?.presentation == token ? self : nil }
        let host = NSHostingView(rootView: SetupContent(
            page: page, onCancel: { current()?.cancel() },
            onAuthorize: { current()?.onAuthorize() }, onRetry: { current()?.onRetry() },
            onQuit: { current()?.onQuit() }, onOverview: { current()?.onOverview($0) }
        ))
        let size = host.fittingSize
        if #available(macOS 13, *) { host.sizingOptions = [] }
        let oldFrame = window.frame
        window.contentView = host
        window.setContentSize(size)
        if isVisible {
            var frame = window.frame
            frame.origin = NSPoint(x: oldFrame.midX - frame.width / 2, y: oldFrame.midY - frame.height / 2)
            if let screen = window.screen { frame.origin.y = max(frame.minY, screen.visibleFrame.minY) }
            window.setFrame(window.constrainFrameRect(frame, to: window.screen), display: true)
        } else {
            window.center()
        }
    }

    func bringForward() {
        if window.isMiniaturized { window.deminiaturize(nil) }
        if #available(macOS 14, *) { NSApp.activate() }
        else { NSApp.activate(ignoringOtherApps: true) }
        window.makeKeyAndOrderFront(nil)
    }

    func dismiss() {
        presentation &+= 1
        overview = nil
        window.close()
    }

    private func cancel() {
        dismiss()
        onCancel()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        cancel()
        return false
    }
}

private let setupTeal = Color(red: 0.01, green: 0.49, blue: 0.49)

private struct SetupContent: View {
    let page: SetupPage
    let onCancel: () -> Void
    let onAuthorize: () -> Void
    let onRetry: () -> Void
    let onQuit: () -> Void
    let onOverview: (OverviewAction) -> Void

    private var permissionPath: String {
        let major = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        if major >= 27 {
            return L("System Settings → Privacy & Security\n→ Device Control and Data Access",
                     "系统设置 → 隐私与安全 → 设备控制和数据访问")
        }
        if major >= 13 {
            return L("System Settings → Privacy & Security\n→ Accessibility",
                     "系统设置 → 隐私与安全性 → 辅助功能")
        }
        return L("System Preferences → Security & Privacy\n→ Privacy → Accessibility",
                 "系统偏好设置 → 安全性与隐私 → 隐私 → 辅助功能")
    }

    var body: some View {
        VStack(spacing: 16) {
            switch page {
            case .permission:
                heading(L("Automatically tidy your menu bar", "自动收起菜单栏图标"),
                        L("Supported icons join the second row automatically. iStat Menus stays in the menu bar.",
                          "支持的图标会自动加入第二排。\niStat Menus 的实时读数保留在顶栏。"))
                TrayPreview(icons: [])
                VStack(spacing: 6) {
                    Text(permissionPath)
                        .font(.body.weight(.medium))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    explanation(L("Allow Tuckbar to find menu bar buttons, open the menus you click and read available status images and counts.",
                                  "允许 Tuckbar 查找菜单栏按钮、打开你点按的菜单，\n并读取应用提供的状态图像和未读数字。"))
                    explanation(L("Setup continues automatically. If the switch is already on and this window stays open, turn it off and back on.",
                                  "授权后会自动继续。若开关已打开但此窗口仍在，\n请先关闭开关，再重新打开。"))
                }
                HStack(spacing: 10) {
                    Button(L("Quit", "退出"), action: onQuit)
                    primary(ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 13
                            ? L("Open System Settings", "打开系统设置") : L("Open System Preferences", "打开系统偏好设置"),
                            action: onAuthorize)
                }
            case let .overview(state):
                switch state.phase {
                case .recovery:
                    heading(L("Some icons need attention", "部分图标待恢复"),
                            L("Open Options to retry recovery or choose the Control Center preferences file again.",
                              "打开“选项”以重试恢复，或重新选择控制中心偏好设置文件。"))
                case .paused:
                    heading(L("Automatic hiding is paused", "已暂停自动收起图标"),
                            L("Resume hiding to use the second row again.", "点“恢复隐藏”即可再次使用第二排。"))
                case .discovering:
                    heading(L("Finding menu bar icons", "正在查找菜单栏图标"),
                            L("Choose Open Row to show the icons as soon as they’re ready.",
                              "点“打开第二排”，查找完成后会自动展开。"))
                case .ready where state.icons.isEmpty:
                    heading(L("Your second row is empty", "第二排暂时是空的"),
                            L("Choose Organize Icons to see which apps can move here.",
                              "点“整理图标”，查看哪些应用可以放进第二排。"))
                case .ready:
                    heading(L("Your second row", "菜单栏第二排"),
                            L("Click the tray in the menu bar or press Return to open the row here.",
                              "点顶栏里的托盘图标，或在此按回车键打开第二排。"))
                    TrayPreview(icons: state.icons)
                }
                if let note = state.note, state.phase != .recovery { explanation(note) }
                if state.bartenderRunning { BartenderNotice() }
                overviewButtons(state)
            case let .failure(details):
                heading(L("Couldn’t organize the menu bar", "无法整理菜单栏"), details)
                HStack(spacing: 10) {
                    quitButton
                    primary(L("Try Again", "重试"), action: onRetry)
                }
            case .unsupported:
                heading(L("Unsupported macOS version", "不支持当前 macOS 版本"),
                        L("Tuckbar can’t group icons on this version of macOS. You can leave your Accessibility settings as they are.",
                          "Tuckbar 无法在当前系统中收起菜单栏图标。\n无需更改辅助功能设置。"))
                primary(L("Quit Tuckbar", "退出 Tuckbar"), action: onQuit)
            }
        }
        .controlSize(.large)
        .padding(.horizontal, 24)
        .padding(.top, 10)
        .padding(.bottom, 22)
        .frame(width: 460)
        .fixedSize()
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func overviewButtons(_ state: OverviewState) -> some View {
        HStack(spacing: 8) {
            if state.phase != .recovery {
                Button { onOverview(.options) } label: {
                    Image(systemName: "slider.horizontal.3")
                }
                .accessibilityLabel(Text(L("Tuckbar options", "Tuckbar 选项")))
                .help(L("Tuckbar options", "Tuckbar 选项"))
                if state.phase == .paused || (state.phase == .ready && !state.icons.isEmpty) {
                    Button(L("Organize Icons…", "整理图标…")) { onOverview(.organize) }
                        .keyboardShortcut("i", modifiers: .command)
                        .accessibilityIdentifier("TuckbarOrganize")
                }
            }
            Spacer(minLength: 4)
            Button(L("Done", "完成"), action: onCancel)
            if state.canOpen {
                primary(L("Open Row", "打开第二排")) { onOverview(.openRow) }
                    .accessibilityIdentifier("TuckbarOpenRow")
            } else if state.phase == .paused {
                primary(L("Resume Hiding", "恢复隐藏")) { onOverview(.resume) }
            } else if state.phase == .recovery {
                primary(L("Options", "选项")) { onOverview(.options) }
            } else {
                primary(L("Organize Icons…", "整理图标…")) { onOverview(.organize) }
                    .accessibilityIdentifier("TuckbarOrganize")
            }
        }
    }

    private func heading(_ title: String, _ subtitle: String) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 38, height: 38)
                    .accessibilityHidden(true)
                Text(title).font(.title2.weight(.semibold))
            }
            explanation(subtitle)
        }
    }

    private func explanation(_ text: String) -> some View {
        Text(text)
            .multilineTextAlignment(.center)
            .lineSpacing(2)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func primary(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.borderedProminent)
            .tint(setupTeal)
            .keyboardShortcut(.defaultAction)
    }

    private var quitButton: some View {
        Button(L("Quit Tuckbar", "退出 Tuckbar"), action: onQuit)
    }
}

private struct TrayPreview: View {
    let icons: [NSImage]
    @Environment(\.colorScheme) private var colorScheme
    private let examples = ["cloud.fill", "headphones", "waveform", "paperplane.fill", "timer", "square.stack.3d.up.fill"]

    var body: some View {
        VStack(spacing: 7) {
            ZStack {
                Rectangle().fill(.primary.opacity(0.10)).frame(height: 1)
                Image(nsImage: TuckbarMark.menuImage())
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 22)
                    .background(setupTeal, in: .rect(cornerRadius: 7))
            }
            HStack(spacing: icons.isEmpty ? 18 : 8) {
                if icons.isEmpty {
                    ForEach(examples, id: \.self) { symbol in
                        Image(systemName: symbol).font(.system(size: 15, weight: .medium))
                    }
                } else {
                    ForEach(Array(icons.prefix(10).enumerated()), id: \.offset) { _, icon in
                        Image(nsImage: icon).resizable().scaledToFit()
                            .padding(icon.isTemplate ? 3 : 0)
                            .frame(width: 24, height: 24)
                    }
                    if icons.count > 10 {
                        Text("+\(icons.count - 10)").font(.callout.weight(.medium)).monospacedDigit()
                    }
                }
            }
            .frame(height: 36)
            .padding(.horizontal, 14)
            .background {
                Capsule().fill(Color(nsColor: .windowBackgroundColor).opacity(0.95))
                    .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 92)
        .background {
            LinearGradient(colors: [.mint, .teal, .cyan], startPoint: .bottomLeading, endPoint: .topTrailing)
                .opacity(colorScheme == .dark ? 0.23 : 0.19)
                .clipShape(.rect(cornerRadius: 14))
        }
        .accessibilityHidden(true)
    }
}

private struct BartenderNotice: View {
    private enum Status { case running, requested, failed, stopped }
    private static let bundleID = "com.surteesstudios.Bartender"
    @State private var status: Status = .running

    private static var app: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .first { $0.bundleIdentifier == bundleID && !$0.isTerminated }
    }

    var body: some View {
        HStack {
            if status == .stopped {
                Label(L("Bartender is no longer running.", "Bartender 已退出。"), systemImage: "checkmark.circle")
            } else {
                Label(status == .failed
                    ? L("Bartender is still running.", "Bartender 仍在运行。")
                    : L("Bartender may interfere with Tuckbar.", "Bartender 可能与 Tuckbar 冲突。"),
                      systemImage: "info.circle")
                Spacer()
                Button(status == .requested ? L("Quitting…", "正在退出…") : L("Quit Bartender", "退出 Bartender")) {
                    guard let app = Self.app else { status = .stopped; return }
                    status = app.terminate() ? .requested : .failed
                }
                .controlSize(.small)
                .disabled(status == .requested)
            }
        }
        .frame(height: 24)
        .font(.callout)
        .foregroundStyle(.secondary)
        .task(id: status) {
            if status == .requested {
                do { try await Task.sleep(nanoseconds: 3_000_000_000) } catch { return }
                status = Self.app == nil ? .stopped : .failed
            } else if status == .running && Self.app == nil {
                status = .stopped
            }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { note in
            if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
               app.bundleIdentifier == Self.bundleID {
                status = .stopped
            }
        }
    }
}
