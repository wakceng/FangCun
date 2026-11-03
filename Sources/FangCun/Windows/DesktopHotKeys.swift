import Carbon
import CoreGraphics
import Foundation
import FangCunCore

/// These exact shortcuts stay registered even when AX access is unavailable,
/// so the operation can explain a permission error when the user presses one.
@MainActor
final class DesktopHotKeys {
    private static let signature: OSType = 0x46434453 // FCDS
    private var references: [EventHotKeyRef] = []
    private var eventHandler: EventHandlerRef?
    private var directions: [UInt32: DesktopDirection] = [:]
    private var heldKeyCodes: Set<UInt32> = []
    private var nextIdentifier: UInt32 = 1

    var onMove: ((DesktopDirection) -> Void)?
    var registeredCount: Int { directions.count }

    @discardableResult
    func start() -> [String] {
        stop()
        let types = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
        ]
        let installed = types.withUnsafeBufferPointer { buffer in
            InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
                guard let event, let context else { return OSStatus(eventNotHandledErr) }
                var identifier = EventHotKeyID()
                let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                               EventParamType(typeEventHotKeyID), nil,
                                               MemoryLayout<EventHotKeyID>.size, nil, &identifier)
                guard status == noErr, identifier.signature == 0x46434453 else {
                    return OSStatus(eventNotHandledErr)
                }
                let registrar = Unmanaged<DesktopHotKeys>.fromOpaque(context).takeUnretainedValue()
                let id = identifier.id
                let kind = GetEventKind(event)
                DispatchQueue.main.async { registrar.handle(id, eventKind: kind) }
                return noErr
            }, buffer.count, buffer.baseAddress,
            Unmanaged.passUnretained(self).toOpaque(), &eventHandler)
        }
        guard installed == noErr else {
            stop()
            return ["无法监听桌面移动快捷键（\(installed)）。"]
        }

        var failures: [String] = []
        let modifiers = UInt32(shiftKey | optionKey | cmdKey)
        for direction in DesktopDirection.allCases {
            let id = nextIdentifier
            nextIdentifier &+= 1
            if nextIdentifier == 0 { nextIdentifier = 1 }
            var reference: EventHotKeyRef?
            let status = RegisterEventHotKey(direction.keyCode, modifiers,
                                             EventHotKeyID(signature: Self.signature, id: id),
                                             GetApplicationEventTarget(), 0, &reference)
            if status == noErr, let reference {
                references.append(reference)
                directions[id] = direction
            } else {
                let title = direction == .previous ? "窗口移到上一桌面" : "窗口移到下一桌面"
                let code = status == noErr ? OSStatus(paramErr) : status
                failures.append("\(title)（\(direction.shortcut)）未注册，可能已被占用（\(code)）。")
            }
        }
        // A re-registration while an arrow is still held must not treat a
        // subsequent repeat as another physical press. Reading key state does
        // not install an event tap or request Input Monitoring permission.
        heldKeyCodes = Set(directions.values.compactMap { direction in
            CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(direction.keyCode))
                ? direction.keyCode : nil
        })
        return failures
    }

    func stop() {
        references.forEach { UnregisterEventHotKey($0) }
        references.removeAll()
        directions.removeAll()
        heldKeyCodes.removeAll()
        if let eventHandler { RemoveEventHandler(eventHandler) }
        eventHandler = nil
    }

    private func handle(_ identifier: UInt32, eventKind: UInt32) {
        // IDs change after every restart, so an event queued before stop()
        // cannot accidentally execute a newly registered operation.
        guard let direction = directions[identifier] else { return }
        switch eventKind {
        case UInt32(kEventHotKeyPressed):
            guard heldKeyCodes.insert(direction.keyCode).inserted else { return }
            onMove?(direction)
        case UInt32(kEventHotKeyReleased):
            heldKeyCodes.remove(direction.keyCode)
        default: break
        }
    }

    deinit {
        references.forEach { UnregisterEventHotKey($0) }
        if let eventHandler { RemoveEventHandler(eventHandler) }
    }
}
