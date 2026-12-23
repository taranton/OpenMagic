import AppKit
import Carbon.HIToolbox
import SwiftUI

struct Shortcut: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt32      // Carbon flags
    var label: String

    static let standard = Shortcut(keyCode: UInt32(kVK_ANSI_M), modifiers: UInt32(controlKey | optionKey), label: "⌃⌥M")

    init(keyCode: UInt32, modifiers: UInt32, label: String) { self.keyCode = keyCode; self.modifiers = modifiers; self.label = label }

    /// Nil for combinations that would get in the way of typing.
    init?(_ e: NSEvent) {
        let f = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var m = 0, s = ""
        if f.contains(.control) { m |= controlKey; s += "⌃" }
        if f.contains(.option) { m |= optionKey; s += "⌥" }
        if f.contains(.shift) { m |= shiftKey; s += "⇧" }
        if f.contains(.command) { m |= cmdKey; s += "⌘" }
        let functionKeys = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12]
        let special = [kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓"]
        let code = Int(e.keyCode)
        let fn = functionKeys.firstIndex(of: code)
        guard fn != nil || f.contains(.control) || f.contains(.command) || (f.contains(.option) && f.contains(.shift)) else { return nil }
        let name = fn.map { "F\($0 + 1)" } ?? special[code] ?? e.charactersIgnoringModifiers?.uppercased() ?? ""
        guard !name.isEmpty else { return nil }
        self.init(keyCode: UInt32(code), modifiers: UInt32(m), label: s + name)
    }
}

/// A system-wide shortcut through `RegisterEventHotKey`, which needs no privacy permission.
@MainActor
final class HotKey {
    static let shared = HotKey()
    var action: () -> Void = {}
    private(set) var failed = false
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?

    func register(_ s: Shortcut?) {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil; failed = false
        if handler == nil {
            var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetEventDispatcherTarget(), { _, _, _ in
                DispatchQueue.main.async { HotKey.shared.action() }
                return noErr
            }, 1, &type, nil, &handler)
        }
        guard let s else { return }
        failed = RegisterEventHotKey(s.keyCode, s.modifiers, EventHotKeyID(signature: 0x4F4D_4147, id: 1), GetEventDispatcherTarget(), 0, &ref) != noErr
    }
}

/// Click, then press the new combination. Esc cancels, Delete switches the shortcut off.
struct ShortcutField: View {
    @Binding var shortcut: Shortcut?
    @State private var monitor: Any?

    var body: some View {
        HStack {
            Button(monitor != nil ? "Press the keys…" : shortcut?.label ?? "None") { monitor == nil ? start() : stop() }
                .frame(minWidth: 120)
            if shortcut != nil, monitor == nil { Button("Turn off") { shortcut = nil } }
        }
        .onDisappear(perform: stop)
    }

    private func start() {
        HotKey.shared.register(nil)       // or the old combination would open the panel
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            if e.keyCode == UInt16(kVK_Escape) { stop(); return nil }
            if e.keyCode == UInt16(kVK_Delete) { shortcut = nil; stop(); return nil }
            if let s = Shortcut(e) { shortcut = s; stop() } else { NSSound.beep() }
            return nil
        }
    }
    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        HotKey.shared.register(shortcut)
    }
}
