import AppKit
import ApplicationServices

private enum ClassicCheck: Error {
    case failed(String)
    case skipped(String)
}

/// This runner is linked without AppController or any visibility code. Only
/// the verified child of this Process may be passed to the production reader.
@MainActor
private final class ClassicFixture {
    private static let id = "local.tuckbar.StatusFixture"
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let ticket = Progress(totalUnitCount: 1)
    private var bytes = Data()
    private var eof = false
    private var lines: [String] {
        String(decoding: bytes, as: UTF8.self).components(separatedBy: "\n").dropLast().map { $0 }
    }
    var clicks: [String] { lines.filter { $0.hasPrefix("clicked") } }

    // Foundation may return a relative bundle URL or spell the same
    // temporary directory /tmp and /private/tmp in different APIs.
    private func path(_ url: URL?) throws -> String {
        guard let url, url.isFileURL, let resolved = realpath(url.path, nil)
        else { throw ClassicCheck.failed("Could not resolve the expected local path \(url?.path ?? "(missing)").") }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    func start() throws {
        let directory = try path(Bundle.main.bundleURL.deletingLastPathComponent())
        let app = URL(fileURLWithPath: directory + "/primary/TuckbarStatusFixture.app", isDirectory: true)
        let expected = directory + "/primary/TuckbarStatusFixture.app/Contents/MacOS/TuckbarStatusFixture"
        let executable = URL(fileURLWithPath: expected)
        guard try path(executable) == expected else { throw ClassicCheck.failed("The fixture path is redirected.") }
        guard let bundle = Bundle(url: app), bundle.bundleIdentifier == Self.id else {
            throw ClassicCheck.failed("Missing status fixture or incorrect bundle ID at \(app.path).")
        }
        guard try path(bundle.executableURL) == expected else {
            throw ClassicCheck.failed("Unexpected fixture executable at \(bundle.executableURL?.path ?? "(missing)").")
        }
        if let active = NSRunningApplication.runningApplications(withBundleIdentifier: Self.id)
            .first(where: { !$0.isTerminated }) {
            throw ClassicCheck.failed("Another status fixture is running (PID \(active.processIdentifier)).")
        }

        // Publish no status item until the child has identified itself.
        process.executableURL = executable
        process.arguments = ["--defer"]
        process.standardInput = input
        process.standardOutput = output
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let part = handle.availableData
            if part.isEmpty { handle.readabilityHandler = nil }
            DispatchQueue.main.async {
                if part.isEmpty { self?.eof = true }
                else { self?.bytes.append(part) }
            }
        }
        try process.run()
    }

    private func owner() throws -> NSRunningApplication {
        guard process.isRunning, let app = NSRunningApplication(processIdentifier: process.processIdentifier),
              !app.isTerminated, app.bundleIdentifier == Self.id,
              try path(app.executableURL) == path(process.executableURL)
        else { throw ClassicCheck.failed("The fixture process or its executable changed.") }
        return app
    }

    private func wait(_ label: String, seconds: TimeInterval, until ready: () -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        while !ready() {
            guard process.isRunning, AXIsProcessTrusted(), ProcessInfo.processInfo.systemUptime < deadline
            else { throw ClassicCheck.failed("Interrupted or timed out waiting for \(label).") }
            try await Task.sleep(nanoseconds: 30_000_000)
        }
    }

    private func discover(_ app: NSRunningApplication) async throws -> MenuItemRef {
        for _ in 0..<4 {
            guard try owner().isEqual(app) else { throw ClassicCheck.failed("The status fixture relaunched.") }
            var snapshot: ClassicMenuSnapshot?
            MenuAccess.read({ MenuItems.classicSnapshot(applications: [app]) }) { snapshot = $0 }
            try await wait("the owner scan", seconds: 1) { snapshot != nil }
            if let snapshot, let item = snapshot.items.first {
                guard snapshot.items.count == 1, snapshot.blocked.isEmpty, item.pid == process.processIdentifier,
                      item.bundleID == Self.id, item.classic?.application.isEqual(app) == true,
                      item.identifier == "TuckbarStatusFixture.primary" else {
                    throw ClassicCheck.failed("The single verified primary control was not returned.")
                }
                return item
            }
            try await Task.sleep(nanoseconds: 120_000_000)
        }
        let reason = "The fixture did not expose a usable AXExtrasMenuBar item to this process."
        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 { throw ClassicCheck.skipped(reason) }
        throw ClassicCheck.failed(reason)
    }

    /// Inspect only the small synthetic image returned through the child's
    /// own status button. No display pixels, user app or visibility API.
    private func sample(_ item: MenuItemRef) async throws -> ArtworkFrame? {
        let ticket = self.ticket
        var finished = false
        var frame: ArtworkFrame?
        MenuAccess.read({
            var extras: [pid_t: [MenuItemRef]] = [:]
            return ArtworkReader.read(item, previous: nil, deadline: .now() + 0.8, ticket: ticket,
                                      allowAlias: false, extras: &extras)
        }) {
            frame = $0
            finished = true
        }
        try await wait("button artwork", seconds: 1.5) { finished }
        return frame
    }

