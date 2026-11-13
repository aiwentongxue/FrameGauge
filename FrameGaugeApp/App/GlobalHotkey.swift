import Carbon
import Foundation

@MainActor
final class GlobalHotkey {
    private var hotkeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private var action: (() -> Void)?
    func register(key: String, command: Bool, option: Bool, control: Bool, shift: Bool, action: @escaping () -> Void) -> String? {
        if let hotkeyRef { UnregisterEventHotKey(hotkeyRef); self.hotkeyRef = nil }
        if let handlerRef { RemoveEventHandler(handlerRef); self.handlerRef = nil }
        guard let scalar = key.uppercased().unicodeScalars.first, key.count == 1, scalar.value >= 65, scalar.value <= 90 else { return "快捷键必须是 A–Z 单个字母" }
        guard command || option || control || shift else { return "至少选择一个修饰键" }
        self.action = action
        let keyCodes: [UInt32] = [0, 11, 8, 2, 14, 3, 5, 4, 34, 38, 40, 37, 46, 45, 31, 35, 12, 15, 1, 17, 32, 9, 13, 7, 16, 6]
        let code = keyCodes[Int(scalar.value - 65)]
        var modifiers: UInt32 = 0
        if command { modifiers |= UInt32(cmdKey) }
        if option { modifiers |= UInt32(optionKey) }
        if control { modifiers |= UInt32(controlKey) }
        if shift { modifiers |= UInt32(shiftKey) }
        let identifier = EventHotKeyID(signature: 0x46474745, id: 1)
        let status = RegisterEventHotKey(code, modifiers, identifier, GetApplicationEventTarget(), 0, &hotkeyRef)
        guard status == noErr else { return "快捷键注册失败（\(status)），可能与系统或其他 App 冲突" }
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let pointer = Unmanaged.passUnretained(self).toOpaque()
        let handler: EventHandlerUPP = { _, _, userData in
            guard let userData else { return noErr }
            let manager = Unmanaged<GlobalHotkey>.fromOpaque(userData).takeUnretainedValue()
            DispatchQueue.main.async { manager.action?() }
            return noErr
        }
        let install = InstallEventHandler(GetApplicationEventTarget(), handler, 1, &event, pointer, &handlerRef)
        return install == noErr ? nil : "快捷键事件监听失败（\(install)）"
    }
}
