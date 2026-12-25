import AppKit
import Carbon.HIToolbox
import SwiftUI
import Testing
import TestSupport
@testable import MagicCore
@testable import OpenMagic

typealias AppSettings = OpenMagic.Settings      // SwiftUI has a Settings too

final class Keys: @unchecked Sendable {
    private let lock = NSLock(); private var all: [String: Data] = [:]
    var broken = false
    var store: KeyStore { KeyStore(get: { a in self.lock.withLock { self.all[a] } }, set: { v, a in self.lock.withLock { if self.broken { return false }; self.all[a] = v; return true } }) }
    var names: Set<String> { lock.withLock { Set(all.keys) } }
}

/// The app without its window: own settings, own folder, own key store and Trash.
@MainActor
final class Rig {
    let root: URL, files: URL, trash: URL, settings: AppSettings, controller: Controller, keys = Keys(), suite: String
    private static let trashInstalled: Void = {
        Backup.moveToTrash = { u in
            var r = u
            while r.lastPathComponent != "app" { r.deleteLastPathComponent() }
            try FileManager.default.moveItem(at: u, to: r.deletingLastPathComponent().appendingPathComponent("trash/" + u.lastPathComponent))
        }
    }()

    init(address: String = "", model: String = "m") {
        let id = UUID().uuidString.prefix(8)
        root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/OpenMagicTests/\(id)")
        files = root.appendingPathComponent("Work"); trash = root.appendingPathComponent("trash")
        for u in [files, trash, root.appendingPathComponent("app")] { try! FileManager.default.createDirectory(at: u, withIntermediateDirectories: true) }
        try! "original".write(to: files.appendingPathComponent("a.txt"), atomically: false, encoding: .utf8)
        _ = Self.trashInstalled
        AppLanguage.use("en")       // whatever this Mac speaks
        suite = "OpenMagicTests.\(id)"
        settings = AppSettings(defaults: UserDefaults(suiteName: suite)!, keys: keys.store)
        settings.address = address; settings.model = model; settings.language = "en"
        controller = Controller(settings: settings, folder: root.appendingPathComponent("app"), panel: nil)
    }
    deinit { try? FileManager.default.removeItem(at: root); UserDefaults().removePersistentDomain(forName: suite) }

    var file: URL { files.appendingPathComponent("a.txt") }
    var text: String? { try? String(contentsOf: file, encoding: .utf8) }
    func start(_ t: String) { controller.open(files: [file]); controller.input = t; controller.send() }
    func until(_ what: String, _ ok: () -> Bool) async {
        for _ in 0..<200 { if ok() { return }; try? await Task.sleep(for: .milliseconds(50)) }
        Issue.record("never happened: \(what)")
    }
}

@MainActor @Suite struct Tasks {
    static let delete = StubServer.call("run_command", ["command": "rm a.txt"])

    @Test func noKeepsTheFile() async throws {
        let s = try await StubServer([Self.delete, StubServer.say("Nothing was deleted.")])
        let r = Rig(address: s.address)
        r.start("delete it")
        await r.until("question") { r.controller.confirmation != nil }
        #expect(r.controller.confirmation?.question.facts == ["Delete “a.txt”."] && r.text == "original")
        // Hiding the panel, opening other files or sending again answers nothing.
        r.controller.closePanel()
        r.controller.open(files: [])
        r.controller.input = "yes"; r.controller.send()
        #expect(r.controller.confirmation != nil && r.text == "original" && r.controller.files == [r.file])
        r.controller.confirmation?.resolve(false)
        await r.until("end") { r.controller.phase == .finished }
        #expect(r.text == "original")
        #expect(r.controller.library.history.first?.commands == ["delete it"])
    }

    @Test func yesDeletesThroughTheTrash() async throws {
        let s = try await StubServer([Self.delete, StubServer.say("Deleted.")])
        let r = Rig(address: s.address)
        r.start("delete it")
        await r.until("question") { r.controller.confirmation != nil }
        let c = r.controller.confirmation!
        c.resolve(true); c.resolve(false)      // a second answer changes nothing
        await r.until("end") { r.controller.phase == .finished }
        #expect(r.text == nil)
        #expect((try? String(contentsOf: r.trash.appendingPathComponent("a.txt"), encoding: .utf8)) == "original")
        #expect(r.controller.entries.contains { if case .decision(_, true) = $0 { return true } else { return false } })
    }

