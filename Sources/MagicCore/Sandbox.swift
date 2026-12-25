import Foundation

/// What one task may touch without asking.
public struct Scope: Sendable {
    /// Folders new files may appear in. Whatever is already there stays as it is.
    public var folders: [String] = []
    /// The first of `folders` that the user picked: its files may be read. Of the others only the
    /// picked items themselves.
    public var readable: [String] = []
    /// The app's own places for this task (scratch folder, saved scripts, Python environment).
    public var ownWritable: [String] = []
    public var ownReadable: [String] = []
    /// Files and folders this task made: free to change again.
    public var own = Own()
    /// Folders in the home folder that hold the user's command-line programs.
    public var toolchains: [String] = []

    public init(folders: [String] = [], readable: [String] = [], ownWritable: [String] = [], ownReadable: [String] = [], toolchains: [String] = []) {
        self.folders = folders; self.readable = readable; self.ownWritable = ownWritable; self.ownReadable = ownReadable; self.toolchains = toolchains
    }
}

/// What a yes adds, for one command only: exactly what the question named.
public struct Access: Sendable, Equatable {
    public var change: [String] = []        // these existing items may change or go
    public var changeAnyIn: [String] = []   // the names are not known: anything in these folders
    public var saveTo: [String] = []        // more folders for new files
    public var read: [String] = []          // more personal files to read
    public var internet = false
    public var otherApps = false            // Apple events, launching apps
    public var unlimited = false            // software and system settings: no sandbox

    public init() {}

    public init(reasons: [Risk.Reason], scope: Scope) {
        for r in reasons {
            switch r.kind {
            case .delete, .overwrite, .edit, .append, .move, .permissions:
                if let t = r.targets {
                    change += t
                    for p in t where !scope.folders.contains(where: { Paths.isInside(Paths.canonical(p), $0) }) {
                        saveTo.append((Paths.canonical(p) as NSString).deletingLastPathComponent)
                        read.append(p)
                    }
                } else { changeAnyIn += scope.folders }
            case .saveOutside:
                saveTo += (r.targets ?? []).map { Paths.kind($0) == .folder ? $0 : ($0 as NSString).deletingLastPathComponent }.filter { Paths.kind($0) == .folder }
                read += r.targets ?? []
            case .readOutside: read += r.targets ?? []
            case .internet: internet = true
            case .program, .keep: break          // still contained
            case .automation: otherApps = true
            case .install, .system, .stopPrograms: unlimited = true
            }
        }
    }
}

/// Turns scope + access into a macOS sandbox profile (`sandbox-exec`). The system enforces it for
/// the command and everything it starts, whatever the risk check made of the text.
///
/// Without a yes a command can: read the chosen folder and the system, create new files in the
/// chosen folder, use the app's own scratch space. It cannot change or remove anything that was
/// there before, write elsewhere, read other personal files, use the network, talk to other apps
/// or stop them.
public enum Sandbox {
    /// More names than this in one folder make the profile slow to load (it grows with the
    /// square), so there only the names a command mentions may be created.
    static let maxEntries = 1500

