import AppKit

@main
enum Tuckbar {
    @MainActor
    static func main() {
        // Run before AppKit or the preferences store is initialized. This
        // allows each packaged CPU slice to be checked on a second Mac.
        if CommandLine.arguments.dropFirst().elementsEqual(["--check-compatibility"]) {
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
            let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
            let os = ProcessInfo.processInfo.operatingSystemVersion
            #if arch(arm64)
            let cpu = "arm64"
            #elseif arch(x86_64)
            let cpu = "x86_64"
            #else
            let cpu = "other"
            #endif
            print("Tuckbar \(version) (\(build)) arch=\(cpu) macOS=\(os.majorVersion).\(os.minorVersion).\(os.patchVersion) mode=\(BarMode.current.rawValue)")
            return
        }
        // Launch Services handles ordinary reopens. Direct executable
        // launches can bypass it, including while a login launch is starting.
        // Hold the lock through shutdown and never unlink a live lock file.
        let lock = FileManager.default.temporaryDirectory
            .appendingPathComponent("local.tuckbar.MenuDrawer-\(geteuid()).lock")
        let fd = open(lock.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
        defer { if fd >= 0 { _ = close(fd) } }
        var info = stat()
        // An unavailable temporary directory should not prevent startup.
        // Only a busy lock on our own regular file proves another launch.
        if fd >= 0, fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
           info.st_uid == geteuid(), info.st_nlink == 1,
           flock(fd, LOCK_EX | LOCK_NB) != 0, errno == EWOULDBLOCK { return }

        let application = NSApplication.shared
        let controller = AppController()
        application.setActivationPolicy(.accessory)
        application.delegate = controller
        withExtendedLifetime(controller) { application.run() }
    }
}
