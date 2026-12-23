import Foundation

/// What this task made itself and may change again without a question. Kept as single files with
/// their identity on disk: a file of the user that lands under the same name, or inside a folder
/// the task made, is never taken for one of these.
public struct Own: Sendable, Equatable {
    private var ids: [String: String] = [:]
    public init() {}

    private static func id(_ p: String) -> (String, folder: Bool)? {
        var s = stat()
        guard lstat(p, &s) == 0 else { return nil }
        return ("\(s.st_dev).\(s.st_ino)", s.st_mode & S_IFMT == S_IFDIR)
    }
    private static func children(_ p: String) -> [String] { Paths.entries(p).filter { $0 != ".DS_Store" }.map { p + "/" + $0 } }

    /// All of it is the task's own; `p` is a real path. A path that does not exist yet counts by its folder.
    public func holds(_ p: String) -> Bool {
        guard let now = Self.id(p) else {
            let up = (p as NSString).deletingLastPathComponent
            return up != p && up != "/" && !up.isEmpty && ids.keys.contains { Paths.isInside(up, $0) } && holds(up)
        }
        guard ids[p] == now.0 else { return false }
        return !now.folder || Self.children(p).allSatisfy(holds)
    }

    /// Files and folders that are the task's own through and through, without what lies inside them.
    var whole: [String] {
        var out: [String] = []
        for p in ids.keys.sorted() where !(out.last.map { Paths.isInside(p, $0) } ?? false) && Self.id(p) != nil && holds(p) { out.append(p) }
        return out
    }
    /// Folders the task made that now hold something else as well.
    var mixed: [String] { ids.keys.filter { p in Self.id(p).map { $0.folder && $0.0 == ids[p] } ?? false && !holds(p) } }

    struct Before { var inside: Set<String> }
    /// Call before a command runs …
    mutating func before() -> Before {
        ids = ids.filter { Self.id($0.key)?.0 == $0.value }
        return Before(inside: Set(ids.keys.filter { Self.id($0)?.folder == true }.flatMap(Self.children)))
    }
    /// … and after it, only when it ran without a yes: then nothing of the user can have moved.
    mutating func after(_ b: Before, fresh: [String]) {
        func add(_ p: String, _ depth: Int = 0) {
            guard ids.count < 20_000, depth < 30, let i = Self.id(p) else { return }
            ids[p] = i.0
            if i.folder { for c in Self.children(p) { add(c, depth + 1) } }
        }
        for (p, old) in ids {
            guard let now = Self.id(p) else { ids[p] = nil; continue }
            if now.0 != old { ids[p] = now.0 }
            if now.folder { for c in Self.children(p) where !b.inside.contains(c) && ids[c] == nil { add(c) } }
        }
        for p in fresh { add(p) }
    }
}