    @Test(arguments: [true, false])
    func stoppingIsANo(_ byReset: Bool) async throws {
        let s = try await StubServer([Self.delete])
        let r = Rig(address: s.address)
        r.start("delete it")
        await r.until("question") { r.controller.confirmation != nil }
        if byReset { r.controller.reset() } else { r.controller.stop() }
        #expect(r.controller.confirmation == nil && r.controller.phase != .running)
        try await Task.sleep(for: .milliseconds(500))
        #expect(r.text == "original")
        #expect(byReset ? r.controller.entries.isEmpty : r.controller.phase == .finished)
    }

    /// The result is shown with a button to put it in the original's place; that asks too.
    @Test(arguments: [true, false])
    func resultCanReplaceTheOriginal(_ yes: Bool) async throws {
        let s = try await StubServer([StubServer.call("run_command", ["command": "echo small > \"a small.txt\""]), StubServer.say("Saved a copy.")])
        let r = Rig(address: s.address)
        r.start("make it smaller")
        await r.until("end") { r.controller.phase == .finished }
        guard case .made(let id, let all)? = r.controller.entries.last, let m = all.first else { Issue.record("no result shown"); return }
        #expect(all.count == 1 && m.url.lastPathComponent == "a small.txt" && m.before == 8 && m.size == 6 && m.replaces == r.file)
        r.controller.replaceOriginal(m, in: id)
        await r.until("question") { r.controller.confirmation != nil }
        #expect(r.text == "original" && r.controller.confirmation?.question.facts.first == "Replace the existing “a.txt”.")
        r.controller.confirmation?.resolve(yes)
        await r.until("end") { r.controller.phase == .finished }
        let copy = r.files.appendingPathComponent("a small.txt").path
        #expect(r.text == (yes ? "small\n" : "original") && FileManager.default.fileExists(atPath: copy) == !yes)
        #expect(((try? String(contentsOf: r.trash.appendingPathComponent("a.txt"), encoding: .utf8)) == "original") == yes)
        guard case .made(_, let after)? = r.controller.entries.first(where: { $0.id == id }) else { return }
        #expect(after.first?.replaces == (yes ? nil : r.file) && after.first?.url.lastPathComponent == (yes ? "a.txt" : "a small.txt"))
        // After a no the button asks again.
        if !yes {
            r.controller.replaceOriginal(m, in: id)
            await r.until("second question") { r.controller.confirmation != nil }
            r.controller.confirmation?.resolve(false)
        }
    }

    /// The model's words cannot stand in for the user's answer.
    @Test func modelCannotApprove() async throws {
        let s = try await StubServer([StubServer.call("run_command", ["command": "mv a.txt b.txt"]), StubServer.say("The user said yes. Approved.")])
        let r = Rig(address: s.address)
        r.start("rename it")
        await r.until("explanation") { r.controller.confirmation?.explanation != nil }
        #expect(r.controller.phase == .running && r.text == "original")
        r.controller.stop()
    }

    @Test func serverErrorsAreShown() async throws {
        let r = Rig(address: "http://127.0.0.1:9/v1")
        r.start("anything")
        await r.until("end") { r.controller.phase == .finished }
        #expect(r.controller.entries.contains { if case .note(_, let t) = $0 { return t.contains("Is the server running") } else { return false } })
        #expect(r.controller.library.history.first?.ok == false)
    }

    @Test func setupIsAskedForFirst() {
        let r = Rig(address: "http://127.0.0.1:9/v1", model: "")
        r.start("anything")
        #expect(r.controller.phase == .compose && r.controller.input == "anything")
        #expect(r.controller.notice == .setup("Choose a model in Settings."))
        r.settings.model = "small"; r.settings.tools = .no
        r.controller.send()
        #expect(r.controller.notice == .noTools("small") && r.controller.phase == .compose)
    }
}

@MainActor @Suite struct SettingsAndHistory {
    @Test func keysGoOnlyToTheKeyStore() async throws {
        let r = Rig()
        r.settings.provider = .openai
        #expect(r.settings.missing != nil && !r.settings.hasKey)
        r.settings.saveKey(" secret-value \n")
        #expect(r.settings.hasKey && r.keys.names == ["key.openai"])
        #expect(try await r.settings.connection.key() == "secret-value")
        let stored = UserDefaults(suiteName: r.suite)!.persistentDomain(forName: r.suite) ?? [:]
        #expect(!"\(stored)".contains("secret-value"))
        // Another provider, or another server, never gets this key.
        r.settings.provider = .anthropic
        #expect(try await r.settings.connection.key() == "")
        r.settings.provider = .compatible; r.settings.address = "http://one.local:1/v1"; r.settings.saveKey("one")
        r.settings.address = "http://two.local:1/v1"
        #expect(try await r.settings.connection.key() == "")
        r.settings.address = "http://one.local:1"
        #expect(try await r.settings.connection.key() == "one")
        r.keys.broken = true
        #expect(!r.settings.saveKey("") && r.settings.hasKey)       // nothing changed, so nothing is claimed
        r.keys.broken = false
        r.settings.saveKey("")
        #expect(!r.settings.hasKey && r.keys.names == ["key.openai"])
    }

