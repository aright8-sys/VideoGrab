import Carbon.HIToolbox
import Foundation

/// 全局快捷键管理（Carbon RegisterEventHotKey，无需辅助功能权限）。默认 ⌃⌥D。
@MainActor
final class GlobalHotkeyManager {
    static let shared = GlobalHotkeyManager()

    var onTrigger: (() -> Void)?

    private var hotKeyRef: EventHotKeyRef?
    private var handlerInstalled = false

    private static let signature: OSType = 0x56475242 // 'VGRB'
    private static let hotKeyIDValue: UInt32 = 1

    private init() {}

    func setEnabled(_ enabled: Bool) {
        if enabled {
            register()
        } else {
            unregister()
        }
    }

    func register() {
        installHandlerIfNeeded()
        guard hotKeyRef == nil else { return }

        let hotKeyID = EventHotKeyID(signature: Self.signature, id: Self.hotKeyIDValue)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            UInt32(kVK_ANSI_D),
            UInt32(controlKey | optionKey),
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if status == noErr {
            hotKeyRef = ref
        }
    }

    func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
    }

    private func installHandlerIfNeeded() {
        guard !handlerInstalled else { return }
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let callback: EventHandlerUPP = { _, eventRef, _ in
            guard let eventRef else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let err = GetEventParameter(
                eventRef,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &id
            )
            guard err == noErr,
                  id.signature == GlobalHotkeyManager.signature,
                  id.id == GlobalHotkeyManager.hotKeyIDValue else {
                return OSStatus(eventNotHandledErr)
            }
            Task { @MainActor in
                GlobalHotkeyManager.shared.onTrigger?()
            }
            return noErr
        }
        var handlerRef: EventHandlerRef?
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            callback,
            1,
            &eventSpec,
            nil,
            &handlerRef
        )
        if status == noErr {
            handlerInstalled = true
        }
    }
}
