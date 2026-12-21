import Carbon
import Foundation

/// Global hotkeys through Carbon. These work without Accessibility permission.
@MainActor
final class HotKeyCenter {
    static let shared = HotKeyCenter()

    private var handlers: [UInt32: () -> Void] = [:]
    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var lastID: UInt32 = 0
    private var installed = false

    /// Otherwise macOS gave this shortcut to something else.
    func isRegistered(_ id: UInt32) -> Bool { refs[id] != nil }

    /// Shortcuts that only work for a while.
    @MainActor
    final class Group {
        private var ids: [UInt32] = []
        func register(keyCode: Int, modifiers: UInt32, handler: @escaping () -> Void) {
            ids.append(HotKeyCenter.shared.register(keyCode: keyCode, modifiers: modifiers, handler: handler))
        }
        func removeAll() {
            ids.forEach(HotKeyCenter.shared.unregister)
            ids = []
        }
    }

    func unregister(_ id: UInt32) {
        if let ref = refs.removeValue(forKey: id) { UnregisterEventHotKey(ref) }
        handlers[id] = nil
    }

    @discardableResult
    func register(keyCode: Int, modifiers: UInt32, handler: @escaping () -> Void) -> UInt32 {
        if !installed { install() }
        lastID += 1
        let id = lastID
        handlers[id] = handler
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(0x4147_5243), id: id) // 'AGRC'
        let status = RegisterEventHotKey(UInt32(keyCode), modifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref)
        if status == noErr, let ref {
            refs[id] = ref
        } else {
            NSLog("Fillm: could not register hotkey \(keyCode) (status \(status))")
        }
        return id
    }

    fileprivate func fire(_ id: UInt32) {
        handlers[id]?()
    }

    private func install() {
        installed = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            var hotKeyID = EventHotKeyID()
            GetEventParameter(event,
                              EventParamName(kEventParamDirectObject),
                              EventParamType(typeEventHotKeyID),
                              nil,
                              MemoryLayout<EventHotKeyID>.size,
                              nil,
                              &hotKeyID)
            let id = hotKeyID.id
            // Afterwards, as a handler may change the shortcuts.
            Task { @MainActor in HotKeyCenter.shared.fire(id) }
            return noErr
        }, 1, &spec, nil, nil)
    }
}