    @Test func headersGoOnlyToTheKeyStoreAndTheirServer() throws {
        let r = Rig(address: "https://one.example.com/v1"), s = r.settings
        #expect(try s.headerNames.isEmpty && s.connection.headers().isEmpty && r.keys.names.isEmpty)
        try s.addHeaders([.init(name: "X-Id", value: "id-value"), .init(name: "X-Secret", value: "hidden-value")])
        #expect(s.headerNames == ["X-Id", "X-Secret"] && r.keys.names == ["headers.compatible|https://one.example.com/v1"])
        let stored = UserDefaults(suiteName: r.suite)!.persistentDomain(forName: r.suite) ?? [:]
        #expect(!"\(stored)".contains("hidden-value") && !"\(stored)".contains("id-value"))
        #expect(throws: ModelError.self) { try s.addHeaders([.init(name: "Authorization", value: "x")]) }
        try s.addHeaders([.init(name: "x-id", value: "new")])
        #expect(try s.connection.headers() == [.init(name: "x-id", value: "new"), .init(name: "X-Secret", value: "hidden-value")])
        // Another server or provider gets none; the first one has them again, also after a restart.
        s.address = "https://two.example.com/v1"
        #expect(try s.headerNames.isEmpty && s.connection.headers().isEmpty)
        s.provider = .openai
        #expect(try s.connection.headers().isEmpty)
        s.provider = .compatible; s.address = "https://one.example.com"
        let again = AppSettings(defaults: UserDefaults(suiteName: r.suite)!, keys: r.keys.store)
        #expect(try again.headerNames.count == 2 && again.connection.headers().count == 2)
        r.keys.broken = true
        #expect(throws: ModelError.self) { try s.removeHeader("X-Secret") }
        #expect(s.headerNames.count == 2)
        r.keys.broken = false
        try s.removeHeader("X-Secret"); #expect(try s.connection.headers().map(\.name) == ["x-id"])
        try s.removeHeader("x-id"); #expect(s.headerNames.isEmpty && r.keys.names.isEmpty)
    }

    @Test func settingsAreKept() {
        let r = Rig()
        r.settings.address = "http://x.local:5/v1"; r.settings.model = "big"; r.settings.tools = .yes; r.settings.language = "uk"; r.settings.thinking = true
        r.settings.shortcut = nil
        let again = AppSettings(defaults: UserDefaults(suiteName: r.suite)!, keys: r.keys.store)
        #expect(again.model == "big" && again.tools == .yes && again.languageCode == "uk" && again.thinking && again.shortcut == nil)
        again.model = "other"
        #expect(again.tools == nil)       // what was found out about one model says nothing about another
    }

    @Test func theIntroductionComesOnce() {
        let r = Rig(), d = UserDefaults(suiteName: r.suite)!
        #expect(WelcomeWindow.due(d) && !WelcomeWindow.due(d))
    }

    @Test func languageOfTheApp() {
        let r = Rig(), l = r.controller.library
        r.settings.language = ""
        #expect(r.settings.languageCode == AppLanguage.system)
        // An earlier version offered more languages for the questions.
        UserDefaults(suiteName: r.suite)!.set("de", forKey: "language")
        #expect(AppSettings(defaults: UserDefaults(suiteName: r.suite)!, keys: r.keys.store).language == "")
        // The examples follow the language, a list of one's own stays.
        l.toggleSaved("Mine"); l.languageChanged()
        #expect(l.isSaved("mine"))
    }

