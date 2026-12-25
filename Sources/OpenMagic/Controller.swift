import AppKit
import MagicCore
import SwiftUI

/// The state of the panel and of the one task it runs.
@MainActor
final class Controller: ObservableObject {
    static let shared = Controller(settings: .shared, folder: App.support, panel: MagicPanel())

    enum Phase: Equatable { case compose, running, finished }

    enum Entry: Identifiable {
        case user(UUID, String), step(UUID, Agent.Step), reply(UUID, String), note(UUID, String), decision(UUID, Bool), made(UUID, [Agent.Made])
        var id: UUID {
            switch self { case .user(let i, _), .step(let i, _), .reply(let i, _), .note(let i, _), .decision(let i, _), .made(let i, _): return i }
        }
    }

    struct Confirmation: Identifiable {
        var id: UUID { question.id }
        let question: Question
        var explanation: String?
        let resolve: (Bool) -> Void
    }

    enum Notice: Equatable {
        case setup(String), noTools(String), finder
        var text: String {
            switch self {
            case .setup(let t): return t
            case .noTools(let m): return L("\(m) cannot use tools, so it cannot work on files. Choose another model.", "\(m) не вміє користуватися інструментами, тому не може працювати з файлами. Виберіть іншу модель.")
            case .finder: return L("macOS does not let \(App.name) see what is selected in Finder. Allow it under Automation, or right-click the files: Services → \(App.name).", "macOS не дозволяє \(App.name) бачити, що вибрано у Finder. Дозвольте це в розділі «Автоматизація» або клацніть файли правою кнопкою: Служби → \(App.name).")
            }
        }
        var icon: String { self == .finder ? "folder.badge.questionmark" : "slider.horizontal.3" }
        var button: String { self == .finder ? L("Open System Settings", "Відкрити системні параметри") : L("Open Settings", "Відкрити налаштування") }
        var canDismiss: Bool { self == .finder }
    }

    @Published var phase: Phase = .compose
    @Published var files: [URL] = []
    @Published var input = ""
    @Published var entries: [Entry] = []
    @Published var confirmation: Confirmation?
    @Published var notice: Notice?
    @Published var status = ""
    @Published var modelLabel = ""
    @Published var cloud = false
    @Published var showingHistory = false
    let library: Library

    private let settings: Settings
    private let workspace: Workspace
    /// Nil in tests: nothing appears on the screen.
    private let panel: MagicPanel?
    private var agent: Agent?
    private var task: Task<Void, Never>?
    private var taskID = UUID()
    private var commands: [String] = []
    private var steps = 0
    private var replacing = false
    /// The answer to the last question, until the step it was about is written to the log.
    private var answered: Bool?
    private var started = false

    init(settings: Settings, folder: URL, panel: MagicPanel?) {
        self.settings = settings; self.panel = panel
        workspace = Workspace(root: folder)
        library = Library(folder: folder)
    }

    var phrases: Phrases { Phrases(settings.languageCode) }

    /// At launch: folders and recipes in place, and the PATH looked up before it is needed.
    func prepare() {
        let w = workspace
        Task.detached(priority: .utility) { w.prepare(); _ = Shell.userPath }
    }

    // MARK: Opening

    func open(files new: [URL], notice n: Notice? = nil) {
        // A task still working keeps its panel; new files wait until it ends.
        if phase != .running {
            reset()
            files = new
            notice = n ?? setupNotice
        }
        updateLabel()
        panel?.show(controller: self)
    }

    /// From the menu-bar icon and the shortcut: with whatever is selected in Finder.
    func openWithSelection() {
        if phase == .running { panel?.show(controller: self); return }
        switch FinderSelection.read() {
        case .files(let u): open(files: u)
        case .notAllowed: open(files: [], notice: setupNotice ?? .finder)
        }
    }

    private var setupNotice: Notice? {
        if let m = settings.missing { return .setup(m) }
        return settings.tools == .no ? .noTools(settings.model) : nil
    }

    private func updateLabel() {
        let c = settings.connection
        modelLabel = c.model.split(separator: "/").last.map(String.init) ?? ""
        cloud = !c.isLocal
    }

