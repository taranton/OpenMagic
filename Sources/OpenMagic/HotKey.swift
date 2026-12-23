import AppKit
import Carbon.HIToolbox
import MagicCore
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
        HStack(spacing: 8) {
            if shortcut != nil, monitor == nil {
                Button { shortcut = nil } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
                    .buttonStyle(.plain).help(L("Turn off", "Вимкнути")).accessibilityLabel(L("Turn the shortcut off", "Вимкнути скорочення"))
            }
            Button { monitor == nil ? start() : stop() } label: {
                HStack(spacing: 4) {
                    if monitor != nil { Text(L("Press the keys…", "Натисніть клавіші…")).font(.system(size: 12)).foregroundStyle(.secondary).padding(.horizontal, 6).frame(height: 24) }
                    else if let s = shortcut { ForEach(Array(caps(s.label).enumerated()), id: \.offset) { _, c in cap(c) } }
                    else { Text(L("Set shortcut…", "Задати клавіші…")).font(.system(size: 12)).padding(.horizontal, 6).frame(height: 24) }
                }
                .padding(4)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.05)))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(monitor != nil ? AnyShapeStyle(Style.gradient) : AnyShapeStyle(Color.clear), lineWidth: 1.5))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L("Click, then press a new combination", "Клацніть і натисніть нову комбінацію"))
            .accessibilityLabel(L("Shortcut \(shortcut?.label ?? "none"), change", "Клавіатурне скорочення: \(shortcut?.label ?? "немає"), змінити"))
        }
        .onDisappear(perform: stop)
        // Closing the window or clicking elsewhere ends it, or the shortcut would stay off.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in if monitor != nil { stop() } }
    }

    /// "⌃⌥Space" → ⌃, ⌥, Space
    private func caps(_ l: String) -> [String] {
        let mods = l.prefix { "⌃⌥⇧⌘".contains($0) }
        return mods.map(String.init) + [String(l.dropFirst(mods.count))]
    }
    private func cap(_ t: String) -> some View {
        Text(t).font(.system(size: 13, weight: .medium, design: .rounded))
            .padding(.horizontal, 7).frame(minWidth: 26, minHeight: 24)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)).shadow(color: .black.opacity(0.22), radius: 0.5, y: 0.8))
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
        guard let m = monitor else { return }
        NSEvent.removeMonitor(m)
        monitor = nil
        HotKey.shared.register(shortcut)
    }
}
