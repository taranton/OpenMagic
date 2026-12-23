import Foundation

/// Before an approved step changes or removes something, a copy is set aside; when the step did
/// change or remove it, the earlier version goes to the Trash. On an APFS disk the copy is a clone:
/// instant and without extra space.
struct Backup {
    private struct Saved { let original: String; let copy: URL; let stamp: String; let device: Int32; let inode: UInt64 }
    private var saved: [Saved] = []
    private let folder: URL
    /// Everything the step may touch has a copy.
    private(set) var complete = true

    /// Replaced in tests, so they do not fill the real Trash.
    nonisolated(unsafe) static var moveToTrash: @Sendable (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }

    /// Copies that cannot be clones (other disks) are made up to this size.
    static let copyLimit: Int64 = 1_000_000_000

    init(root: URL) { folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true) }

    static func targets(_ access: Access) -> [String] {
        var out: [String] = [], seen = Set<String>()
        let named = access.change.map { Paths.canonical($0, followLast: false) }
        let inside = access.changeAnyIn.flatMap { f in Paths.entries(f).filter { !$0.hasPrefix(".") }.map { f + "/" + $0 } }
        let behind = access.change.filter { Paths.kind($0) == .link }.map { Paths.canonical($0) }      // a write goes through the link
        for p in named + inside + behind
        where Paths.kind(p) != nil && seen.insert(p).inserted { out.append(p) }
        return out
    }

    /// Could all of this be copied? Asked before the question, so the question can say so.
    static func canSave(_ access: Access, root: URL) -> Bool {
        if access.unlimited || access.otherApps { return false }
        let ts = targets(access)
        if ts.count > 3000 { return false }
        var s = stat()
        guard stat(root.path, &s) == 0 else { return false }
        return ts.allSatisfy { p in
            if Paths.isInside(root.path, p) { return false }
            var t = stat()
            return lstat(p, &t) == 0 && (t.st_dev == s.st_dev || Paths.size(p, limit: copyLimit) <= copyLimit)
        }
    }

    mutating func save(_ access: Access) {
        guard !access.unlimited else { complete = false; return }
        for (i, p) in Self.targets(access).prefix(3000).enumerated() {
            let place = folder.appendingPathComponent(String(i), isDirectory: true)
            try? FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            let copy = place.appendingPathComponent((p as NSString).lastPathComponent)
            var done = clonefile(p, copy.path, UInt32(CLONE_NOFOLLOW)) == 0
            if !done, Paths.size(p, limit: Self.copyLimit) <= Self.copyLimit {
                done = (try? FileManager.default.copyItem(atPath: p, toPath: copy.path)) != nil
            }
            guard done else { complete = false; continue }
            var s = stat(); lstat(p, &s)
            saved.append(Saved(original: p, copy: copy, stamp: Self.stamp(p), device: s.st_dev, inode: s.st_ino))
        }
    }

    /// The step will not run after all.
    func discard() { try? FileManager.default.removeItem(at: folder) }

    /// After the step: earlier versions of what changed or is gone → Trash. Returns their names,
    /// and the folder they are still in when the Trash did not take them.
    func finish() -> (trashed: [String], kept: String?) {
        var names: [String] = []
        for s in saved where Self.stamp(s.original) != s.stamp {
            // Gone from its place but alive under another name on the same disk: only moved.
            if Paths.kind(s.original) == nil, livesElsewhere(s) { continue }
            if (try? Self.moveToTrash(s.copy)) != nil { names.append((s.original as NSString).lastPathComponent) }
            else { return (names, folder.path) }     // keep the copies: better clutter than a lost file
        }
        try? FileManager.default.removeItem(at: folder)
        return (names, nil)
    }

    /// Moved and still the same: not overwritten since, and not in the app's scratch space, which is emptied.
    private func livesElsewhere(_ s: Saved) -> Bool {
        let fd = open("/.vol/\(s.device)/\(s.inode)", O_RDONLY | O_NONBLOCK)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &buf) == 0 else { return false }
        let now = String(cString: buf), app = Paths.canonical(folder.deletingLastPathComponent().deletingLastPathComponent().path)
        return !now.contains("/.Trash") && !Paths.isInside(now, app) && Self.stamp(now) == s.stamp
    }

    /// Changes whenever the content could have changed (size, dates and identity; folders with
    /// everything inside).
    private static func stamp(_ p: String) -> String {
        func one(_ p: String) -> String {
            var s = stat()
            guard lstat(p, &s) == 0 else { return "-" }
            return "\(s.st_ino).\(s.st_size).\(s.st_mtimespec.tv_sec).\(s.st_mtimespec.tv_nsec).\(s.st_mode)"
        }
        guard Paths.kind(p) == .folder else { return one(p) }
        var h = Hasher()
        func walk(_ d: String) {
            for e in Paths.entries(d).sorted() where e != ".DS_Store" {
                let q = d + "/" + e
                h.combine(e)
                var s = stat()
                if lstat(q, &s) == 0, s.st_mode & S_IFMT == S_IFDIR { walk(q) } else { h.combine(one(q)) }
            }
        }
        walk(p)
        return String(h.finalize())
    }
}
