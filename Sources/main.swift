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
        let application = NSApplication.shared
        let controller = AppController()
        application.setActivationPolicy(.accessory)
        application.delegate = controller
        withExtendedLifetime(controller) { application.run() }
    }
}
