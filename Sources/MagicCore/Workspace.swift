import Foundation

/// The app's own folder: ~/Library/Application Support/<app>/
///   skills/     built-in playbooks and scripts (read-only for commands)
///   venv/       Python environment kept between tasks
///   tools/      helper scripts the user agreed to keep + INDEX.md
///   tmp/<task>/ scratch space of one task, removed when the task is closed
///   backups/    copies made before an approved change (out of reach of commands)
public struct Workspace: Sendable {
    public let root: URL
    public init(root: URL) { self.root = root }

    public var skills: URL { root.appendingPathComponent("skills", isDirectory: true) }
    public var venv: URL { root.appendingPathComponent("venv", isDirectory: true) }
    public var tools: URL { root.appendingPathComponent("tools", isDirectory: true) }
    public var tmpRoot: URL { root.appendingPathComponent("tmp", isDirectory: true) }
    public var backups: URL { root.appendingPathComponent("backups", isDirectory: true) }

    public func prepare() {
        let fm = FileManager.default
        makeFolders()
        installSkills()
        // Scratch left behind by a crash.
        for u in old(tmpRoot, 6 * 3600) { try? fm.removeItem(at: u) }
        // Copies left behind by a crash may be the only ones: they go to the Trash, never away.
        for u in old(backups, 3600) {
            if u.lastPathComponent.hasPrefix("write-") { try? fm.removeItem(at: u) } else { try? Backup.moveToTrash(u) }
        }
    }

    private func makeFolders() {
        for u in [skills, tools, tmpRoot, backups] {
            if !Paths.isRealFolder(u.path) { unlink(u.path) }      // a link or a file in its place
            try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
    }

    private func old(_ folder: URL, _ seconds: TimeInterval) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? []).filter {
            Date().timeIntervalSince((try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()) > seconds
        }
    }

    private func installSkills() {
        for skill in Skills.all {
            for (rel, text) in skill.files {
                let u = skills.appendingPathComponent(skill.name).appendingPathComponent(rel)
                if (try? String(contentsOf: u, encoding: .utf8)) == text { continue }
                try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? text.write(to: u, atomically: true, encoding: .utf8)
            }
        }
    }

    public func newTaskFolder() -> URL {
        makeFolders()       // the first task may come before `prepare` is through
        let u = tmpRoot.appendingPathComponent(UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return URL(fileURLWithPath: Paths.canonical(u.path), isDirectory: true)
    }

    public func removeTaskFolder(_ u: URL) {
        guard Paths.canonical(u.deletingLastPathComponent().path) == Paths.canonical(tmpRoot.path) else { return }
        try? FileManager.default.removeItem(at: u)
    }

    public var venvReady: Bool { FileManager.default.isExecutableFile(atPath: venv.appendingPathComponent("bin/python").path) }

    func variables(task: URL, tools: URL? = nil) -> [String: String] {
        ["MAGIC_TMP": task.path, "MAGIC_TOOLS": (tools ?? self.tools).path, "MAGIC_VENV": venv.path, "MAGIC_SKILLS": skills.path]
    }

    /// Text of the bundled skill scripts by path: an unmodified copy runs without a question.
    var trustedScripts: [String: String] {
        var out: [String: String] = [:]
        for skill in Skills.all {
            for (rel, text) in skill.files where rel.hasPrefix("assets/") {
                out[skills.appendingPathComponent(skill.name).appendingPathComponent(rel).standardizedFileURL.path] = text
            }
        }
        return out
    }

    func skill(_ name: String) -> String? {
        guard let s = Skills.all.first(where: { $0.name == name.trimmingCharacters(in: .whitespaces).lowercased() }) else { return nil }
        return s.files["SKILL.md"]
    }

    static func skillDescription(_ s: Skills.Bundled) -> String {
        s.files["SKILL.md"]?.split(separator: "\n").first { $0.hasPrefix("description:") }.map { $0.dropFirst(12).trimmingCharacters(in: .whitespaces) } ?? ""
    }

    func toolsIndex() -> String {
        guard let text = try? String(contentsOf: tools.appendingPathComponent("INDEX.md"), encoding: .utf8) else { return "" }
        return text.split(separator: "\n").filter { $0.trimmingCharacters(in: .whitespaces).hasPrefix("-") }.prefix(40).joined(separator: "\n")
    }
}

extension Scope {
    /// Files picked in Finder: their folders may be read and get new files. A picked folder may
    /// be read, and new files may also appear next to it (an archive of the folder, say).
    public init(items: [URL], workspace: Workspace, task: URL, tools: URL? = nil, path: String) {
        self.init()
        for u in items.isEmpty ? [FileManager.default.homeDirectoryForCurrentUser] : items {
            let p = Paths.canonical(u.path)
            let parent = (p as NSString).deletingLastPathComponent
            var add = [parent]
            if Paths.kind(p) == .folder {
                add = Paths.isInside(Paths.home, p) || ["/", "/Volumes", "/Users"].contains(parent) ? [p] : [p, parent]
                if !readable.contains(p) { readable.append(p) }
            } else if !readable.contains(parent) { readable.append(parent) }
            for f in add where !folders.contains(f) && f != "/" { folders.append(f) }
        }
        // The saved scripts themselves are closed: a task gets a copy (Keep.swift).
        ownWritable = [task.path, tools?.path].compactMap { $0 }.map { Paths.canonical($0, followLast: false) }
        ownReadable = [workspace.venv.path, workspace.skills.path, workspace.tools.path]
        // Command-line programs the user installed in the home folder.
        toolchains = path.split(separator: ":").map(String.init).filter { Paths.isInside(Paths.canonical($0), Paths.home) }
            + [".local/share/uv", ".local/pipx", ".pyenv", ".nvm", ".rbenv", "miniconda3", "miniforge3", "anaconda3"].map { Paths.home + "/" + $0 }
        toolchains = toolchains.filter { Paths.kind($0) == .folder && Paths.canonical($0) != Paths.home && !Paths.isSecret(Paths.canonical($0)) }
    }
}
