import Foundation

// Compile beside Sources/main.swift. Run the actual entry point twice in
// separate processes, with no AppKit application, controller or menu bar.
enum BarMode: String { case mirror; static let current = Self.mirror }
struct FileManager {
    static let `default` = FileManager()
    // This test executable and its children share the runner's private folder.
    let temporaryDirectory = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
}
final class AppController {}

@MainActor
final class NSApplication {
    enum Policy { case accessory }
    static let shared = NSApplication()
    weak var delegate: AppController?
    func setActivationPolicy(_ policy: Policy) {}

    func run() {
        precondition(delegate != nil)
        if CommandLine.arguments.contains("--duplicate") {
            print("SECOND CONTROLLER STARTED")
            return
        }
        func child(_ argument: String) -> String {
            let process = Process(), output = Pipe()
            process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            process.arguments = [argument]
            process.standardOutput = output
            try! process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            precondition(process.terminationStatus == 0)
            return String(decoding: data, as: UTF8.self)
        }

        precondition(child("--check-compatibility").contains("mode=mirror"),
                     "Compatibility diagnostics must also work while a copy is running")
        let result = child("--duplicate")
        guard result.isEmpty else {
            print("FAIL: direct duplicate launch entered the app loop while another copy was active", result)
            exit(1)
        }
        print("One controller during concurrent direct launches, diagnostics available without AppKit.")
    }
}