    private func testArtwork(_ item: MenuItemRef, owner app: NSRunningApplication) async throws {
        for state in ["clear", "blue", "red", "clear", "duplicateImage", "restoreImage"] {
            guard try owner().isEqual(app), clicks.isEmpty else { throw ClassicCheck.failed("Owner changed.") }
            let replies = lines.count
            try input.fileHandleForWriting.write(contentsOf: Data("\(state)\n".utf8))
            try await wait("fixture image change", seconds: 1) {
                self.lines.dropFirst(replies).contains("ok \(state)")
            }
            let frame = try await sample(item)
            if state == "duplicateImage" {
                guard frame == nil else { throw ClassicCheck.failed("Accepted ambiguous sibling images.") }
                continue
            }
            guard let frame, let image = frame.bitmap?.pixels, frame.presentation().image != nil,
                  image.width == 36, image.height == 36 else {
                throw ClassicCheck.failed("No usable owner-provided image for \(state).")
            }
            let bitmap = NSBitmapImageRep(cgImage: image)
            var red = 0, blue = 0
            for x in 0..<image.width {
                for y in 0..<image.height {
                    guard let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                          pixel.alphaComponent > 0.8 else { continue }
                    if pixel.redComponent > 0.8 && pixel.blueComponent < 0.2 { red += 1 }
                    if pixel.blueComponent > 0.8 && pixel.redComponent < 0.2 { blue += 1 }
                }
            }
            guard (red > 0) == (state == "red"), (blue > 0) == (state == "blue") else {
                throw ClassicCheck.failed("Stale synthetic button image for \(state).")
            }
        }
        print("PASS Live fixture artwork cleared, changed to blue and red, cleared again and rejected ambiguous images.")
    }

    func exercise() async throws -> Bool {
        try await wait("startup", seconds: 4) { self.lines.contains("ready \(self.process.processIdentifier)") }
        let app = try owner()
        try input.fileHandleForWriting.write(contentsOf: Data("addFirst\ntree\n".utf8))
        try await wait("the fixture's own extras bar", seconds: 2) {
            self.lines.contains("ok addFirst") && self.lines.contains { $0.hasPrefix("tree ") }
        }
        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27,
           lines.contains("tree linked=false count=1 AXMenuBarItem/AXMenuExtra") {
            throw ClassicCheck.skipped("The system did not attach the fixture's extras bar.")
        }
        guard lines.contains("tree linked=true count=1 AXMenuBarItem/AXMenuExtra") else {
            throw ClassicCheck.failed("The fixture did not publish its expected tree.")
        }
        let item = try await discover(app)
        if ProcessInfo.processInfo.environment["TUCKBAR_CLASSIC_ARTWORK"] == "1" {
            try await testArtwork(item, owner: app)
        }
        guard try owner().isEqual(app), clicks.isEmpty, AXIsProcessTrusted() else {
            throw ClassicCheck.failed("The fixture changed before the action.")
        }
        var handled: Bool?
        MenuAccess.pressDirectly(item, secondary: false, ticket: ticket, uniqueID: true) { handled = $0 }
        try await wait("the single primary action", seconds: MenuAccess.pressTimeout + 0.6) {
            handled == false || (handled == true && !self.clicks.isEmpty)
        }
        guard handled == true else { throw ClassicCheck.failed("The verified primary action was refused.") }
        try await Task.sleep(nanoseconds: 350_000_000)
        return !item.frame.isEmpty
    }

    /// EOF asks the child to remove its status item before terminating. Count
    /// all stdout through shutdown, so even a late duplicate fails the test.
    func stop() async -> Bool {
        ticket.cancel()
        try? input.fileHandleForWriting.close()
        let deadline = ProcessInfo.processInfo.systemUptime + 1.5
        while (process.isRunning || !eof) && ProcessInfo.processInfo.systemUptime < deadline {
            try? await Task.sleep(nanoseconds: 30_000_000)
        }
        output.fileHandleForReading.readabilityHandler = nil
        if process.isRunning {
            process.terminate()
            return false
        }
        return eof && process.terminationStatus == 0 && lines.last == "ok quit"
    }
}

@main
private enum ClassicTests {
    @MainActor static func main() async {
        guard CommandLine.arguments.count == 1, Bundle.main.bundleIdentifier == "local.tuckbar.ClassicQA" else {
            print("Run the dedicated Classic QA bundle without extra arguments.")
            exit(2)
        }
        guard AXIsProcessTrusted() else {
            print("SKIP Classic QA has no existing Accessibility access. No fixture started.")
            exit(2)
        }
        let fixture = ClassicFixture()
        do { try fixture.start() } catch {
            print("Classic QA could not start. \(error)")
            exit(2)
        }
        let outcome: Result<Bool, Error>
        do { outcome = .success(try await fixture.exercise()) }
        catch { outcome = .failure(error) }
        guard await fixture.stop() else {
            print("FAIL The child did not confirm removal of its status item and a clean exit.")
            exit(1)
        }
        switch outcome {
        case let .success(hasFrame):
            guard fixture.clicks == ["clicked"] else {
                print("FAIL Expected one primary action. Observed \(fixture.clicks.count) actions.")
                exit(1)
            }
            print("PASS Classic QA verified one owner and one primary action. Frame available = \(hasFrame).")
        case let .failure(ClassicCheck.skipped(reason)) where fixture.clicks.isEmpty:
            print("SKIP \(reason) No click sent.")
        case let .failure(error):
            print("FAIL Classic QA. \(error)")
            exit(1)
        }
    }
}