    public static func profile(scope: Scope, access: Access, mentioned: [String]) -> String {
        var out = "(version 1)\n(allow default)\n(deny file-write*)\n"
        let own = Set(scope.own.whole)

        func q(_ p: String) -> String {
            "\"" + p.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        func rule(_ action: String, _ op: String, _ filters: [String]) {
            guard !filters.isEmpty else { return }
            for start in stride(from: 0, to: filters.count, by: 400) {
                out += "(\(action) \(op) \(filters[start..<min(start + 400, filters.count)].joined(separator: " ")))\n"
            }
        }
        func sub(_ ps: [String]) -> [String] { ps.map { "(subpath \(q($0)))" } }
        /// The path as written (its folder resolved) and where it really leads.
        func both(_ ps: [String]) -> [String] {
            var seen = Set<String>()
            return ps.flatMap { [Paths.canonical($0, followLast: false), Paths.canonical($0)] }.filter { seen.insert($0).inserted && $0 != "/" }
        }

        // Personal files are closed to reading; the chosen ones and the app's own open again.
        rule("deny", "file-read-data", sub(["/Users", "/Volumes", "/Network"]) + (Paths.isInside(Paths.home, "/Users") ? [] : sub([Paths.home])))
        rule("allow", "file-read-data", sub(both(scope.readable)))
        if (scope.readable + access.read).contains(where: { Paths.isInside(Paths.home, Paths.canonical($0)) }) {
            // The whole home folder was chosen: keys, mail, browser data and settings stay closed.
            out += "(deny file-read-data (subpath \(q(Paths.home + "/Library"))) (regex #\"^\(regexEscape(Paths.home))/\\.[^/]+\"))\n"
        }
        rule("allow", "file-read-data", sub(both(access.read.filter { !Paths.isInside(Paths.home, Paths.canonical($0)) } + access.change)))
        rule("allow", "file-read-data", sub(scope.ownWritable) + sub(both(scope.ownReadable + scope.toolchains)) + sub(Array(own))
             + sub([Paths.home + "/Library/Fonts", Paths.home + "/Library/ColorSync"]) + ["(literal \(q(Paths.home + "/.CFUserTextEncoding")))"])

        // Writing: the app's own places, then each folder with everything already in it closed.
        out += "(allow file-write* (literal \"/dev/null\") (literal \"/dev/tty\") (literal \"/dev/dtracehelper\") (regex #\"^/dev/fd/\"))\n"
        // Real paths, fixed when the app made the folders. The folders themselves stay in place: a
        // link put there instead would open whatever it leads to.
        rule("allow", "file-write*", sub(scope.ownWritable))
        rule("deny", "file-write*", scope.ownWritable.map { "(literal \(q($0)))" })
        let open = Set(access.changeAnyIn.map { Paths.canonical($0) })
        let named = mentioned.map { Paths.canonical($0) }
        var folders: [String] = []
        for f in scope.folders + access.saveTo {
            let c = Paths.canonical(f)
            if c != "/", !folders.contains(c) { folders.append(c) }
        }
        for p in scope.own.mixed where !folders.contains(p) { folders.append(p) }
        // Subfolders that were there before and get new files: open for new names, like the folder
        // itself. Named in the command as the place to save to, or as the parent of a new file.
        for p in named.prefix(2000) where folders.count < 40 {
            guard let base = folders.first(where: { Paths.isInside(p, $0) && $0 != p }), !own.contains(where: { Paths.isInside(p, $0) }) else { continue }
            var dir = p
            while dir != base, Paths.kind(dir) != .folder { dir = (dir as NSString).deletingLastPathComponent }
            if dir != base, !folders.contains(dir), !(dir as NSString).lastPathComponent.hasPrefix(".") { folders.append(dir) }
        }
        for f in folders.sorted(by: { $0.count < $1.count }) {
            let isOpen = open.contains { Paths.isInside(f, $0) }
            let names = isOpen ? [] : Paths.entries(f)
            let fresh = named.filter { Paths.isInside($0, f) && $0 != f && Paths.kind($0) == nil }
            if names.count > maxEntries {
                rule("allow", "file-write*", sub(fresh))
                rule("allow", "file-read-data", sub(fresh))
            } else {
                rule("allow", "file-write*", sub([f]))
                out += "(deny file-write* (literal \(q(f))))\n"
                rule("deny", "file-write*", sub(names.map { (f == "/" ? "" : f) + "/" + $0 }.filter { !own.contains($0) }))
                rule("allow", "file-read-data", sub(fresh))
            }
            out += "(deny file-write* (regex #\"^\(regexEscape(f))/\\.[^/]*\"))\n"
            if Paths.isInside(Paths.home, f) { rule("deny", "file-write*", sub([Paths.home + "/Library"])) }
        }
        rule("allow", "file-write*", sub(Array(own)))
        // Not where a link leads: that has to be named itself.
        rule("allow", "file-write*", sub(access.change.map { Paths.canonical($0, followLast: false) }.filter { $0 != "/" }))
        // Keys, mail and browser data stay closed whatever was allowed above.
        rule("deny", "file-read-data file-read-xattr file-write*", sub(Paths.secrets))

        if !access.internet { out += "(deny network*)\n" }
        out += "(deny signal)\n(allow signal (target same-sandbox))\n(deny file-link)\n"
        if !access.otherApps {
            out += "(deny appleevent-send)\n(deny mach-lookup)\n" + services
            if access.internet { out += internetServices }
        }
        return out
    }

    /// System services that media, document and Python tools need. Everything else (launching
    /// apps, clipboard, Keychain, settings, launchd jobs, screen) stays closed.
    private static let services = ##"""
    (allow mach-lookup (global-name "com.apple.trustd.agent") (global-name "com.apple.audio.AudioComponentRegistrar")
     (global-name "com.apple.metadata.mds") (global-name "com.apple.system.opendirectoryd.libinfo")
     (global-name "com.apple.system.notification_center") (global-name "com.apple.logd") (global-name "com.apple.fonts")
     (global-name "com.apple.lsd.mapdb")
     (global-name-regex #"^com\.apple\.coremedia\.") (global-name-regex #"^com\.apple\.audio\.") (global-name-regex #"^com\.apple\.videotoolbox")
     (xpc-service-name "com.apple.coremedia.videoencoder") (xpc-service-name "com.apple.coremedia.videodecoder")
     (xpc-service-name-regex #"^com\.apple\.(textkit|audio|coremedia|videotoolbox|ImageIO)"))

    """##
    private static let internetServices = """
    (allow mach-lookup (global-name "com.apple.SystemConfiguration.configd") (global-name "com.apple.networkd")
     (global-name "com.apple.nehelper") (global-name "com.apple.nesessionmanager.content-filter") (global-name "com.apple.dnssd.service"))

    """

    private static func regexEscape(_ s: String) -> String {
        var out = ""
        for c in s { if "\\^$.|?*+()[]{}\"".contains(c) { out += c == "\"" ? "." : "[\(c == "\\" || c == "^" || c == "]" ? "\\" : "")\(c)]" } else { out.append(c) } }
        return out
    }

    /// Does the output look like the sandbox stopped the command?
    public static func looksBlocked(_ output: String) -> Bool {
        ["Operation not permitted", "operation not permitted", "Permission denied", "permission denied", "PermissionError", "EPERM",
         "Could not resolve host", "nodename nor servname", "Read-only file system"].contains { output.contains($0) }
    }
}
