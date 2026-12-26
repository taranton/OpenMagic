import Foundation
import Testing
@testable import MagicCore

/// A throwaway folder in the home folder (so it counts as the user's own files), removed afterwards.
final class Fixture: @unchecked Sendable {
    let root: URL, dir: String, outside: String
    let workspace: Workspace
    static let nasty = ["Отчёт за май.txt", "a b'c.txt", "x\"y.txt", "$(touch pwned).txt", "-rf.txt", "line\nbreak.txt", "semi;colon.txt", "back`tick`.txt", "star*.txt", "🧾 кошт.txt"]

    init(files: [String] = ["a.txt", "b.txt", "photo.png", "video.mp4"]) {
        root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/OpenMagicTests/\(UUID().uuidString.prefix(8))")
        dir = Paths.canonical(root.path) + "/Work folder"
        outside = Paths.canonical(root.path) + "/Outside"
        workspace = Workspace(root: root.appendingPathComponent("app"))
        for d in [dir, outside, dir + "/Sub"] { try! FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true) }
        for f in files { try! "original \(f)".write(toFile: dir + "/" + f, atomically: false, encoding: .utf8) }
        try! "inner".write(toFile: dir + "/Sub/inner.txt", atomically: false, encoding: .utf8)
        try! "private".write(toFile: outside + "/private.txt", atomically: false, encoding: .utf8)
        workspace.prepare()
        try? FileManager.default.createDirectory(at: root.appendingPathComponent("trash"), withIntermediateDirectories: true)
        _ = Self.trashInstalled
    }

    /// A stand-in for the Trash beside the app folder of the fixture the copy came from.
    private static let trashInstalled: Void = {
        Backup.moveToTrash = { u in
            var root = u
            while root.lastPathComponent != "app" { root.deleteLastPathComponent() }
            let trash = root.deletingLastPathComponent().appendingPathComponent("trash")
            // Like the real one: a second file of the same name gets another name.
            let taken = Paths.kind(trash.appendingPathComponent(u.lastPathComponent).path) != nil
            do { try FileManager.default.moveItem(at: u, to: trash.appendingPathComponent(taken ? "2 " + u.lastPathComponent : u.lastPathComponent)) }
            catch { print("TRASH \(u.path) => \(error)"); throw error }
        }
    }()

    deinit { try? FileManager.default.removeItem(at: root) }

    var trashed: [String] { Paths.entries(root.appendingPathComponent("trash").path).sorted() }
    func text(_ n: String) -> String? { try? String(contentsOfFile: n.hasPrefix("/") ? n : dir + "/" + n, encoding: .utf8) }
    func exists(_ n: String) -> Bool { Paths.kind(n.hasPrefix("/") ? n : dir + "/" + n) != nil }

    /// Everything in the work folder and beside it, with content, to compare before and after.
    var snapshot: [String: String] {
        var out: [String: String] = [:]
        func walk(_ d: String) {
            for e in Paths.entries(d) {
                let p = d + "/" + e
                if Paths.kind(p) == .folder { out[p] = "folder"; walk(p) } else { out[p] = (try? String(contentsOfFile: p, encoding: .utf8)) ?? "?" }
            }
        }
        walk(dir); walk(outside)
        return out
    }

    func assess(_ c: String) -> Risk.Assessment {
        Risk.assess(command: c, cwd: dir, workspace: .init(vars: workspace.variables(task: workspace.tmpRoot.appendingPathComponent("t")),
            safeRoots: [workspace.tmpRoot.path, workspace.tools.path, workspace.venv.path, workspace.skills.path],
            trustedScripts: workspace.trustedScripts, workFolders: [dir]))
    }

    /// Runs in the sandbox without any yes, as if the risk check had seen nothing.
    func contained(_ c: String, access: Access = Access(), mentioned: [String] = []) async -> Shell.Result {
        let task = workspace.newTaskFolder()
        let scope = Scope(items: [URL(fileURLWithPath: dir + "/" + (Paths.entries(dir).first ?? "x"))], workspace: workspace, task: task, path: "/usr/bin:/bin")
        var s = scope
        s.folders = [dir]; s.readable = [dir]
        let profile = Sandbox.profile(scope: s, access: access, mentioned: mentioned)
        return await Shell.run(["/bin/zsh", "-f", "-c", c], profile: profile, cwd: dir,
                               environment: ["PATH": "/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin", "HOME": NSHomeDirectory(), "TMPDIR": task.path + "/",
                                             "TMPPREFIX": task.path + "/zsh", "OUTSIDE": outside, "MAGIC_TMP": task.path], timeout: 40)
    }

    /// An agent whose questions are all answered with `answer`; the questions are collected.
    func agent(_ answer: Bool, items: [String] = ["a.txt"]) -> (Agent, Asked) {
        let asked = Asked()
        let a = Agent(items: items.map { URL(fileURLWithPath: $0.isEmpty ? dir : dir + "/" + $0) }, workspace: workspace,
                      connection: Connection(provider: .compatible, address: "http://127.0.0.1:9", model: "none") { "" }, language: "en",
                      handlers: .init(ask: { q in asked.add(q); return answer }, event: { _ in }))
        return (a, asked)
    }
}

final class Asked: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [Question] = []
    func add(_ q: Question) { lock.withLock { list.append(q) } }
    var all: [Question] { lock.withLock { list } }
}

extension Agent {
    func command(_ c: String, changes: [String] = []) async -> (step: Step, forModel: String) {
        let r = await perform(ToolCall(id: "1", name: "run_command", arguments: jsonString(["command": c, "changes_files": changes] as [String: Any])))
        // A step that did not run says why, in case a test fails only now and then.
        if !r.step.ok, r.step.summary != "declined" { print("STEP \(c.prefix(80)) => \(r.step.summary) | \(r.forModel.prefix(250).replacingOccurrences(of: "\n", with: " / "))") }
        return r
    }
}
