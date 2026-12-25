import Foundation

/// Helper scripts for later tasks. A task works on a copy of the scripts folder, so nothing it
/// writes there outlives it by itself: at the end the user sees the exact text and decides. Text
/// hidden in a file could otherwise leave something behind for the tasks that come after.
struct Keep {
    struct File: Equatable { var name: String; var data: Data; var text: String; var runs: Bool }

    static let maxFiles = 20, maxSize = 200_000
    let copy: URL, real: URL
    /// What the user has already seen and declined; not asked about again in this task.
    private var declined: [String: Data] = [:]

    init(real: URL, copy: URL) {
        self.real = real; self.copy = copy
        for (n, f) in Self.files(real) { Self.write(f, to: copy.appendingPathComponent(n)) }
    }

    /// Plain text files by their path inside the folder. Links, folders behind links, and anything
    /// that cannot be shown as text are left out: what cannot be read cannot be agreed to.
    private static func files(_ folder: URL) -> [String: File] {
        var out: [String: File] = [:]
        func walk(_ sub: String, _ depth: Int) {
            for e in Paths.entries(folder.path + sub).sorted() where !e.hasPrefix(".") && out.count < 500 {
                let rel = sub + "/" + e, p = folder.path + rel
                if Paths.kind(p) == .folder { if depth < 5 { walk(rel, depth + 1) }; continue }
                guard let (data, runs) = read(p), !data.contains(0), let text = String(data: data, encoding: .utf8) else { continue }
                let name = String(rel.dropFirst())
                out[name] = File(name: name, data: data, text: text, runs: runs)
            }
        }
        if Paths.isRealFolder(folder.path) { walk("", 0) }
        return out
    }

    private static func read(_ p: String) -> (Data, Bool)? {
        let fd = open(p, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var s = stat()
        guard fstat(fd, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_size <= maxSize, let d = try? h.read(upToCount: maxSize + 1), d.count <= maxSize else { return nil }
        return (d, s.st_mode & S_IXUSR != 0)
    }

    @discardableResult
    private static func write(_ f: File, to u: URL) -> Bool {
        try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? f.data.write(to: u, options: .atomic)) != nil else { return false }
        try? FileManager.default.setAttributes([.posixPermissions: f.runs ? 0o700 : 0o600], ofItemAtPath: u.path)
        return true
    }

    /// New and changed files, with the very bytes that would be saved.
    func changes() -> [File] {
        let old = Self.files(real)
        return Array(Self.files(copy).values.filter { old[$0.name]?.data != $0.data && declined[$0.name] != $0.data }.sorted { $0.name < $1.name }.prefix(Self.maxFiles))
    }

    /// The exact text, for the question and the log.
    static func shown(_ files: [File]) -> String {
        files.map { "── \($0.name) ──\n" + $0.text.trimmingCharacters(in: .newlines) }.joined(separator: "\n\n")
    }

    mutating func decline(_ files: [File]) { for f in files { declined[f.name] = f.data } }

    /// Saves what was shown, not what the folder may hold by now.
    func save(_ files: [File]) -> Bool {
        guard Paths.isRealFolder(real.path) else { return false }
        return files.allSatisfy { Self.write($0, to: real.appendingPathComponent($0.name)) }
    }
}
