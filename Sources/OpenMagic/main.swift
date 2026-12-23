import AppKit
import MagicCore

enum App {
    /// Everything that shows the name or keeps data takes it from the bundle, so renaming the app
    /// is one line in Scripts/build.sh.
    static let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "OpenMagic"
    static let id = Bundle.main.bundleIdentifier ?? "org.openmagic.dev"
    /// Glass has nothing behind it in a picture of the window alone: pictures for the page use a plain panel.
    #if DEVHOOKS
    static let solidPanel = ProcessInfo.processInfo.environment["SOLID_PANEL"] != nil
    #else
    static let solidPanel = false
    #endif
    static let support: URL = {
        #if DEVHOOKS
        let folder = id        // a test copy never touches the history of the real app
        #else
        let folder = name
        #endif
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(folder, isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return u
    }()
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) var item: NSStatusItem!
    private let services = ServicesProvider()

    func applicationDidFinishLaunching(_ n: Notification) {
        _ = Settings.shared        // sets the language, before the first text
        Focus.start()
        NSApp.mainMenu = mainMenu()
        NSApp.servicesProvider = services
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = Star.menuBarIcon(App.name)
        item.button?.toolTip = App.name
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        HotKey.shared.action = { Controller.shared.openWithSelection() }
        HotKey.shared.register(Settings.shared.shortcut)
        Settings.shared.languageChanged = { [weak self] in
            NSApp.mainMenu = self?.mainMenu()
            Controller.shared.languageChanged()
        }
        Controller.shared.prepare()
        #if DEVHOOKS
        DevHooks.start()
        #endif
        if WelcomeWindow.due() { WelcomeWindow.show() }
    }

    /// Left click opens the panel, right click (or Control-click) the menu.
    @objc private func clicked() {
        let e = NSApp.currentEvent
        guard e?.type == .rightMouseUp || e?.modifierFlags.contains(.control) == true else { Controller.shared.openWithSelection(); return }
        let menu = NSMenu()
        let open = menu.addItem(withTitle: L("New Task", "Нове завдання"), action: #selector(openPanel), keyEquivalent: "")
        if #available(macOS 14.4, *), let s = Settings.shared.shortcut { open.subtitle = s.label }
        open.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)
        menu.addItem(withTitle: L("Settings…", "Налаштування…"), action: #selector(openSettings), keyEquivalent: ",").image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
        menu.addItem(withTitle: L("How It Works", "Як це працює"), action: #selector(openWelcome), keyEquivalent: "").image = NSImage(systemSymbolName: "play.circle", accessibilityDescription: nil)
        menu.addItem(.separator())
        menu.addItem(withTitle: L("Quit \(App.name)", "Завершити \(App.name)"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q").image = NSImage(systemSymbolName: "power", accessibilityDescription: nil)
        for i in menu.items where i.action != #selector(NSApplication.terminate(_:)) { i.target = self }
        item.menu = menu
        item.button?.performClick(nil)
        item.menu = nil
    }
    @objc private func openPanel() { Controller.shared.openWithSelection() }
    @objc private func openWelcome() { WelcomeWindow.show() }
    @objc private func openSettings() { SettingsWindow.show() }

    /// Never shown for a menu-bar app, but text fields need it for copy, paste and undo.
    private func mainMenu() -> NSMenu {
        let bar = NSMenu()
        let app = NSMenu()
        app.addItem(withTitle: L("Settings…", "Налаштування…"), action: #selector(openSettings), keyEquivalent: ",").target = self
        app.addItem(withTitle: L("Quit \(App.name)", "Завершити \(App.name)"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = NSMenu(title: L("Edit", "Редагування"))
        edit.addItem(withTitle: L("Undo", "Відмінити"), action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: L("Redo", "Повторити"), action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: L("Cut", "Вирізати"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: L("Copy", "Скопіювати"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: L("Paste", "Вставити"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: L("Select All", "Вибрати все"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let window = NSMenu(title: L("Window", "Вікно"))
        window.addItem(withTitle: L("Close", "Закрити"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        for m in [app, edit, window] { let i = NSMenuItem(); i.submenu = m; bar.addItem(i) }
        return bar
    }

    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool { SettingsWindow.show(); return false }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { false }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}
