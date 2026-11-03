import AppKit
import Carbon
import FangCunCore

/// Carbon registers only our exact combinations and returns conflicts without
/// stealing existing registrations or monitoring every keyboard event.
@MainActor
final class GlobalHotKeys {
    private static let signature: OSType = 0x46434E57 // FCNW
    private var references: [EventHotKeyRef] = []
    private var eventHandler: EventHandlerRef?
    private var actions: [UInt32: WindowAction] = [:]
    private var handler: ((WindowAction) -> Void)?
    private var nextIdentifier: UInt32 = 1
    var registeredCount: Int { actions.count }

    @discardableResult
    func start(handler: @escaping (WindowAction) -> Void) -> [String] {
        stop()
        self.handler = handler
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                      eventKind: UInt32(kEventHotKeyPressed))
        let result = InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var identifier = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &identifier)
            guard status == noErr, identifier.signature == 0x46434E57 else {
                return OSStatus(eventNotHandledErr)
            }
            let manager = Unmanaged<GlobalHotKeys>.fromOpaque(userData).takeUnretainedValue()
            let id = identifier.id
            DispatchQueue.main.async { [weak manager] in manager?.perform(id) }
            return noErr
        }, 1, &eventType, Unmanaged.passUnretained(self).toOpaque(), &eventHandler)
        guard result == noErr else {
            self.handler = nil
            return ["无法注册窗口快捷键监听（\(result)）"]
        }

        var conflicts: [String] = []
        for action in WindowAction.allCases {
            let id = nextIdentifier
            nextIdentifier &+= 1
            if nextIdentifier == 0 { nextIdentifier = 1 }
            let identifier = EventHotKeyID(signature: Self.signature, id: id)
            let modifiers = UInt32(controlKey | optionKey | (action.usesCommand ? cmdKey : 0))
            var reference: EventHotKeyRef?
            let status = RegisterEventHotKey(action.keyCode, modifiers, identifier,
                                             GetApplicationEventTarget(), 0, &reference)
            if status == noErr, let reference {
                references.append(reference)
                actions[identifier.id] = action
            } else {
                conflicts.append("\(action.title)（\(action.shortcut)）未注册，可能已被占用（\(status)）")
            }
        }
        return conflicts
    }

    func stop() {
        references.forEach { UnregisterEventHotKey($0) }
        references.removeAll()
        actions.removeAll()
        if let eventHandler { RemoveEventHandler(eventHandler) }
        eventHandler = nil
        handler = nil
    }

    private func perform(_ identifier: UInt32) {
        // IDs change after registration restarts, so an older queued event
        // cannot accidentally execute a newly registered window action.
        guard let action = actions[identifier] else { return }
        handler?(action)
    }

    deinit {
        references.forEach { UnregisterEventHotKey($0) }
        if let eventHandler { RemoveEventHandler(eventHandler) }
    }
}
