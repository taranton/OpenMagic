// Developer tool: runs one task from Terminal, without the app.
//   magic-cli --address http://localhost:11434/v1 --model NAME [--answer yes|no] [--data DIR] --task "…" FILE…
// Keys, when needed, come from the environment variable MAGIC_KEY,
// additional headers for a server behind a gate from MAGIC_HEADERS ("Name: value", one per line).
import Foundation
import MagicCore

setvbuf(stdout, nil, _IOLBF, 0)
var opts: [String: String] = [:], files: [URL] = []
var it = CommandLine.arguments.dropFirst().makeIterator()
while let a = it.next() {
    if a.hasPrefix("--") { opts[String(a.dropFirst(2))] = it.next() ?? "" }
    else { files.append(URL(fileURLWithPath: a)) }
}
let provider = Provider(rawValue: opts["provider"] ?? "compatible") ?? .compatible
let key = ProcessInfo.processInfo.environment["MAGIC_KEY"] ?? ""
let headers = ExtraHeader.parse(ProcessInfo.processInfo.environment["MAGIC_HEADERS"] ?? "")
let connection = Connection(provider: provider, address: opts["address"] ?? "", model: opts["model"] ?? "", headers: { headers }) { key }

if opts["check"] != nil {
    do {
        let models = try await Models.list(connection)
        print("models: \(models.count) \(models.prefix(5).map(\.id))")
        print("tools: \(try await Models.checkTools(connection).rawValue)")
    } catch { print("failed: \(error.localizedDescription)"); exit(1) }
    exit(0)
}

let data = opts["data"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory.appendingPathComponent("magic-cli")
let workspace = Workspace(root: data)
workspace.prepare()
let answer = opts["answer"]
AppLanguage.use(opts["language"] ?? "en")
let agent = Agent(items: files, workspace: workspace, connection: connection, language: opts["language"] ?? "en", handlers: .init(
    ask: { q in
        print("❓ " + q.facts.joined(separator: " ") + " " + q.undo + "\n   → \(answer == "yes" ? "yes" : "no")")
        return answer == "yes"
    },
    event: { e in
        switch e {
        case .step(let s): print("\(s.ok ? "✓" : "✗") \(s.tool): \(s.detail.prefix(700))\n   \(s.summary)")
        case .trashed(let n): print("🗑 earlier version in the Trash: \(n.joined(separator: ", "))")
        default: break
        }
    }))
let start = Date()
do {
    let out = try await agent.run(opts["task"] ?? "")
    for m in out.made { print("📄 \(m.url.lastPathComponent) \(m.before.map { "\($0) → " } ?? "")\(m.size)\(m.replaces == nil ? "" : " (can replace the original)")") }
    print("\n\(out.reply)\n\(out.problem.map { "problem: \($0)\n" } ?? "")(\(Int(Date().timeIntervalSince(start))) s)")
} catch { print("failed: \(error.localizedDescription)") }
await agent.close()