    func act(on n: Notice) {
        if n == .finder { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!) }
        else { SettingsWindow.show() }
    }

    func languageChanged() { library.languageChanged(); objectWillChange.send() }

    func refocusPanel() { panel?.reveal(focus: true) }

    /// A running task keeps going; the panel comes back with a question or the result.
    func closePanel() { panel?.hide() }

    func reset() {
        task?.cancel(); task = nil
        confirmation?.resolve(false)
        phase = .compose; replacing = false
        entries = []; commands = []; steps = 0
        input = ""; status = ""; notice = nil; showingHistory = false
        taskID = UUID()
        if let agent { Task { await agent.close() } }
        agent = nil
    }

    func reuse(_ item: HistoryItem) {
        if phase == .running { return }
        if !entries.isEmpty { reset() }
        if files.isEmpty { files = item.files.map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) } }
        input = item.commands.first ?? ""
        showingHistory = false
    }

    // MARK: Running

    func send() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, phase != .running else { return }
        if let n = setupNotice { notice = n; return }
        notice = nil
        input = ""; showingHistory = false
        entries.append(.user(UUID(), text))
        commands.append(text)
        updateLabel()
        phase = .running
        status = phrases[.working]
        let id = taskID
        library.current = id; answered = nil; started = false
        let log = library.log(id)
        log.add("Task, for \(settings.connection.model)", text + (files.isEmpty || commands.count > 1 ? "" : "\n\nFiles:\n" + files.map(\.path).joined(separator: "\n")))
        let agent = self.agent ?? Agent(items: files, workspace: workspace, connection: settings.connection, language: settings.languageCode, handlers: .init(
            ask: { q in await self.ask(q, task: id) },
            event: { e in DispatchQueue.main.async { self.handle(e, task: id) } }))
        self.agent = agent
        task = Task {
            var reply = "", problem: String?, made: [Agent.Made] = []
            do {
                let out = try await agent.run(text)
                reply = out.reply; problem = out.problem; made = out.made
            } catch is CancellationError { return } catch { problem = error.localizedDescription }
            guard !Task.isCancelled, id == taskID else { return }
            // Steps arrive through the main queue; let the last of them in first.
            await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
            if !reply.isEmpty { entries.append(.reply(UUID(), reply)) }
            if let problem { entries.append(.note(UUID(), problem)) }
            else if reply.isEmpty { entries.append(.note(UUID(), L("The assistant gave no answer.", "Асистент нічого не відповів."))) }
            if !made.isEmpty { entries.append(.made(UUID(), made)) }
            finish(reply: reply.isEmpty ? problem ?? "" : reply, ok: problem == nil && !reply.isEmpty)
            panel?.reveal(focus: false)
        }
    }

    private func finish(reply: String, ok: Bool) {
        phase = .finished; status = ""; task = nil
        guard !commands.isEmpty else { return }
        library.log(taskID).add(ok ? "Finished" : "Ended without finishing", reply)
        library.record(HistoryItem(id: taskID, date: Date(), files: files.map(\.path), commands: commands, reply: reply, ok: ok, steps: steps))
    }

    /// The button under a result. The question card comes first, as for any other step.
    func replaceOriginal(_ m: Agent.Made, in entry: UUID) {
        guard phase == .finished, let agent, let original = m.replaces else { return }
        phase = .running; replacing = true
        status = phrases[.working]
        let id = taskID
        task = Task {
            let problem = await agent.replace(original, with: m.url)
            guard !Task.isCancelled, id == taskID else { return }
            await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
            library.log(id).add(problem == nil ? "You replaced the original with the result" : "The original was not replaced", "\(m.url.path)\n→ \(original.path)")
            if let problem { entries.append(.note(UUID(), problem)) }
            else if let i = entries.firstIndex(where: { $0.id == entry }), case .made(_, var all) = entries[i], let k = all.firstIndex(of: m) {
                all[k].url = original; all[k].replaces = nil
                entries[i] = .made(entry, all)
            }
            phase = .finished; status = ""; task = nil; replacing = false
            panel?.reveal(focus: false)
        }
    }

    func stop() {
        // Only a "Replace the original" waits: that is a no, and the finished task stays as it is.
        if replacing { confirmation?.resolve(false); return }
        // Without its conversation a result can no longer be put in the original's place.
        entries = entries.map { e in
            guard case .made(let id, var all) = e else { return e }
            for i in all.indices { all[i].replaces = nil }
            return .made(id, all)
        }
        task?.cancel()
        confirmation?.resolve(false)
        entries.append(.note(UUID(), L("Stopped.", "Зупинено.")))
        finish(reply: L("Stopped.", "Зупинено."), ok: false)
        // The conversation was cut in the middle of a step; a follow-up starts afresh.
        if let agent { Task { await agent.close() } }
        agent = nil
    }

    private func handle(_ e: Agent.Event, task id: UUID) {
        guard id == taskID, phase == .running else { return }
        switch e {
        case .activity(let k): status = phrases[k] + (phrases[k].hasSuffix("…") ? "" : "…")
        case .running(let command):
            // Written before it runs: stopping the task half-way must not hide it.
            library.log(id).add(answered == true ? "Command (you said yes)" : "Command", command); started = true; answered = nil
        case .step(let s):
            entries.append(.step(s.id, s)); steps += 1
            library.log(id).add(s, allowed: answered, started: started); answered = nil; started = false
        case .answered(let yes): entries.append(.decision(UUID(), yes)); answered = yes
        case .kept(let folder): entries.append(.note(UUID(), L("The Trash did not take the earlier version. It is in \(folder)", "Смітник не прийняв попередню версію. Вона тут: \(folder)")))
        case .trashed(let names): entries.append(.note(UUID(), "🗑 " + names.map { Risk.clean($0, limit: 60) }.joined(separator: ", ")))
        }
    }

    // MARK: Asking

    /// Shows the question and waits. Stopping the task, closing it or anything unexpected is a no.
    private func ask(_ q: Question, task id: UUID) async -> Bool {
        guard id == taskID, phase == .running else { return false }
        return await withCheckedContinuation { c in
            var open = true
            confirmation = Confirmation(question: q, explanation: nil) { [weak self] yes in
                guard open else { return }
                open = false
                if self?.confirmation?.id == q.id { self?.confirmation = nil }
                c.resume(returning: yes)
            }
            panel?.reveal(focus: true)
            guard q.explain else { return }
            let connection = settings.connection, language = settings.languageCode
            Task {
                let text = await Agent.explain(q, connection: connection, language: language)
                if self.confirmation?.id == q.id { self.confirmation?.explanation = text }
            }
        }
    }
}
