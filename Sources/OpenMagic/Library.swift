import Foundation
import MagicCore

struct HistoryItem: Codable, Identifiable, Hashable {
    var id: UUID
    var date: Date
    var files: [String]
    var commands: [String]       // what the user typed; the first one is the task
    var reply: String
    var ok: Bool
    var steps: Int
}

struct SavedPrompt: Codable, Identifiable, Hashable {
    var id = UUID()
    var text: String
}

/// What was run, word for word: one plain text file per task, written as the task goes, so it is
/// there even if the app is stopped half-way. Commands cannot write to this folder.
struct TaskLog {
    let url: URL
    private static let clock: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm:ss"; return f }()

    func add(_ title: String, _ text: String = "") {
        // Every line of the text is set in, so nothing in it can pass for an entry of the log.
        let lines = text.split(omittingEmptySubsequences: false) { $0.isNewline }
        let body = text.isEmpty ? "" : lines.map { "    " + $0 }.joined(separator: "\n") + "\n"
        let entry = Data("\(Self.clock.string(from: Date()))  \(title)\n\(body)\n".utf8)
        if let h = try? FileHandle(forWritingTo: url) {
            defer { try? h.close() }
            _ = try? h.seekToEnd(); try? h.write(contentsOf: entry)
        } else {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            FileManager.default.createFile(atPath: url.path, contents: entry, attributes: [.posixPermissions: 0o600])
        }
    }

    /// `started`: the command itself is already in the log.
    func add(_ s: Agent.Step, allowed: Bool?, started: Bool = false) {
        if started { add("Result: \(Risk.clean(s.summary, limit: 200))"); return }
        let names = ["run_command": "Command", "write_file": "Wrote a file", "read_file": "Read", "list_folder": "Listed a folder", "open_skill": "Opened recipes", "keep_script": "Kept for later tasks"]
        let answer = allowed.map { $0 ? ", you said yes" : ", you said no" } ?? ""
        let title = s.tool == "keep_script" && !s.ok ? "Not kept for later tasks" : names[s.tool] ?? Risk.clean(s.tool, limit: 60)
        add("\(title) (\(Risk.clean(s.summary, limit: 200))\(answer))", s.detail + (s.content.map { "\n\n" + $0 } ?? ""))
    }
}

/// Past tasks and starred commands, kept on this Mac in two small files, and a log of each task.
@MainActor
final class Library: ObservableObject {
    @Published private(set) var history: [HistoryItem] = []
    @Published private(set) var prompts: [SavedPrompt] = []
    private let historyURL: URL, promptsURL: URL, logs: URL

    init(folder: URL) {
        historyURL = folder.appendingPathComponent("history.json")
        promptsURL = folder.appendingPathComponent("commands.json")
        logs = folder.appendingPathComponent("logs", isDirectory: true)
        if let d = try? Data(contentsOf: historyURL), let h = try? JSONDecoder().decode([HistoryItem].self, from: d) { history = h }
        if let d = try? Data(contentsOf: promptsURL), let p = try? JSONDecoder().decode([SavedPrompt].self, from: d) { prompts = p }
        else {
            prompts = Self.examples
        }
    }

    private static var examples: [SavedPrompt] {
        [L("Compress this video to under 100 MB, best quality that fits", "Стисни це відео до 100 МБ, з найкращою можливою якістю"),
         L("Convert these images to JPG into a new folder", "Перетвори ці зображення на JPG у новій папці"),
         L("Merge these PDFs into one", "Об’єднай ці PDF в один")].map { SavedPrompt(text: $0) }
    }
    /// The examples change with the language until the user has a list of their own.
    func languageChanged() { if !FileManager.default.fileExists(atPath: promptsURL.path) { prompts = Self.examples } }

    func record(_ item: HistoryItem) {
        history.removeAll { $0.id == item.id }
        history.insert(item, at: 0)
        history = Array(history.prefix(200))
        save(history, historyURL)
        dropOldLogs()
    }
    func deleteHistory(_ id: UUID) { history.removeAll { $0.id == id }; save(history, historyURL); dropOldLogs() }
    func clearHistory() { history = []; save(history, historyURL); dropOldLogs() }

    /// The task going on now: its log stays though it is not in the history yet.
    var current: UUID?
    func log(_ id: UUID) -> TaskLog { TaskLog(url: logs.appendingPathComponent(id.uuidString + ".txt")) }
    func hasLog(_ id: UUID) -> Bool { FileManager.default.fileExists(atPath: log(id).url.path) }
    /// A log goes together with its entry in the history.
    private func dropOldLogs() {
        let keep = Set((history.map(\.id) + [current].compactMap { $0 }).map { $0.uuidString + ".txt" })
        for u in (try? FileManager.default.contentsOfDirectory(at: logs, includingPropertiesForKeys: nil)) ?? [] where !keep.contains(u.lastPathComponent) { try? FileManager.default.removeItem(at: u) }
    }

    func isSaved(_ text: String) -> Bool { let t = Self.norm(text); return !t.isEmpty && prompts.contains { Self.norm($0.text) == t } }
    func toggleSaved(_ text: String) {
        let t = Self.norm(text)
        guard !t.isEmpty else { return }
        if isSaved(text) { prompts.removeAll { Self.norm($0.text) == t } }
        else { prompts.insert(SavedPrompt(text: text.trimmingCharacters(in: .whitespacesAndNewlines)), at: 0) }
        save(prompts, promptsURL)
    }
    func deletePrompt(_ id: UUID) { prompts.removeAll { $0.id == id }; save(prompts, promptsURL) }
    func movePromptToFront(_ id: UUID) {
        guard let i = prompts.firstIndex(where: { $0.id == id }), i > 0 else { return }
        prompts.insert(prompts.remove(at: i), at: 0)
        save(prompts, promptsURL)
    }

    private static func norm(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
    private func save<T: Encodable>(_ v: T, _ u: URL) {
        try? JSONEncoder().encode(v).write(to: u, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: u.path)
    }
}
