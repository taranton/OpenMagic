#if DEVHOOKS
import AppKit
import SwiftUI
import MagicCore

/// Only in builds made with DEVHOOKS=1: lets a test script open the panel, type and send without
/// taking the keyboard from the person at the Mac. Never in a normal build; it cannot answer a
/// question either.
@MainActor
enum DevHooks {
    private static var held: NSWindow?
    static func start() {
        DistributedNotificationCenter.default().addObserver(forName: .init(App.id + ".dev"), object: nil, queue: .main) { n in
            let parts = (n.object as? String ?? "").components(separatedBy: "\n")
            MainActor.assumeIsolated {
                let c = Controller.shared
                switch parts.first {
                case "open": c.open(files: parts.dropFirst().map { URL(fileURLWithPath: $0) })
                case "selection": HotKey.shared.action()
                case "send": c.input = parts.dropFirst().joined(separator: "\n"); c.send()
                case "replace":
                    for case .made(let id, let all) in c.entries { if let m = all.first(where: { $0.replaces != nil }) { c.replaceOriginal(m, in: id); break } }
                case "welcome": WelcomeWindow.show(Int(parts[1]).flatMap(WelcomeView.Page.init) ?? .task, still: Double(parts[2]), quietly: true)
                case "welcome-close": WelcomeWindow.close()
                case "history": c.showingHistory.toggle()
                case "settings": SettingsWindow.show(parts.dropFirst().first.flatMap(SettingsView.Page.init) ?? .model, quietly: true)
                case "provider": Settings.shared.provider = Provider(rawValue: parts.last ?? "") ?? .compatible
                case "picker":
                    let w = NSWindow(contentViewController: NSHostingController(rootView: ModelPicker(list: (0..<478).map { ModelInfo(id: "maker-\($0 % 9)/model-\($0)", name: "maker-\($0 % 9)/model-\($0)") }) { _ in }))
                    held = w; w.orderBack(nil)
                case "language": Settings.shared.language = parts.last ?? ""
                case "look": NSApp.appearance = NSAppearance(named: parts.last == "dark" ? .darkAqua : .aqua)
                case "icon":      // where the menu-bar icon is and whether it can be seen
                    if let b = (NSApp.delegate as? AppDelegate)?.item.button, let w = b.window {
                        let at = "frame \(w.frame) visible \(w.occlusionState.contains(.visible)) image \(b.image?.size ?? .zero)"
                        try? at.write(toFile: parts.last ?? "", atomically: true, encoding: .utf8)
                    }
                default: break
                }
            }
        }
    }
}
#endif
