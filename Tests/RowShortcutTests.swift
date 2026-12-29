import Carbon.HIToolbox
import Foundation

// Feed private Carbon events directly to the decoder. Never register a
// system shortcut, send an event, or read the user's normal preferences.
@main
@MainActor
enum RowShortcutTests {
    static func main() {
        let suite = "test.Tuckbar.shortcut.\(UUID().uuidString)"
        let settings = UserDefaults(suiteName: suite)!
        defer { settings.removePersistentDomain(forName: suite) }
        var ids = [EventHotKeyID]()
        var busy = false, releases = 0, toggles = 0
        let shortcut = RowShortcut(defaults: settings, install: { id in
            ids.append(id)
            if busy { return nil }
            return { releases += 1 }
        }, toggle: { toggles += 1 })
        func send(_ id: EventHotKeyID?, kind: UInt32 = UInt32(kEventHotKeyReleased),
                  eventClass: UInt32 = UInt32(kEventClassKeyboard)) -> OSStatus {
            var ref: EventRef?
            precondition(CreateEvent(nil, eventClass, kind, 0, 0, &ref) == noErr)
            guard let event = ref else { fatalError("No synthetic event") }
            defer { ReleaseEvent(event) }
            if var value = id {
                precondition(SetEventParameter(event, EventParamName(kEventParamDirectObject),
                                               EventParamType(typeEventHotKeyID),
                                               MemoryLayout<EventHotKeyID>.size, &value) == noErr)
            }
            return RowShortcut.receive(event)
        }
        let ignored = OSStatus(eventNotHandledErr)
        shortcut.restore()
        precondition(ids.isEmpty && !shortcut.requested && !shortcut.enabled)
        busy = true
        precondition(!shortcut.setEnabled(true) && !shortcut.requested && ids.count == 1)
        precondition(!shortcut.enabled && releases == 0 && send(ids[0]) == ignored)
        busy = false
        precondition(shortcut.setEnabled(true) && shortcut.enabled && shortcut.requested)
        let first = ids[1]
        shortcut.restore()
        precondition(shortcut.setEnabled(true) && ids.count == 2)
        precondition(send(nil) == ignored && send(ids[0]) == ignored)
        precondition(send(.init(signature: 0, id: first.id)) == ignored)
        precondition(send(first, eventClass: UInt32(kEventClassMouse)) == ignored)
        for _ in 0..<10 { precondition(send(first, kind: UInt32(kEventHotKeyPressed)) == ignored) }
        precondition(toggles == 0 && send(first) == noErr && toggles == 1)
        shortcut.stop()
        shortcut.stop()
        precondition(releases == 1 && shortcut.requested && !shortcut.enabled && send(first) == ignored)
        busy = true
        shortcut.restore()
        precondition(ids.count == 3 && shortcut.requested && !shortcut.enabled)
        busy = false
        shortcut.restore()
        precondition(ids.count == 4 && shortcut.enabled && send(first) == ignored)
        precondition(send(ids[3]) == noErr && toggles == 2)
        precondition(shortcut.setEnabled(false) && !shortcut.requested && !shortcut.enabled)
        shortcut.restore()
        precondition(releases == 2 && ids.count == 4 && send(ids[3]) == ignored && toggles == 2)
        print("Shortcut opt-in, restore, conflicts, stale events, repeat and shutdown passed without registration.")
    }
}
