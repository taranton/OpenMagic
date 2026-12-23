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

/// Past tasks and starred commands, kept on this Mac in two small files.
@MainActor
final class Library: ObservableObject {
    @Published private(set) var history: [HistoryItem] = []
    @Published private(set) var prompts: [SavedPrompt] = []
    private let historyURL: URL, promptsURL: URL

    init(folder: URL) {
        historyURL = folder.appendingPathComponent("history.json")
        promptsURL = folder.appendingPathComponent("commands.json")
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
    }
    func deleteHistory(_ id: UUID) { history.removeAll { $0.id == id }; save(history, historyURL) }
    func clearHistory() { history = []; save(history, historyURL) }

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
