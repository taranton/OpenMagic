import Foundation
import Testing
@testable import MagicCore

@Suite struct Languages {
    @Test func theMacDecides() {
        for (list, code) in [(["uk-UA", "en-US"], "uk"), (["uk"], "uk"), (["uk_UA"], "uk"), (["en-US", "uk-UA"], "en"), (["ru-UA", "uk-UA"], "en"), (["de-DE"], "en"), (["ukr"], "en"), ([], "en")] {
            #expect(AppLanguage.of(list) == code, "\(list)")
        }
    }

    @Test func problemsAreTold() {
        let e = ModelError.http(401, "no")
        AppLanguage.$forced.withValue("uk") { #expect(e.localizedDescription == "Ключ не прийнято. Перевірте його в налаштуваннях. (no)") }
        AppLanguage.$forced.withValue("en") { #expect(e.localizedDescription == "The key was not accepted. Check it in Settings. (no)") }
    }

    /// A new text in the code must come with its translation.
    @Test func nothingIsLeftInEnglish() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/OpenMagic")
        let bare = #/(?:Text|Button|Label|Menu|Link|help|accessibilityLabel|row|point|heading|small|warning|withTitle:|failed|running|message|note)\(?\s?"(?!Ollama|LM Studio|llama|OpenRouter|Groq|Mistral|DeepSeek|http)[A-Z][^"]*[a-z]/#
        for f in try FileManager.default.contentsOfDirectory(at: app, includingPropertiesForKeys: nil) where f.pathExtension == "swift" && f.lastPathComponent != "DevHooks.swift" {
            for line in try String(contentsOf: f, encoding: .utf8).split(separator: "\n") where line.contains(bare) { Issue.record("\(f.lastPathComponent): \(line)") }
        }
    }
}
