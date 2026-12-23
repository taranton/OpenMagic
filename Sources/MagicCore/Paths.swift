import Foundation

/// Path questions answered by the file system itself (symlinks, letter case), not by string work.
public enum Paths {
    public enum Kind { case file, folder, link }

    /// What is at this path right now; a symbolic link counts as itself, broken or not.
    public static func kind(_ p: String) -> Kind? {
        var s = stat()
        guard lstat(p, &s) == 0 else { return nil }
        switch s.st_mode & S_IFMT {
        case S_IFLNK:
            var t = stat()
            return stat(p, &t) == 0 && t.st_mode & S_IFMT == S_IFDIR ? .folder : .link
        case S_IFDIR: return .folder
        default: return .file
        }
    }

    static func isRealFolder(_ p: String) -> Bool {
        var s = stat()
        return lstat(p, &s) == 0 && s.st_mode & S_IFMT == S_IFDIR
    }

    /// The real location: symlinks in the folders resolved, and in the last part too unless
    /// `followLast` is false. Parts that do not exist yet are kept as written.
    public static func canonical(_ p: String, followLast: Bool = true) -> String {
        var base = (p as NSString).standardizingPath
        guard base.hasPrefix("/") else { return base }
        var rest: [String] = []
        if !followLast, base != "/" {
            rest = [(base as NSString).lastPathComponent]
            base = (base as NSString).deletingLastPathComponent
        }
        while true {
            if let r = realpath(base, nil) {
                defer { free(r) }
                let real = String(cString: r)
                return rest.reversed().reduce(real) { $0 == "/" ? "/" + $1 : $0 + "/" + $1 }
            }
            // A dangling link: where it points is where a write would land.
            if let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: base), rest.count < 40 {
                let next = dest.hasPrefix("/") ? dest : ((base as NSString).deletingLastPathComponent as NSString).appendingPathComponent(dest)
                if next != base {
                    let full = rest.reversed().reduce(next) { $0 + "/" + $1 }
                    return rest.isEmpty && Paths.kind(next) == .link ? full : canonicalNoLink(full)
                }
            }
            if base == "/" { return p }
            rest.append((base as NSString).lastPathComponent)
            base = (base as NSString).deletingLastPathComponent
        }
    }

    private static func canonicalNoLink(_ p: String) -> String {
        let parent = (p as NSString).deletingLastPathComponent
        guard let r = realpath(parent, nil) else { return p }
        defer { free(r) }
        return (String(cString: r) as NSString).appendingPathComponent((p as NSString).lastPathComponent)
    }

    public static func isInside(_ p: String, _ folder: String) -> Bool {
        p == folder || p.hasPrefix(folder == "/" ? "/" : folder + "/")
    }

    /// Names in a folder, hidden ones included, exactly as stored on disk.
    public static func entries(_ folder: String) -> [String] {
        guard let d = opendir(folder) else { return [] }
        defer { closedir(d) }
        var out: [String] = []
        while let e = readdir(d) {
            let name = withUnsafePointer(to: &e.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(e.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            if name != "." && name != ".." { out.append(name) }
        }
        return out
    }

    public static let home = canonical(NSHomeDirectory())

    /// The user's own files (home folder, other users, external and network disks), as opposed to
    /// the system and installed programs.
    public static func isPersonal(_ p: String) -> Bool {
        isInside(p, home) || isInside(p, "/Users") || isInside(p, "/Volumes") || isInside(p, "/Network")
    }

    /// Keys, passwords, mail, messages and browser data: closed even with a yes.
    public static func isSecret(_ p: String) -> Bool {
        guard isInside(p, home) else { return isInside(p, "/Library/Keychains") || isInside(p, "/private/etc/sudoers") }
        let lower = p.lowercased()
        return secrets.contains { isInside(lower, $0.lowercased()) }
    }
    static let secrets: [String] = [".ssh", ".gnupg", ".aws", ".azure", ".kube", ".docker", ".netrc", ".config/gcloud", ".config/gh", ".password-store",
                      "Library/Keychains", "Library/Cookies", "Library/Mail", "Library/Messages", "Library/Safari",
                      "Library/Application Support/Google/Chrome", "Library/Application Support/Firefox", "Library/Application Support/Arc",
                      "Library/Application Support/BraveSoftware", "Library/Application Support/Microsoft Edge", "Library/Application Support/com.apple.TCC"].map { home + "/" + $0 }

    public static func size(_ p: String, limit: Int64 = .max) -> Int64 {
        var s = stat()
        guard lstat(p, &s) == 0 else { return 0 }
        guard s.st_mode & S_IFMT == S_IFDIR else { return Int64(s.st_size) }
        var total: Int64 = 0
        for e in entries(p) {
            total += size(p + "/" + e, limit: limit)
            if total > limit { break }
        }
        return total
    }
}
