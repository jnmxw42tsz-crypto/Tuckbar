import Carbon.HIToolbox
import Foundation

/// Receive only the single shortcut the user enabled. No keyboard monitor
/// is installed. One release event toggles the row even on a long key press.
@MainActor
final class RowShortcut {
    typealias Install = (EventHotKeyID) -> (() -> Void)?
    private static let preference = "Tuckbar.RowShortcutEnabled"
    private static let signature: OSType = 0x5475636B // Tuck
    private static var sequence: UInt32 = 0
    private static weak var active: RowShortcut?

    private let defaults: UserDefaults
    private let install: Install
    private let toggle: () -> Void
    private var remove: (() -> Void)?

    init(defaults: UserDefaults, install: Install? = nil, toggle: @escaping () -> Void) {
        self.defaults = defaults
        self.install = install ?? Self.register
        self.toggle = toggle
    }

    deinit { remove?() }

    var requested: Bool { defaults.bool(forKey: Self.preference) }
    var enabled: Bool { remove != nil }

    func restore() {
        // A temporary conflict on login must not erase the saved preference.
        if requested { _ = bind() }
    }

    func setEnabled(_ enabled: Bool) -> Bool {
        if enabled {
            guard bind() else { return false }
            defaults.set(true, forKey: Self.preference)
        } else {
            stop()
            defaults.removeObject(forKey: Self.preference)
        }
        return true
    }

    private func bind() -> Bool {
        if enabled { return true }
        guard Self.active == nil else { return false }
        Self.sequence &+= 1
        let id = EventHotKeyID(signature: Self.signature, id: Self.sequence)
        guard let remove = install(id) else { return false }
        self.remove = remove
        Self.active = self
        return true
    }

    func stop() {
        if Self.active === self { Self.active = nil }
        remove?()
        remove = nil
    }

    static func receive(_ event: EventRef) -> OSStatus {
        var id = EventHotKeyID()
        guard GetEventClass(event) == kEventClassKeyboard, GetEventKind(event) == kEventHotKeyReleased,
              GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
              id.signature == signature, id.id == sequence, let active, active.enabled else {
            return OSStatus(eventNotHandledErr)
        }
        active.toggle()
        return noErr
    }

    private static func register(_ id: EventHotKeyID) -> (() -> Void)? {
        let target = GetApplicationEventTarget()
        var spec = EventTypeSpec(eventClass: UInt32(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
        var installed: EventHandlerRef?
        let result = InstallEventHandler(target, { _, event, _ in
            guard let event, Thread.isMainThread else { return OSStatus(eventNotHandledErr) }
            return MainActor.assumeIsolated { RowShortcut.receive(event) }
        }, 1, &spec, nil, &installed)
        guard result == noErr, let handler = installed else { return nil }
        var registered: EventHotKeyRef?
        let modifiers = UInt32(controlKey | optionKey | cmdKey)
        guard RegisterEventHotKey(UInt32(kVK_ANSI_T), modifiers, id, target,
                                  OptionBits(kEventHotKeyExclusive), &registered) == noErr,
              let key = registered else {
            RemoveEventHandler(handler)
            return nil
        }
        return {
            UnregisterEventHotKey(key)
            RemoveEventHandler(handler)
        }
    }
}