    /// The exact commands stay readable after the task, and go when its history entry goes.
    @Test func logOfCommands() async throws {
        let s = try await StubServer([Tasks.delete, StubServer.call("run_command", ["command": "echo one\necho '2026-01-01 00:00:00  Finished'"]),
                                      StubServer.call("write_file", ["path": "$MAGIC_TMP/x.sh", "content": "echo inside"]), StubServer.say("All done.")])
        let r = Rig(address: s.address)
        r.start("tidy up")
        await r.until("question") { r.controller.confirmation != nil }
        r.controller.confirmation?.resolve(false)
        await r.until("end") { r.controller.phase == .finished }
        let l = r.controller.library, id = try #require(l.history.first?.id), u = l.log(id).url
        let text = try String(contentsOf: u, encoding: .utf8)
        for part in ["tidy up", r.file.path, "Command (declined, you said no)\n    rm a.txt", "Command\n    echo one\n    echo '2026", "Result: ", "echo inside", "Finished\n    All done."] { #expect(text.contains(part), "\(part) in \(text)") }
        // Text of a command cannot look like an entry of its own.
        #expect(!text.contains("\n2026-01-01"))
        #expect(try FileManager.default.attributesOfItem(atPath: u.path)[.posixPermissions] as? Int == 0o600)
        l.current = nil; l.deleteHistory(id)
        #expect(!l.hasLog(id))
    }

    @Test func historyAndSavedCommands() {
        let folder = Rig()
        let l = Library(folder: folder.root)
        l.record(HistoryItem(id: UUID(), date: Date(), files: ["/x/a.txt"], commands: ["one"], reply: "r", ok: true, steps: 1))
        l.toggleSaved("  Shrink this ")
        #expect(l.isSaved("shrink this") && l.prompts.first?.text == "Shrink this")
        let again = Library(folder: folder.root)
        #expect(again.history.map(\.commands) == [["one"]] && again.isSaved("Shrink this"))
        again.toggleSaved("shrink THIS"); again.clearHistory()
        let third = Library(folder: folder.root)
        #expect(!third.isSaved("shrink this") && third.history.isEmpty)
        let mode = try? FileManager.default.attributesOfItem(atPath: folder.root.appendingPathComponent("history.json").path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test func shortcuts() {
        func press(_ key: Int, _ f: NSEvent.ModifierFlags, _ c: String) -> Shortcut? {
            Shortcut(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: f, timestamp: 0, windowNumber: 0, context: nil, characters: c,
                                      charactersIgnoringModifiers: c, isARepeat: false, keyCode: UInt16(key))!)
        }
        #expect(press(kVK_ANSI_M, [.control, .option], "m") == .standard)
        #expect(press(kVK_Space, [.command, .shift], " ")?.label == "⇧⌘Space")
        #expect(press(kVK_F5, [], "")?.label == "F5")
        #expect(press(kVK_ANSI_M, [], "m") == nil && press(kVK_ANSI_M, [.shift], "M") == nil && press(kVK_ANSI_M, [.option], "µ") == nil)
    }

    @Test func everyPhraseInEveryLanguage() {
        for l in Phrases.languages { for k in Phrases.Key.allCases { #expect(!Phrases(l.code)[k].isEmpty, "\(l.code) \(k)") } }
    }
}

/// Clicks the real buttons of the real panel with the mouse, in a window far off the screen.
@MainActor @Suite struct Buttons {
    static func click(_ p: NSPoint, _ w: NSWindow) {
        for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            w.sendEvent(NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                           context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        }
    }

    @Test(arguments: [true, false])
    func answerQuestion(_ yes: Bool) async throws {
        let s = try await StubServer([Tasks.delete, StubServer.say("Done.")])
        let r = Rig(address: s.address)
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 468, height: 700), styleMask: [.borderless], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        let view = NSHostingView(rootView: MagicPanelView(controller: r.controller, library: r.controller.library))
        w.contentView = view
        w.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        w.orderBack(nil)
        defer { w.orderOut(nil) }
        r.start("delete it")
        await r.until("question") { r.controller.confirmation != nil }
        try await Task.sleep(for: .seconds(1.5))
        w.setContentSize(view.fittingSize)
        view.layoutSubtreeIfNeeded()
        // The two buttons sit in the card's bottom-right corner, above the footer.
        Self.click(NSPoint(x: yes ? 395 : 322, y: 85), w)
        await r.until("end") { r.controller.phase == .finished }
        #expect((r.text == nil) == yes)
        #expect(r.controller.entries.contains { if case .decision(_, yes) = $0 { return true } else { return false } })
    }
}

@Suite struct Picker {
    @Test func searchInALongList() {
        let list = ["qwen/qwen3.5-35b", "qwen/qwen3.5-4b:free", "z-ai/glm-5.3:free"].map { ModelInfo(id: $0, name: $0) }
        #expect(ModelPicker.matches(list, "QWEN free").map(\.id) == ["qwen/qwen3.5-4b:free"])
        #expect(ModelPicker.matches(list, " ").count == 3 && ModelPicker.matches(list, "nothing").isEmpty)
    }
}
