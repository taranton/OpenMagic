import Foundation

/// Decides, BEFORE a shell command runs, whether it may change or remove something the user
/// already has (delete, overwrite, move, install, change settings), reach the internet, touch
/// files outside the chosen folder or run something that cannot be checked. Those commands wait
/// for the user's yes; everything else runs without asking.
///
/// It reads the command the way zsh would split it (quotes, `;` `&&` `|`, redirections,
/// `$(…)`, heredocs, `for f in *.png` loops) and knows what the usual file tools write.
/// Where it cannot tell (a program it does not know, an output name only known at run time,
/// a script), it says "risky": a needless question is cheap, a lost file is not.
///
/// This is the first of two layers. The second is the macOS sandbox (Sandbox.swift): whatever
/// this check misses still cannot change an existing file, because the system refuses the write.
public enum Risk {

    /// What a step wants to do. Drives the plain-language question and the access a yes gives.
    public enum Kind: String, Sendable, CaseIterable {
        case delete, overwrite, edit, append, move, permissions   // change existing items
        case saveOutside, readOutside                             // leave the chosen folder
        case internet                                             // send or fetch data
        case program                                              // cannot be checked; stays contained
        case install, system, automation, stopPrograms            // need more than the sandbox allows
        case keep                                                 // leave a helper script for later tasks
    }

    public struct Reason: Sendable, Equatable {
        public var kind: Kind
        /// Plain English, for the log, the model and the "Details" part of the question.
        public var text: String
        /// Absolute paths the step is known to touch; nil = only known when it runs.
        public var targets: [String]?
        /// The program or address, when that is what matters.
        public var subject: String = ""
        public init(_ kind: Kind, _ text: String, targets: [String]? = nil, subject: String = "") {
            self.kind = kind; self.text = text; self.targets = targets; self.subject = subject
        }
    }

    public struct Assessment: Sendable {
        public var reasons: [Reason] = []
        public var risky: Bool { !reasons.isEmpty }
        /// Never runs, not even with a yes (administrator rights). The text goes to the model.
        public var refused: String?
        /// Helper scripts the command writes among the user's files (`cat > x.py <<EOF` outside
        /// the app's own folder). They are sent back to the model instead of running.
        public var strayScripts: [String] = []
        /// Packages the command installs into the app's own Python environment (plain names only).
        public var packages: [String] = []
        public var createsEnvironment = false
        /// Every path the command names, resolved (existing or not).
        public var mentioned: [String] = []
        /// Programs that do more than read, besides those that need extra rights: a step that
        /// needs extra rights must not carry them along.
        public var otherPrograms: [String] = []

        /// One plain command and nothing else, with every word readable: only such a step may get
        /// rights beyond the sandbox.
        public var single = false

        public func has(_ kinds: Kind...) -> Bool { reasons.contains { kinds.contains($0.kind) } }
        public var texts: [String] { reasons.map(\.text) }
    }

    /// The app's own folder: its scratch space, saved helper scripts and Python environment.
    /// Changes inside `safeRoots` never need a yes; `vars` are the environment variables commands
    /// get ($MAGIC_TMP …), so `"$MAGIC_TMP/x.py"` resolves to a path. `trustedScripts` maps a
    /// bundled skill script's path to its shipped text: an unmodified copy never replaces a file.
    public struct Workspace: Sendable {
        public var vars: [String: String] = [:]
        public var safeRoots: [String] = []
        public var trustedScripts: [String: String] = [:]
        /// Folders of this task: reading them is what the user asked for …
        public var workFolders: [String] = []
        /// … and new files may appear in these.
        public var saveFolders: [String] = []
        /// Results this task made itself: replacing or deleting them loses nothing of the user's.
        public var own = Own()
        public init(vars: [String: String] = [:], safeRoots: [String] = [], trustedScripts: [String: String] = [:],
                    workFolders: [String] = [], saveFolders: [String]? = nil, own: Own = Own()) {
            self.vars = vars; self.safeRoots = safeRoots; self.trustedScripts = trustedScripts
            self.workFolders = workFolders; self.saveFolders = saveFolders ?? workFolders; self.own = own
        }

        /// Resolves symlinks first, so a link planted in the scratch folder does not count as "own".
        public func owns(_ p: String) -> Bool {
            let real = Paths.canonical(p)
            if safeRoots.contains(where: { Paths.isInside(real, Paths.canonical($0, followLast: false)) }) { return true }
            return own.holds(real)
        }
        /// May be read without asking.
        public func covers(_ p: String) -> Bool {
            let real = Paths.canonical(p)
            return owns(p) || workFolders.contains { Paths.isInside(real, Paths.canonical($0)) } || saveFolders.contains { Paths.canonical($0) == real }
        }
        /// A new file may appear here without asking.
        public func allowsSaving(_ p: String) -> Bool {
            let real = Paths.canonical(p)
            return owns(p) || saveFolders.contains { Paths.isInside(real, Paths.canonical($0)) }
        }
    }

    public static func assess(command: String, cwd: String, workspace: Workspace) -> Assessment {
        var ctx = Context(cwd: cwd, ws: workspace)
        analyze(command, &ctx, depth: 0)
        checkPlaces(&ctx)
        var out = Assessment()
        var seen = Set<String>()
        out.reasons = ctx.reasons.filter { seen.insert($0.kind.rawValue + $0.text).inserted }
        out.refused = ctx.refused
        out.strayScripts = ctx.stray
        out.packages = ctx.packages
        out.createsEnvironment = ctx.createsEnvironment
        out.mentioned = ctx.mentioned
        out.otherPrograms = ctx.others
        out.single = isSingle(command)
        return out
    }

    private static func isSingle(_ command: String) -> Bool {
        let p = parse(command)
        guard p.commands.count == 1, p.substitutions.isEmpty, let c = p.commands.first, c.heredoc.isEmpty else { return false }
        func plain(_ w: Word) -> Bool {
            let t = w.text.replacingOccurrences(of: #"\$(\{MAGIC_[A-Z]+\}|MAGIC_[A-Z]+\b)"#, with: "", options: .regularExpression)
            return !w.glob && !w.brace && !(w.dynamic && (t.contains("$") || t.contains("`")))
        }
        return c.words.allSatisfy(plain) && c.redirects.allSatisfy { plain($0.target) }
    }

    /// A `write_file` call: needs a yes when it would replace a file or leave the chosen folder.
    public static func assessWrite(path: String, workspace: Workspace) -> Assessment {
        var out = Assessment()
        out.mentioned = [path]
        if workspace.owns(path) { return out }
        if !workspace.allowsSaving(path) {
            out.reasons.append(Reason(.saveOutside, "writes outside the chosen folder: \(display(path))", targets: [path]))
        }
        if let kind = Paths.kind(path) {
            out.reasons.append(Reason(.overwrite, kind == .folder ? "writes a file over an existing folder: \(display(path))"
                : "replaces the existing file \(display(path)) with new content", targets: withDestinations(.overwrite, [path])))
        }
        return out
    }

    // MARK: - Lexing

    struct Word: Sendable {
        var text: String          // quotes removed, `$…` constructs kept verbatim
        var dynamic = false       // contains $VAR / $(…) / `…`
        var glob = false          // contains unquoted * ? [
        var brace = false         // contains an unquoted {a,b} / {1..9} list
    }
    struct Redirect: Sendable { var op: String; var target: Word }
    struct Command: Sendable {
        var words: [Word] = []
        var redirects: [Redirect] = []
        var heredoc: String = ""
    }
    struct Parsed: Sendable {
        var commands: [Command] = []
        var substitutions: [String] = []   // inner text of $(…), `…`, <(…)
        var comments: [String] = []
    }

    static func parse(_ s: String) -> Parsed {
        let ch = Array(s)
        var out = Parsed()
        var cur = Command()
        var word = "", inWord = false, dyn = false, glob = false, brace = false
        var pendingRedirect: String?
        var pendingHeredocs: [(delim: String, strip: Bool)] = []

        func endWord() {
            guard inWord else { return }
            let w = Word(text: word, dynamic: dyn, glob: glob, brace: brace)
            if let op = pendingRedirect {
                cur.redirects.append(Redirect(op: op, target: w))
                pendingRedirect = nil
            } else {
                cur.words.append(w)
            }
            word = ""; inWord = false; dyn = false; glob = false; brace = false
        }
        func endCommand() {
            endWord()
            pendingRedirect = nil
            if !cur.words.isEmpty || !cur.redirects.isEmpty { out.commands.append(cur) }
            cur = Command()
        }
        /// Text up to the bracket that closes the one at `open` (exclusive), and the index after it.
        func balanced(from open: Int, _ l: Character, _ r: Character) -> (String, Int) {
            var depth = 0, j = open
            var sq = false, dq = false
            while j < ch.count {
                let c = ch[j]
                if c == "\\" && !sq { j += 2; continue }
                if c == "'" && !dq { sq.toggle() } else if c == "\"" && !sq { dq.toggle() }
                else if !sq && !dq {
                    if c == l { depth += 1 } else if c == r {
                        depth -= 1
                        if depth == 0 { return (String(ch[(open + 1)..<j]), j + 1) }
                    }
                }
                j += 1
            }
            return (String(ch[min(open + 1, ch.count)...]), ch.count)
        }

        /// `{a,b}` or `{1..9}` starting here, before the next space.
        func hasBraceList(_ ch: [Character], _ at: Int) -> Bool {
            var j = at + 1, inner = ""
            while j < ch.count, !" \t\n;".contains(ch[j]) {
                if ch[j] == "}" { return inner.contains(",") || inner.contains("..") }
                inner.append(ch[j]); j += 1
            }
            return false
        }

        var i = 0
        while i < ch.count {
            let c = ch[i]
            switch c {
            case "\\":
                if i + 1 < ch.count {
                    if ch[i + 1] != "\n" { word.append(ch[i + 1]); inWord = true }
                    i += 2
                } else { i += 1 }
                continue
            case "'":
                var j = i + 1
                while j < ch.count, ch[j] != "'" { word.append(ch[j]); j += 1 }
                inWord = true
                i = j + 1
                continue
            case "\"":
                var j = i + 1
                inWord = true
                while j < ch.count, ch[j] != "\"" {
                    let d = ch[j]
                    if d == "\\", j + 1 < ch.count, "\"$`\\".contains(ch[j + 1]) {
                        word.append(ch[j + 1]); j += 2; continue
                    }
                    if d == "$" {
                        dyn = true
                        if j + 1 < ch.count, ch[j + 1] == "(" {
                            let (inner, next) = balanced(from: j + 1, "(", ")")
                            out.substitutions.append(inner)
                            word += "$(" + inner + ")"
                            j = next; continue
                        }
                        if j + 1 < ch.count, ch[j + 1] == "{" {
                            let (inner, next) = balanced(from: j + 1, "{", "}")
                            word += "${" + inner + "}"
                            j = next; continue
                        }
                    }
                    if d == "`" {
                        dyn = true
                        var k = j + 1
                        var inner = ""
                        while k < ch.count, ch[k] != "`" { inner.append(ch[k]); k += 1 }
                        out.substitutions.append(inner)
                        word += "`" + inner + "`"
                        j = k + 1; continue
                    }
                    word.append(d); j += 1
                }
                i = j + 1
                continue
            case "$":
                dyn = true; inWord = true
                if i + 1 < ch.count, ch[i + 1] == "(" {
                    let (inner, next) = balanced(from: i + 1, "(", ")")
                    if !inner.hasPrefix("(") { out.substitutions.append(inner) }   // $((…)) is arithmetic
                    word += "$(" + inner + ")"
                    i = next; continue
                }
                if i + 1 < ch.count, ch[i + 1] == "{" {
                    let (inner, next) = balanced(from: i + 1, "{", "}")
                    word += "${" + inner + "}"
                    i = next; continue
                }
                word.append(c); i += 1; continue
            case "`":
                dyn = true; inWord = true
                var k = i + 1
                var inner = ""
                while k < ch.count, ch[k] != "`" { inner.append(ch[k]); k += 1 }
                out.substitutions.append(inner)
                word += "`" + inner + "`"
                i = k + 1; continue
            case "#" where !inWord:
                var k = i + 1
                var text = ""
                while k < ch.count, ch[k] != "\n" { text.append(ch[k]); k += 1 }
                out.comments.append(text.trimmingCharacters(in: .whitespaces))
                i = k; continue
            case " ", "\t":
                endWord(); i += 1; continue
            case "\n":
                endCommand()
                i += 1
                // Heredoc bodies follow the line that opened them; they are data, not commands.
                for hd in pendingHeredocs {
                    var body: [String] = []
                    while i < ch.count {
                        var k = i
                        var line = ""
                        while k < ch.count, ch[k] != "\n" { line.append(ch[k]); k += 1 }
                        i = min(k + 1, ch.count)
                        let probe = hd.strip ? line.trimmingCharacters(in: .whitespaces) : line
                        if probe == hd.delim { break }
                        body.append(line)
                    }
                    if !out.commands.isEmpty {
                        out.commands[out.commands.count - 1].heredoc += body.joined(separator: "\n") + "\n"
                    }
                }
                pendingHeredocs = []
                continue
            case ";":
                endCommand(); i += 1; continue
            case "&":
                if i + 1 < ch.count, ch[i + 1] == "&" { endCommand(); i += 2; continue }
                if i + 1 < ch.count, ch[i + 1] == ">" {
                    endWord()
                    let append = i + 2 < ch.count && ch[i + 2] == ">"
                    pendingRedirect = append ? ">>" : ">"
                    i += append ? 3 : 2; continue
                }
                endCommand(); i += 1; continue
            case "|":
                if i + 1 < ch.count, ch[i + 1] == "|" || ch[i + 1] == "&" { endCommand(); i += 2; continue }
                endCommand(); i += 1; continue
            case "(", ")":
                if c == "(", inWord { word.append(c); glob = true; i += 1; continue }   // zsh glob qualifier
                if c == ")", inWord, glob { word.append(c); i += 1; continue }
                endCommand(); i += 1; continue
            case ">", "<":
                // A file-descriptor number glued in front (2>, 1>>) is not a word.
                if inWord, !word.isEmpty, word.allSatisfy(\.isNumber), !dyn { word = ""; inWord = false }
                endWord()
                var op = String(c)
                var j = i + 1
                if c == "<", j < ch.count, ch[j] == "(" {           // <(…) process substitution
                    let (inner, next) = balanced(from: j, "(", ")")
                    out.substitutions.append(inner)
                    i = next; continue
                }
                if c == ">", j < ch.count, ch[j] == "(" {           // >(…) process substitution
                    let (inner, next) = balanced(from: j, "(", ")")
                    out.substitutions.append(inner)
                    i = next; continue
                }
                while j < ch.count, ch[j] == ">" || ch[j] == "<" || ch[j] == "|" || ch[j] == "&" || ch[j] == "-" {
                    if ch[j] == "&" {
                        // >&2, >&- : duplicating a descriptor writes no file
                        var k = j + 1
                        while k < ch.count, ch[k].isNumber || ch[k] == "-" { k += 1 }
                        if k > j + 1 { op = "dup"; j = k; break }
                    }
                    if ch[j] == "-" && !op.hasPrefix("<<") { break }
                    op.append(ch[j]); j += 1
                }
                if op == "dup" { i = j; continue }
                if op.hasPrefix("<<") && op != "<<<" {
                    // heredoc: the next word is its delimiter
                    var k = j
                    while k < ch.count, ch[k] == " " { k += 1 }
                    var delim = ""
                    while k < ch.count, !" \t\n;|&<>".contains(ch[k]) { delim.append(ch[k]); k += 1 }
                    delim = delim.replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "\"", with: "")
                        .replacingOccurrences(of: "\\", with: "")
                    pendingHeredocs.append((delim, op.hasSuffix("-")))
                    i = k; continue
                }
                pendingRedirect = op
                i = j; continue
            case "{" where hasBraceList(ch, i):
                brace = true; inWord = true; word.append(c); i += 1; continue
            case "*", "?", "[":
                glob = true; inWord = true; word.append(c); i += 1; continue
            default:
                word.append(c); inWord = true; i += 1; continue
            }
        }
        endCommand()
        return out
    }
    // MARK: - Analysis

    private struct Context {
        var cwd: String
        var ws: Workspace
        /// Script files written earlier in the same command (`cat > x.py <<'EOF' … EOF`), so a
        /// later `python x.py` can be checked before the file exists.
        var pending: [String: String] = [:]
        var stray: [String] = []
        var loopVars: [String: [String]?] = [:]
        var reasons: [Reason] = []
        var refused: String?
        var packages: [String] = []
        var createsEnvironment = false
        var mentioned: [String] = []
        var others: [String] = []
        var program = ""

        init(cwd: String, ws: Workspace) { self.cwd = cwd; self.ws = ws }

        mutating func add(_ kind: Kind, _ text: String, _ targets: [String]? = nil, subject: String = "") {
            reasons.append(Reason(kind, text, targets: Risk.withDestinations(kind, targets), subject: subject))
            if [.install, .system, .stopPrograms].contains(kind) { others.removeAll { $0 == program } }
        }
        mutating func absorb(_ sub: Context, prefix: String = "") {
            reasons += sub.reasons.map { var r = $0; r.text = prefix + r.text; return r }
            mentioned += sub.mentioned; others += sub.others; stray += sub.stray
            refused = refused ?? sub.refused
        }
    }

    private static func analyze(_ command: String, _ ctx: inout Context, depth: Int) {
        guard depth < 5 else { ctx.add(.program, "runs a deeply nested command that cannot be checked"); return }
        let parsed = parse(command)
        for c in parsed.comments where c.lowercased().contains("risk") {
            ctx.add(.program, "the assistant itself marked this step as risky: \(clean(c))")
        }
        for sub in parsed.substitutions { analyze(sub, &ctx, depth: depth + 1) }
        for cmd in parsed.commands { analyzeCommand(cmd, &ctx, depth: depth) }
    }

    private static let prefixWords: Set<String> = [
        "do", "then", "else", "elif", "if", "while", "until", "!", "{", "}", "time", "noglob", "nocorrect",
        "builtin", "command", "nohup", "exec", "caffeinate", "stdbuf", "-",
    ]
    private static let structural: Set<String> = [
        "done", "fi", "esac", "case", "in", ";;", "select", "function", "break", "continue",
        "return", "exit", "wait", "[[", "]]", "local", "typeset", "declare", "export", "set",
        "setopt", "unsetopt", "unset", "read", "shift", "true", "false", ":", "emulate", "zmodload",
    ]
    private static let scriptExtensions: Set<String> = ["py", "sh", "zsh", "bash", "js", "mjs", "rb", "pl", "swift", "applescript", "scpt"]

    private static func analyzeCommand(_ cmd: Command, _ ctx: inout Context, depth: Int) {
        let firstName = cmd.words.first.map { ($0.text as NSString).lastPathComponent } ?? ""
        if !cmd.heredoc.isEmpty, ["cat", "tee"].contains(firstName) {
            let outs = cmd.redirects.filter { [">", ">|", ">!"].contains($0.op) }.map(\.target)
                + (firstName == "tee" ? positional(Array(cmd.words.dropFirst())) : [])
            for w in outs {
                if let ps = paths(w, ctx), ps.count == 1 { ctx.pending[ps[0]] = cmd.heredoc }
            }
        }
        // Redirections first: `> file` replaces a file whatever the program is.
        for r in cmd.redirects {
            note([r.target], &ctx)
            switch r.op {
            case ">", ">|", ">!", "<>":
                if let ps = paths(r.target, ctx), ps.count == 1, scriptExtensions.contains((ps[0] as NSString).pathExtension.lowercased()),
                   !ctx.ws.owns(ps[0]) { ctx.stray.append(ps[0]) }
                checkTargets([r.target], &ctx, verb: "replaces the contents of", unknown: "writes output into a file whose name is only known when it runs")
            case ">>", ">>|", ">>!":
                if ["/dev/null", "/dev/stdout", "/dev/stderr"].contains(r.target.text) { continue }
                if let ps = paths(r.target, ctx) {
                    let ex = existing(ps, ctx)
                    if !ex.isEmpty { ctx.add(.append, "adds text to the end of the existing file \(names(ex))", ex) }
                } else {
                    ctx.add(.append, "appends output to a file whose name is only known when it runs")
                }
            case "<", "<<<": break
            default: ctx.add(.program, "uses a redirection that cannot be checked (\(r.op))")
            }
        }

        var words = cmd.words
        // Strip assignments and prefix keywords.
        while let first = words.first {
            let t = first.text
            if isAssignment(t) {
                let name = String(t.prefix { $0 != "=" && $0 != "+" && $0 != "[" })
                let value = Word(text: String(t.drop { $0 != "=" }.dropFirst()), dynamic: first.dynamic, glob: first.glob, brace: first.brace)
                if name == "PATH" || name.hasPrefix("DYLD_") || ["ZDOTDIR", "ENV", "BASH_ENV", "IFS"].contains(name) {
                    ctx.add(.program, "changes where programs are looked up (\(name))")
                }
                // OUT="$MAGIC_TMP/x.jpg": later uses of $OUT resolve; anything unclear stays unknown.
                let known = value.brace || t.contains("+=") || t.contains("(") ? nil : substitute(value.text, ctx)
                ctx.loopVars[name] = .some(known)
                ctx.ws.vars[name] = known?.count == 1 ? known![0] : nil
                words.removeFirst(); continue
            }
            if t == "command", let next = words.dropFirst().first?.text, next == "-v" || next == "-V" { return }
            if prefixWords.contains(t) {
                words.removeFirst()
                if ["caffeinate", "stdbuf", "exec", "command", "builtin", "time"].contains(t) {
                    while words.first?.text.hasPrefix("-") == true { words.removeFirst() }
                }
                continue
            }
            if t == "nice" {
                words.removeFirst()
                if words.first?.text == "-n" { words.removeFirst(); if !words.isEmpty { words.removeFirst() } }
                else if words.first?.text.hasPrefix("-") == true { words.removeFirst() }
                continue
            }
            if (t as NSString).lastPathComponent == "env" {
                words.removeFirst()
                var split = false
                while let f = words.first, f.text.hasPrefix("-") || isAssignment(f.text) {
                    if f.text.hasPrefix("-S") || f.text.hasPrefix("--split") { split = true }
                    if f.text == "-u" || f.text == "-P" || f.text == "-C" { words.removeFirst() }
                    if f.text.hasPrefix("PATH=") || f.text.hasPrefix("DYLD_") { ctx.add(.program, "changes where programs are looked up") }
                    if !words.isEmpty { words.removeFirst() }
                }
                if split { ctx.add(.program, "runs a command built from text (env -S)"); return }
                continue
            }
            if t == "timeout" || t == "gtimeout" {
                words.removeFirst()
                while words.first?.text.hasPrefix("-") == true { words.removeFirst() }
                if !words.isEmpty { words.removeFirst() }
                continue
            }
            break
        }
        guard let head = words.first else { return }
        var headPath = head.text
        if head.dynamic || (head.glob && head.text != "[") || head.brace {
            // "$MAGIC_VENV/bin/python" is a known program; anything else is not.
            guard !head.glob, !head.brace, let s = substitute(head.text, ctx), s.count == 1, !s[0].isEmpty else {
                ctx.add(.program, "runs a program whose name is only known when it runs")
                return
            }
            headPath = s[0]
        }
        let headInWorkspace = headPath.contains("/") && ctx.ws.owns(resolve(headPath, ctx.cwd))
        let name = (headPath as NSString).lastPathComponent
        let args = Array(words.dropFirst())
        let argText = args.map(\.text)

        if structural.contains(name) { return }
        // `ls() { rm x; }`: a function that takes over a known name. Its body is checked when it is
        // read, but later calls with that name would be judged as the program.
        if head.text.hasSuffix("(") || argText.first == "()" {
            ctx.add(.program, "defines its own command '\(clean(name))'"); return
        }
        // A program in an unusual place is not the program its name suggests.
        if headPath.contains("/"), !headInWorkspace, !isSystemProgram(resolve(headPath, ctx.cwd)) {
            ctx.add(.program, "runs '\(clean(name))', a program that cannot be checked", subject: name)
            ctx.others.append(name)
            return
        }
        note(args, &ctx)
        ctx.program = name
        if !readOnly.contains(name), !elevated.contains(name) { ctx.others.append(name) }

        switch name {
        case "for", "foreach":
            // for NAME in WORDS… — bind the loop variable to what the words expand to.
            guard args.count >= 1 else { return }
            let varName = args[0].text
            let list = args.dropFirst().first?.text == "in" ? Array(args.dropFirst(2)) : []
            var values: [String]? = []
            for w in list {
                if let ps = paths(w, ctx, asPath: false) { values?.append(contentsOf: ps) } else { values = nil; break }
            }
            ctx.ws.vars[varName] = nil
            ctx.loopVars[varName] = .some(list.isEmpty ? nil : values)
        case "cd", "pushd":
            if let target = args.first(where: { !$0.text.hasPrefix("-") }) {
                if let ps = paths(target, ctx), ps.count == 1 { ctx.cwd = ps[0] }
                else { ctx.add(.program, "changes to a folder only known when it runs, so the files it touches cannot be checked") }
            } else {
                ctx.cwd = NSHomeDirectory()
            }
        case "popd", "test", "[": return
        case "eval":
            ctx.add(.program, "runs a command built from text")
        case "trap":
            if let code = args.first, code.text != "-", !code.text.isEmpty { analyze(code.text, &ctx, depth: depth + 1) }

        case "sudo", "doas", "su", "login":
            ctx.refused = "Administrator rights (\(name)) are never available here. Do the task without them, or say that it cannot be done."
        case "security":
            ctx.refused = "Keys and passwords are never available here."
        case "rm", "rmdir", "unlink", "srm", "shred", "trash", "gio":
            let pos = positional(args)
            let ts = targets(pos, ctx)
            if !pos.isEmpty, let ts, ts.allSatisfy(ctx.ws.owns) { return }   // own scratch files and results
            ctx.add(.delete, "deletes \(describe(pos, ctx, fallback: "files or folders"))", ts)
        case "mv":
            moveCommand(args, &ctx)
        case "cp", "ditto", "install", "rsync", "scp", "gcp", "sftp":
            copyLike(name, args, &ctx)
        case "ln":
            if argText.contains(where: { $0.hasPrefix("-") && ($0.contains("f") || $0.contains("F")) }) {
                ctx.add(.overwrite, "replaces existing links or files", targets(Array(positional(args).suffix(1)), ctx))
            }
            if !argText.contains(where: { $0.hasPrefix("-") && $0.contains("s") }) { ctx.add(.program, "makes a second name for a file (hard link)") }
        case "chmod", "chown", "chgrp", "chflags", "setfacl":
            let pos = Array(positional(args).dropFirst())
            if let ts = targets(pos, ctx), !ts.isEmpty, ts.allSatisfy(ctx.ws.owns) { return }
            ctx.add(.permissions, "changes permissions or ownership of \(describe(pos, ctx, fallback: "files"))", targets(pos, ctx))
        case "xattr", "SetFile", "setlabel":
            if name != "xattr" || argText.contains(where: { $0.hasPrefix("-") && $0.contains(where: { "dcw".contains($0) }) }) {
                ctx.add(.permissions, "changes hidden file attributes", nil)
            }
        case "touch":
            let ex = existing(targets(positional(args), ctx) ?? [], ctx)
            if !ex.isEmpty { ctx.add(.edit, "changes the date of \(names(ex))", ex) }
        case "truncate":
            ctx.add(.edit, "cuts or extends \(describe(positional(args), ctx, fallback: "files"))", targets(positional(args), ctx))
        case "kill", "killall", "pkill":
            ctx.add(.stopPrograms, "stops running programs (\(clean(argText.joined(separator: " "))))", subject: argText.last ?? "")
        case "launchctl", "systemsetup", "networksetup", "scutil", "pmset", "nvram", "csrutil", "spctl",
             "tmutil", "diskutil", "hdiutil", "dd", "mkfs", "newfs_apfs", "newfs_hfs", "fdisk", "gpt", "asr",
             "shutdown", "reboot", "halt", "crontab", "at", "batch", "dscl", "dseditgroup", "sysadminctl", "profiles",
             "softwareupdate", "mas", "tccutil", "lsregister", "pluginkit", "kextload", "kextunload", "installer", "bless", "fdesetup",
             "firmwarepasswd", "systemextensionsctl", "mount", "umount", "automator", "ssh-keygen":
            if name == "tmutil", ["listbackups", "listlocalsnapshots", "latestbackup", "status", "version"].contains(argText.first ?? "") { return }
            if name == "diskutil", ["list", "info"].contains(argText.first ?? "") { return }
            if name == "pmset", argText.first == "-g" { return }
            ctx.add(.system, "changes system settings, disks or installed software (\(name))", subject: name)
        case "defaults":
            if let sub = argText.first, !["read", "read-type", "domains", "find", "help"].contains(sub) {
                ctx.add(.system, "changes app or system settings (defaults \(clean(sub)))", subject: "defaults")
            }
        case "osascript":
            if let i = argText.firstIndex(of: "JavaScript"), i == 1, args.count > 4, isShipped(args[2], ctx) {
                ctx.others.append("pdf-tool")
                if argText[3] != "info" { checkTargets([args[4]], &ctx) }
                return
            }
            if argText.count > 3, argText.count < 6, argText[1] == "JavaScript", isShipped(args[2], ctx), args[2].text.hasSuffix("/pdf-to-docx.js") {
                ctx.others.append("pdf-to-docx")      // picks a free name by itself
                if args.count == 5 { checkTargets([args[4]], &ctx) }
                return
            }
            ctx.add(.automation, "controls other apps through AppleScript", subject: "AppleScript")
        case "shortcuts":
            if argText.first != "list" { ctx.add(.automation, "runs a shortcut", subject: "Shortcuts") }
        case "open":
            ctx.add(.automation, "opens a file, a web page or an app", subject: clean(argText.last ?? ""))
        case "brew":
            let sub = argText.first { !$0.hasPrefix("-") } ?? ""
            let safe: Set<String> = ["list", "ls", "info", "--prefix", "config", "deps", "uses", "desc", "leaves", "commands", "help", ""]
            if !safe.contains(sub) {
                let what = args.drop { $0.text != sub }.dropFirst().map(\.text).filter { !$0.hasPrefix("-") }.joined(separator: ", ")
                ctx.add(.install, "installs, updates or removes software with Homebrew (brew \(clean(sub)) \(clean(what)))", subject: what)
            }
        case "pip", "pip3", "pipx", "gem", "cargo", "port", "conda", "mamba", "go", "npm", "pnpm", "yarn", "bun", "npx", "uv", "uvx",
             "bunx", "poetry", "easy_install", "fink", "nix", "nix-env":
            packageManager(name, args, &ctx, own: headInWorkspace)
        case "git":
            let sub = argText.first { !$0.hasPrefix("-") } ?? ""
            let reading: Set<String> = ["status", "log", "diff", "show", "rev-parse", "ls-files", "describe", "blame", "shortlog", ""]
            if argText.contains(where: { $0 == "-c" || $0.hasPrefix("--exec-path") || $0.hasPrefix("--output") }) { ctx.add(.program, "runs git with its own settings") }
            if ["clone", "fetch", "pull", "push", "ls-remote", "submodule"].contains(sub) { ctx.add(.internet, "exchanges data with a git server (git \(sub))") }
            if !reading.contains(sub), sub != "ls-remote" { ctx.add(.edit, "changes a git repository (git \(clean(sub)))", [ctx.cwd]) }

        case "sed", "gsed":
            sedCommand(args, &ctx)
        case "perl" where inPlace(argText), "ruby" where inPlace(argText):
            ctx.add(.edit, "edits files in place with \(name)", targets(Array(positional(args).dropFirst()), ctx))
        case "awk", "gawk", "mawk", "nawk":
            if argText.contains("inplace") { ctx.add(.edit, "edits files in place with awk") }
            let code = argText.joined(separator: "\n")
            if argText.contains(where: { $0 == "-f" || $0.hasPrefix("--file") }) { ctx.add(.program, "runs an awk script that cannot be checked") }
            if code.range(of: #"system\s*\(|\|\s*&?\s*(getline|"|[a-z])|getline\s*<"#, options: .regularExpression) != nil {
                ctx.add(.program, "runs an awk script that starts other programs or reads other files")
            }
            if code.range(of: #"(print|printf)[^;}\n]*>"#, options: .regularExpression) != nil {
                ctx.add(.program, "runs an awk script that writes files")
            }
        case "tee", "sponge":
            let pos = positional(args)
            if argText.contains(where: { $0 == "-a" || $0 == "--append" }) {
                let ex = existing(targets(pos, ctx) ?? [], ctx)
                if !ex.isEmpty { ctx.add(.append, "adds text to the end of the existing file \(names(ex))", ex) }
                if targets(pos, ctx) == nil { ctx.add(.append, "appends to a file whose name is only known when it runs") }
            } else {
                checkTargets(pos, &ctx, verb: "replaces the contents of", unknown: "writes into a file whose name is only known when it runs")
            }
        case "find", "gfind":
            findCommand(args, &ctx, depth: depth)
        case "fd":
            if argText.contains(where: { ["-x", "-X", "--exec", "--exec-batch"].contains($0) }) { ctx.add(.program, "runs a program on every file it finds") }
        case "xargs", "parallel":
            var rest = args[...]
            while let f = rest.first, f.text.hasPrefix("-") {
                rest = rest.dropFirst()
                if ["-I", "-n", "-P", "-L", "-s", "-E", "-d", "-J", "-R", "-S", "-j", "-a"].contains(f.text), !rest.isEmpty { rest = rest.dropFirst() }
            }
            if rest.isEmpty { return }
            // The arguments come from the input, so treat them as unknown.
            var sub = Context(cwd: ctx.cwd, ws: ctx.ws)
            analyzeCommand(Command(words: Array(rest) + [Word(text: "$XARGS_INPUT", dynamic: true)]), &sub, depth: depth + 1)
            ctx.absorb(sub)
        case "sh", "bash", "zsh", "dash", "ksh", "fish", "csh", "tcsh":
            if let ci = argText.firstIndex(where: { $0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("c") }) {
                guard ci + 1 < args.count, !args[ci + 1].dynamic || args[ci + 1].text.contains(" ") else {
                    ctx.add(.program, "runs a shell command whose text is only known when it runs"); return
                }
                if name == "fish" || name.hasSuffix("csh") { ctx.add(.program, "runs a command in another shell (\(name))") }
                analyze(args[ci + 1].text, &ctx, depth: depth + 1)
            } else if let script = positional(args).first {
                if isShipped(script, ctx) { return }   // a bundled skill script, unmodified
                scriptFile(script, &ctx, depth: depth)
            } else if !cmd.heredoc.isEmpty {
                analyze(cmd.heredoc, &ctx, depth: depth + 1)
            } else {
                ctx.add(.program, "runs shell commands it reads from input")
            }
        case "source", ".":
            if let script = positional(args).first { scriptFile(script, &ctx, depth: depth) }
        case "python", "python3", "node", "ruby", "php", "swift", "deno", "Rscript", "lua", "julia", "perl", "tclsh", "expect", "osacompile":
            if name == "osacompile" { ctx.add(.program, "builds a script"); return }
            if let script = args.first(where: { !$0.text.hasPrefix("-") }), isShipped(script, ctx) { return }
            scanInterpreter(name, args, cmd.heredoc, &ctx, ownEnvironment: headInWorkspace)

        // Tools that write new files: a question only when they would replace one.
        case "ffmpeg":
            ffmpeg(args, &ctx)
        case "sips":
            sips(args, &ctx)
        case "magick", "convert", "gm", "composite", "montage":
            var a = args
            if name == "magick" || name == "gm", a.first?.text == "mogrify" { mogrify(Array(a.dropFirst()), &ctx); return }
            if ["magick", "gm"].contains(name), let f = a.first?.text {
                if ["identify", "compare"].contains(f) { return }
                if ["convert", "composite", "montage"].contains(f) { a = Array(a.dropFirst()) }
                if f == "-script" { ctx.add(.program, "runs an image script that cannot be checked"); return }
            }
            if argText.contains("-write") { checkTargets([optionValue(args, ["-write"])].compactMap { $0 }, &ctx) }
            if let last = positional(a).last { checkTargets([last], &ctx) }
        case "mogrify":
            mogrify(args, &ctx)
        case "cwebp", "dwebp", "gif2webp", "img2webp", "heif-enc", "img2pdf", "rsvg-convert", "pandoc", "HandBrakeCLI",
             "say", "inkscape", "mutool", "wkhtmltopdf", "jpegtran", "djpeg", "cjpeg", "avifdec", "pdfseparate", "soffice", "libreoffice":
            if name == "pandoc", argText.contains(where: { $0.hasPrefix("http") || $0.hasPrefix("--filter") || $0.hasPrefix("--lua-filter") || $0 == "-F" || $0 == "-L" }) {
                ctx.add(.program, "converts with an add-on or from the internet")
            }
            if name == "soffice" || name == "libreoffice" {
                ctx.add(.program, "converts with LibreOffice, which may replace files with the same name", subject: "LibreOffice"); return
            }
            if let o = optionValue(args, ["-o", "--output", "-output", "--o", "-outfile", "--export-filename"]) {
                checkTargets([o], &ctx)
            } else if ["heif-enc", "cwebp", "dwebp", "say", "img2pdf", "rsvg-convert", "pandoc", "inkscape"].contains(name) {
                if name == "heif-enc" || name == "inkscape" { ctx.add(.program, "writes a file whose name it picks itself", subject: name) }
            } else if let last = positional(args).last, positional(args).count >= 2 {
                checkTargets([last], &ctx)
            }
        case "avifenc", "heif-convert", "afconvert", "lame", "sox", "vips", "vipsthumbnail", "pdfunite", "qpdf",
             "pdftotext", "pdftohtml", "ffmpeg-normalize", "opusenc", "oggenc", "faac", "tiffutil", "iconutil", "pdfcrop":
            if name == "qpdf", argText.contains("--replace-input") {
                ctx.add(.edit, "rewrites the original PDF in place", targets(positional(args), ctx)); return
            }
            if let o = optionValue(args, ["-o", "--output", "-out"]) { checkTargets([o], &ctx); return }
            let pos = positional(args)
            if pos.count >= 2 { checkTargets([pos.last!], &ctx) }
            else if name == "pdftotext" || name == "afconvert" || name == "lame" {
                ctx.add(.program, "writes a file whose name it picks itself", subject: name)
            }
        case "gs", "ghostscript":
            if let o = optionValue(args, ["-o"]) { checkTargets([o], &ctx) }
            for a in args where a.text.hasPrefix("-sOutputFile=") {
                var w = a; w.text = String(a.text.dropFirst("-sOutputFile=".count)); checkTargets([w], &ctx)
            }
            if argText.contains("-dNOSAFER") { ctx.add(.program, "runs Ghostscript without its safe mode") }
        case "textutil":
            if let o = optionValue(args, ["-output"]) { checkTargets([o], &ctx) }
            else if argText.contains("-stdout") || argText.contains("-info") { return }
            else if let fmt = optionValue(args, ["-convert"])?.text {
                for w in positional(args) where w.text != fmt {
                    guard let ps = paths(w, ctx) else { ctx.add(.overwrite, "converts documents and may replace files with the same name"); break }
                    let ex = existing(ps.map { (($0 as NSString).deletingPathExtension as NSString).appendingPathExtension(fmt) ?? $0 }, ctx)
                    if !ex.isEmpty { ctx.add(.overwrite, "replaces the existing file \(names(ex))", ex) }
                }
            }
        case "exiftool":
            if argText.contains(where: { ($0.hasPrefix("-") && $0.contains("=")) || $0.lowercased().hasPrefix("-tagsfromfile") || $0.contains("_original") }) {
                if let o = optionValue(args, ["-o"]) { checkTargets([o], &ctx) }
                else {
                    let files = positional(args)
                    ctx.add(.edit, "changes the metadata of \(describe(files, ctx, fallback: "files")) in place", targets(files, ctx))
                }
            }
            if argText.contains(where: { $0 == "-w" || $0 == "-W" || $0.hasPrefix("-w") || $0 == "-@" || $0 == "-config" || $0 == "-if" }) { ctx.add(.program, "writes files whose names it picks itself", subject: name) }
        case "jpegoptim", "optipng", "oxipng", "pngcrush", "advpng", "zopflipng", "gifsicle", "svgo", "pngout", "ect":
            if ["gifsicle", "svgo"].contains(name), let o = optionValue(args, ["-o", "--output"]), !argText.contains("-b"), !argText.contains("--batch") {
                checkTargets([o], &ctx)
            } else {
                ctx.add(.edit, "recompresses \(describe(positional(args), ctx, fallback: "images")) in place, replacing the originals", targets(positional(args), ctx))
            }
        case "pngquant":
            if let o = optionValue(args, ["-o", "--output"]) { checkTargets([o], &ctx) }
            else if argText.contains("-f") || argText.contains("--force") || argText.contains(where: { $0.hasPrefix("--ext") }) {
                ctx.add(.overwrite, "may replace existing PNG files")
            }
        case "flac":
            if argText.contains("-f") || argText.contains("--force") { ctx.add(.overwrite, "may replace existing audio files") }
            if argText.contains("--delete-input-file") { ctx.add(.delete, "deletes the original sound files", targets(positional(args), ctx)) }
        case "curl", "wget", "yt-dlp", "youtube-dl", "http", "https", "aria2c", "ssh", "ftp", "nc", "ncat", "telnet", "socat", "rclone",
             "ping", "host", "dig", "nslookup", "whois", "networkQuality", "traceroute":
            internet(name, args, &ctx)
        case "zip", "7z", "7zz", "rar", "7za":
            archive(name, args, &ctx)
        case "gzip", "gunzip", "bzip2", "bunzip2", "xz", "unxz", "zstd", "unzstd", "compress", "uncompress", "lz4", "brotli", "pigz":
            if argText.contains(where: { $0.hasPrefix("-") && !$0.hasPrefix("--") && ($0.contains("c") || $0.contains("k") || $0.contains("l") || $0.contains("t")) })
                || argText.contains("--stdout") || argText.contains("--keep") || positional(args).isEmpty { return }
            if ["zstd", "unzstd", "lz4", "brotli"].contains(name), !argText.contains("--rm") { return }
            ctx.add(.delete, "packs or unpacks \(describe(positional(args), ctx, fallback: "files")) and removes the original", targets(positional(args), ctx))
        case "unzip":
            if argText.contains(where: { $0.hasPrefix("-") && $0.contains("o") }) { ctx.add(.overwrite, "unpacks an archive and replaces files with the same names") }
        case "tar", "bsdtar", "gtar":
            tar(args, &ctx)
        case "split", "csplit", "gsplit", "pdftoppm", "pdftocairo", "pdfimages":
            let pos = positional(args)
            if pos.count >= 2, let ps = paths(pos.last!, ctx), let p = ps.first {
                let dir = (p as NSString).deletingLastPathComponent
                let prefix = (p as NSString).lastPathComponent
                let ex = existing(Paths.entries(dir).filter { $0.hasPrefix(prefix) }.map { (dir as NSString).appendingPathComponent($0) }, ctx)
                if !ex.isEmpty { ctx.add(.overwrite, "may replace existing files starting with \(clean(prefix))", ex) }
            } else {
                ctx.add(.overwrite, "writes files whose names are only known when it runs")
            }
        case "avconvert":
            if let o = optionValue(args, ["-o", "--output", "-output"]) { checkTargets([o], &ctx) }

        // Reading tools with a way to write.
        case "sort", "gsort":
            if let o = optionValue(args, ["-o", "--output"]) { checkTargets([o], &ctx) }
            else if let a = args.first(where: { $0.text.hasPrefix("-o") }) { var w = a; w.text = String(a.text.dropFirst(2)); checkTargets([w], &ctx) }
        case "uniq", "xxd":
            let pos = positional(args)
            if pos.count >= 2 { checkTargets([pos.last!], &ctx) }
        case "base64":
            if let o = optionValue(args, ["-o", "--output"]) { checkTargets([o], &ctx) }
        case "iconv":
            if let o = optionValue(args, ["-o", "--output"]) { checkTargets([o], &ctx) }
        case "plutil":
            if argText.contains(where: { ["-convert", "-replace", "-insert", "-remove", "-create"].contains($0) }) {
                if let o = optionValue(args, ["-o"]) { checkTargets([o], &ctx) }
                else { let f = Array(positional(args).suffix(1)); ctx.add(.edit, "rewrites \(describe(f, ctx, fallback: "a settings file")) in place", targets(f, ctx)) }
            }
        case "screencapture", "qlmanage", "afplay", "pbcopy", "pbpaste", "ffplay":
            ctx.add(.automation, "uses the screen, the clipboard or the sound (\(name))", subject: name)
        case "mkdir":
            return
        case "yq":
            if argText.contains(where: { $0.hasPrefix("-i") || $0 == "--inplace" }) { ctx.add(.edit, "edits files in place with yq", targets(positional(args), ctx)) }
        default:
            if readOnly.contains(name) { return }
            ctx.add(.program, "runs '\(clean(name))', a program that cannot be checked", subject: name)
        }
    }

    /// Commands that only read, print or measure.
    private static let readOnly: Set<String> = Set([
        "ls", "cat", "head", "tail", "wc", "file", "stat", "du", "df", "which", "whereis", "whence", "where", "type",
        "echo", "printf", "print", "pwd", "date", "cal", "sw_vers", "uname", "sysctl", "system_profiler", "mdls", "mdfind",
        "ffprobe", "mediainfo", "identify", "grep", "egrep", "fgrep", "rg", "ag", "cut", "tr",
        "paste", "column", "jq", "basename", "dirname", "realpath", "readlink", "sleep", "seq", "printenv",
        "id", "whoami", "hostname", "locale", "bc", "expr", "md5", "shasum", "md5sum", "sha256sum", "cksum",
        "diff", "cmp", "comm", "hexdump", "od", "strings", "otool", "lipo", "ps",
        "uptime", "vm_stat", "pgrep", "lsof", "nproc", "getconf", "tput", "clear", "afinfo",
        "nl", "fold", "fmt", "rev", "tac", "numfmt", "zipinfo", "pdfinfo", "pdffonts",
        "ioreg", "tree", "uuidgen", "jot", "hash", "rehash", "history", "dirs", "arch", "machine",
        "heif-info", "avifinfo", "units", "test", "[", "cd", "pushd", "popd", "for", "foreach", "webpinfo",
    ])

    /// Programs a yes takes out of the sandbox (see `Access`).
    private static let elevated: Set<String> = ["osascript", "shortcuts", "open", "screencapture", "qlmanage", "afplay", "pbcopy", "pbpaste", "ffplay"]

    private static func isSystemProgram(_ p: String) -> Bool {
        ["/bin/", "/sbin/", "/usr/bin/", "/usr/sbin/", "/usr/libexec/", "/opt/homebrew/", "/usr/local/bin/", "/usr/local/opt/", "/opt/local/bin/"]
            .contains { p.hasPrefix($0) } && !p.contains("/../")
    }

    // MARK: - Per-tool checks

    private static func inPlace(_ t: [String]) -> Bool {
        t.contains { $0.range(of: #"^-[a-hj-zA-Z0-9]*i"#, options: .regularExpression) != nil }
    }

    private static func moveCommand(_ args: [Word], _ ctx: inout Context) {
        let pos = positional(args)
        let into = optionValue(args, ["-t", "--target-directory"])
        guard pos.count >= 2, into == nil else { ctx.add(.move, "moves or renames files"); return }
        let dest = pos.last!
        if let srcs = targets(Array(pos.dropLast()), ctx), let d = paths(dest, ctx), d.count == 1 {
            let destIsDir = Paths.kind(d[0]) == .folder
            let finals = srcs.map { destIsDir ? (d[0] as NSString).appendingPathComponent(($0 as NSString).lastPathComponent) : d[0] }
            // `mv a.jpg a.jpg` (or into the folder it is already in) changes nothing.
            if zip(srcs, finals).allSatisfy({ $0 == $1 }) { return }
            let replaced = existing(finals, ctx)
            if !srcs.allSatisfy(ctx.ws.owns) {
                ctx.add(.move, "moves or renames \(names(srcs)) to \(names(d))", srcs + finals)
            }
            if !replaced.isEmpty { ctx.add(.overwrite, "replaces the existing file \(names(replaced))", replaced) }
            return
        }
        ctx.add(.move, "moves or renames \(describe(Array(pos.dropLast()), ctx, fallback: "files")) to \(describe([dest], ctx, fallback: "a new place"))")
    }

    private static func packageManager(_ name: String, _ args: [Word], _ ctx: inout Context, own: Bool) {
        let t = args.map(\.text)
        let sub = t.first { !$0.hasPrefix("-") } ?? ""
        if name == "pip" || name == "pip3" {
            if ["show", "list", "freeze", "check", "--version", ""].contains(sub) { return }
            if t.contains("--break-system-packages") {
                ctx.add(.install, "installs Python packages into the Mac's shared Python, which can break other programs that use it"); return
            }
            if own, sub == "install" {
                // Packages for the app's own Python environment: installed by the app itself, contained.
                let options: Set<String> = ["-q", "-qq", "--quiet", "-U", "--upgrade", "--no-input", "--disable-pip-version-check", "--no-cache-dir", "--prefer-binary"]
                let rest = args.drop { $0.text != "install" }.dropFirst()
                let bad = rest.first { $0.dynamic || $0.glob || $0.brace || ($0.text.hasPrefix("-") ? !options.contains($0.text) : !isPackageName($0.text)) }
                if bad == nil { ctx.packages += rest.map(\.text).filter { !$0.hasPrefix("-") }; return }
            }
            ctx.add(.install, "installs or removes Python packages (\(clean(t.joined(separator: " "))))", subject: t.filter { !$0.hasPrefix("-") }.dropFirst().joined(separator: ", "))
            return
        }
        if ["--version", "version", "list", "ls", "env", ""].contains(sub), !["npx", "uvx", "bunx"].contains(name) { return }
        ctx.add(.install, "installs or runs downloaded software (\(name) \(clean(sub)))", subject: name)
    }

    static func isPackageName(_ s: String) -> Bool {
        s.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]*(\[[A-Za-z0-9,_-]+\])?((==|>=|<=|~=|<|>)[A-Za-z0-9.*]+)?$"#, options: .regularExpression) != nil
            && !["whl", "zip", "gz", "tar"].contains((s as NSString).pathExtension.lowercased())
    }

    private static func internet(_ name: String, _ args: [Word], _ ctx: inout Context) {
        let t = args.map(\.text)
        if t.contains("--version") || t.contains("--help") { return }
        let address = t.first { $0.contains("://") } ?? positional(args).first?.text ?? ""
        let place = URL(string: address)?.host ?? String(address.prefix(80))
        ctx.add(.internet, "connects to the internet (\(name) \(clean(place)))", [], subject: place)
        if name == "curl" {
            if let o = optionValue(args, ["-o", "--output"]) { checkTargets([o], &ctx) }
            else if t.contains(where: { $0 == "--remote-name" || $0 == "--remote-name-all" || ($0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("O")) }) {
                let file = (URL(string: address)?.lastPathComponent).map { resolve($0, ctx.cwd) }
                let ex = existing([file].compactMap { $0 }, ctx)
                if !ex.isEmpty { ctx.add(.overwrite, "replaces the existing file \(names(ex))", ex) }
            }
        }
        if name == "wget", let o = optionValue(args, ["-O", "--output-document"]) { checkTargets([o], &ctx) }
        if t.contains("--force-overwrites") { ctx.add(.overwrite, "may replace existing downloaded files") }
        if t.contains(where: { $0.hasPrefix("--exec") }) { ctx.add(.program, "runs a program after the download") }
    }

    private static func archive(_ name: String, _ args: [Word], _ ctx: inout Context) {
        let t = args.map(\.text), pos = positional(args)
        if name == "zip" {
            if t.contains(where: { $0 == "-TT" || $0.hasPrefix("--unzip-command") }) { ctx.add(.program, "runs a program from the packing command") }
            if t.contains(where: { $0 == "--move" || ($0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("m")) }) {
                ctx.add(.delete, "deletes files after packing them into an archive", targets(Array(pos.dropFirst()), ctx))
            }
            guard let a = pos.first else { return }
            guard let ps = paths(a, ctx) else { ctx.add(.overwrite, "packs into an archive whose name is only known when it runs"); return }
            // zip adds ".zip" when the name has no extension.
            let ex = existing(ps + ps.filter { ($0 as NSString).pathExtension.isEmpty }.map { $0 + ".zip" }, ctx)
            if !ex.isEmpty { ctx.add(.edit, "changes the existing archive \(names(ex))", ex) }
            return
        }
        let sub = pos.first?.text ?? ""
        if ["l", "t", "i", "lb", "v"].contains(sub) { return }
        if ["x", "e"].contains(sub) {
            if !t.contains("-aos") { ctx.add(.overwrite, "unpacks an archive and may replace files with the same names") }
            return
        }
        if t.contains("-sdel") { ctx.add(.delete, "deletes files after packing them") }
        guard sub == "a", let a = pos.dropFirst().first, let ps = paths(a, ctx) else {
            ctx.add(.edit, "changes an archive"); return
        }
        let ex = existing(ps, ctx)
        if !ex.isEmpty { ctx.add(.edit, "changes the existing archive \(names(ex))", ex) }
    }

    private static func tar(_ args: [Word], _ ctx: inout Context) {
        let t = args.map(\.text)
        let bundle = t.first.map { $0.hasPrefix("--") ? "" : ($0.hasPrefix("-") ? String($0.dropFirst()) : $0) } ?? ""
        func mode(_ c: Character, _ long: String) -> Bool { t.contains("-\(c)") || t.contains(long) || bundle.contains(c) }
        if t.contains(where: { $0.contains("checkpoint-action") || $0.hasPrefix("--to-command") || $0.hasPrefix("--use-compress-program") || $0 == "-I" }) {
            ctx.add(.program, "runs a program from the packing command")
        }
        if mode("x", "--extract") {
            if !t.contains("-k"), !t.contains("--keep-old-files"), !bundle.contains("k") {
                ctx.add(.overwrite, "unpacks an archive and may replace files with the same names")
            }
            return
        }
        if mode("t", "--list") { return }
        if t.contains("--remove-files") { ctx.add(.delete, "deletes files after packing them") }
        if let f = optionValue(args, ["-f", "--file"]) ?? (bundle.contains("f") && args.count > 1 ? args[1] : nil) {
            if mode("r", "--append") || mode("u", "--update") {
                ctx.add(.edit, "changes the archive \(describe([f], ctx, fallback: "archive"))", targets([f], ctx))
            } else { checkTargets([f], &ctx) }
        } else { ctx.add(.program, "packs files in a way that cannot be checked") }
    }

    private static func sedCommand(_ args: [Word], _ ctx: inout Context) {
        let t = args.map(\.text)
        if t.contains(where: { $0.hasPrefix("--in-place") || ($0.hasPrefix("-") && !$0.hasPrefix("--") && $0.dropFirst().prefix { $0.isLetter }.contains { $0 == "i" || $0 == "I" }) }) {
            let files = Array(positional(args).dropFirst(t.contains("-e") || t.contains("-f") ? 0 : 1)).filter { !$0.text.isEmpty }
            let ts = targets(files, ctx).map { $0.filter { Paths.kind($0) != nil } }
            ctx.add(.edit, "edits \(ts.map { $0.isEmpty ? "files" : names($0) } ?? "files chosen when it runs") in place", ts?.isEmpty == true ? nil : ts)
        }
        if t.contains("-f") { ctx.add(.program, "runs a sed script that cannot be checked") }
        // `w file` writes a file, `e` runs a program.
        if t.contains(where: { $0.range(of: #"(^|[;{}\n0-9$/|,!\s])[we]\s+\S|/[gpiIM0-9]*[we](\s|$)|[|#,:@][gpiIM0-9]*w\s"#, options: .regularExpression) != nil && !$0.hasPrefix("/") && !$0.hasPrefix("-") && Paths.kind(resolve($0, ctx.cwd)) == nil }) {
            ctx.add(.program, "runs a sed script that writes files or starts programs")
        }
    }

    private static func ffmpeg(_ args: [Word], _ ctx: inout Context) {
        let noValue: Set<String> = ["-y", "-n", "-an", "-vn", "-sn", "-dn", "-shortest", "-hide_banner", "-nostdin",
                                    "-stats", "-nostats", "-copyts", "-re", "-accurate_seek", "-noaccurate_seek",
                                    "-benchmark", "-autorotate", "-noautorotate", "-xerror", "-ignore_unknown",
                                    "-copy_unknown", "-start_at_zero", "-dump", "-hex", "-report", "-version", "-encoders",
                                    "-decoders", "-formats", "-codecs", "-filters", "-hwaccels", "-bitexact", "-protocols"]
        let overwrite = args.contains { $0.text == "-y" }
        var outputs: [Word] = []
        var i = 0
        while i < args.count {
            let t = args[i].text
            if t.hasPrefix("-"), t.count > 1 {
                if t == "-i", i + 1 < args.count, args[i + 1].text.range(of: #"^(https?|rtmp|rtsp|ftp|tcp|udp|srt)://"#, options: .regularExpression) != nil {
                    ctx.add(.internet, "reads a video from the internet", [], subject: URL(string: args[i + 1].text)?.host ?? "")
                }
                if ["-passlogfile", "-vstats_file", "-progress", "-dump_attachment"].contains(t), i + 1 < args.count, t != "-passlogfile" { checkTargets([args[i + 1]], &ctx) }
                i += noValue.contains(t) ? 1 : 2
                continue
            }
            outputs.append(args[i]); i += 1
        }
        for o in outputs {
            if o.text.range(of: #"^(https?|rtmp|rtsp|ftp|tcp|udp|srt|icecast)s?://"#, options: .regularExpression) != nil {
                ctx.add(.internet, "sends a video over the internet", [], subject: URL(string: o.text)?.host ?? ""); continue
            }
            if o.text.range(of: #"%0?\d*d"#, options: .regularExpression) != nil {
                // Numbered pieces (segment muxer, image sequences): ffmpeg never asks before
                // replacing those, -y or not.
                var w = o; w.glob = true
                w.text = o.text.replacingOccurrences(of: #"%0?\d*d"#, with: "*", options: .regularExpression)
                if let ps = paths(w, ctx) {
                    let ex = existing(ps, ctx)
                    if !ex.isEmpty { ctx.add(.overwrite, "replaces existing numbered files such as \(names(ex))", ex) }
                } else {
                    ctx.add(.overwrite, "writes numbered files whose names are only known when it runs (they may replace existing ones)")
                }
                continue
            }
            if o.text.hasPrefix("pipe:") || o.text == "-" || o.text == "/dev/null" { continue }
            // Without -y ffmpeg refuses to replace a file (it cannot ask: no input is connected).
            if overwrite { checkTargets([o], &ctx) }
        }
    }

    private static func sips(_ args: [Word], _ ctx: inout Context) {
        let queryOnly: Set<String> = ["-g", "--getProperty", "-x", "--extractProfile", "-X", "--extractTag",
                                      "-v", "--verify", "-h", "--help", "-H", "--helpProperties", "--debug", "-1", "--oneLine"]
        let one: Set<String> = ["-g", "--getProperty", "-d", "--deleteProperty", "-r", "--rotate", "-f", "--flip", "--padColor",
                                "--resampleWidth", "--resampleHeight", "-Z", "--resampleHeightWidthMax",
                                "-e", "--embedProfile", "-E", "--embedProfileIfNone", "-m", "--matchTo",
                                "-x", "--extractProfile", "-o", "--out", "-j", "--js", "--deleteTag"]
        let two: Set<String> = ["-s", "--setProperty", "-c", "--cropToHeightWidth", "-p", "--padToHeightWidth", "-z",
                                "--resampleHeightWidth", "-X", "--extractTag", "--cropOffset", "-M", "--matchToWithIntent", "--loadTag"]
        var inputs: [Word] = []
        var out: Word?
        var modifies = false
        var i = 0
        while i < args.count {
            let t = args[i].text
            if t.hasPrefix("-") {
                if !queryOnly.contains(t) { modifies = true }
                if t == "-o" || t == "--out" { out = i + 1 < args.count ? args[i + 1] : nil }
                if t == "-x" || t == "--extractProfile", i + 1 < args.count { checkTargets([args[i + 1]], &ctx) }
                if t == "-j" || t == "--js" { ctx.add(.program, "runs an image script that cannot be checked") }
                i += 1 + (one.contains(t) ? 1 : two.contains(t) ? 2 : 0)
                continue
            }
            inputs.append(args[i]); i += 1
        }
        guard modifies else { return }
        guard let out else {
            ctx.add(.edit, "changes \(describe(inputs, ctx, fallback: "the images")) in place, replacing the originals", targets(inputs, ctx))
            return
        }
        guard let outs = paths(out, ctx) else {
            ctx.add(.overwrite, "writes images whose names are only known when it runs (they may replace existing ones)")
            return
        }
        if outs.count == 1, Paths.kind(outs[0]) == .folder {
            // --out folder: each image keeps its name inside that folder.
            guard let ins = targets(inputs, ctx) else {
                ctx.add(.overwrite, "writes images into \(names(outs)) and may replace files with the same names"); return
            }
            let ex = existing(ins.map { (outs[0] as NSString).appendingPathComponent(($0 as NSString).lastPathComponent) }, ctx)
            if !ex.isEmpty { ctx.add(.overwrite, "replaces the existing images \(names(ex))", ex) }
            return
        }
        let ex = existing(outs, ctx)
        if !ex.isEmpty { ctx.add(.overwrite, "replaces the existing image \(names(ex))", ex) }
    }

    private static func mogrify(_ args: [Word], _ ctx: inout Context) {
        let pos = positional(args)
        guard let dir = optionValue(args, ["-path"]) else {
            ctx.add(.edit, "changes \(describe(pos.filter { $0.glob || $0.text.contains(".") }, ctx, fallback: "images")) in place, replacing the originals",
                    targets(pos.filter { $0.glob || $0.text.contains(".") }, ctx))
            return
        }
        guard let folder = paths(dir, ctx)?.first, let ins = targets(pos.filter { $0.text != dir.text }, ctx) else {
            ctx.add(.overwrite, "writes images into a folder and may replace files with the same names"); return
        }
        let ex = existing(ins.map { (folder as NSString).appendingPathComponent(($0 as NSString).lastPathComponent) }, ctx)
        if !ex.isEmpty { ctx.add(.overwrite, "replaces the existing images \(names(ex))", ex) }
    }

    private static func copyLike(_ name: String, _ args: [Word], _ ctx: inout Context) {
        let t = args.map(\.text)
        if name == "rsync", t.contains(where: { $0.hasPrefix("--delete") || $0.hasPrefix("--remove-source") }) {
            ctx.add(.delete, "deletes files while syncing folders")
        }
        if name == "scp" || name == "sftp" || (name == "rsync" && t.contains(where: { $0.contains(":") || $0 == "-e" || $0.hasPrefix("--rsh") })) {
            ctx.add(.internet, "copies files to or from another computer", [], subject: t.first { $0.contains(":") } ?? "")
        }
        if name == "cp", t.contains(where: { $0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("n") }) { return }
        if optionValue(args, ["-t", "--target-directory"]) != nil { ctx.add(.overwrite, "copies files and may replace files with the same names"); return }
        let pos = positional(args)
        guard pos.count >= 2, let dest = pos.last else { return }
        guard let d = paths(dest, ctx) else {
            ctx.add(.overwrite, "copies to a place only known when it runs (it may replace existing files)"); return
        }
        var hit: [String] = []
        if d.count == 1, Paths.kind(d[0]) == .folder {
            guard let srcs = targets(Array(pos.dropLast()), ctx) else {
                ctx.add(.overwrite, "copies into \(names(d)) and may replace files with the same names"); return
            }
            // `ditto a b` and `rsync a/ b` and `cp -R a/ b` merge the contents of a into b.
            let merges = name == "ditto" || pos.dropLast().contains { $0.text.hasSuffix("/") }
            for s in srcs {
                if merges, Paths.kind(s) == .folder {
                    hit += Paths.entries(s).map { (d[0] as NSString).appendingPathComponent($0) }
                } else {
                    hit.append((d[0] as NSString).appendingPathComponent((s as NSString).lastPathComponent))
                }
            }
        } else { hit = d }
        let ex = existing(hit, ctx)
        if !ex.isEmpty { ctx.add(.overwrite, "replaces the existing \(names(ex))", ex) }
    }

    private static func findCommand(_ args: [Word], _ ctx: inout Context, depth: Int) {
        let t = args.map(\.text)
        if t.contains("-delete") { ctx.add(.delete, "deletes the files it finds") }
        var i = 0
        while i < args.count {
            if ["-exec", "-execdir", "-ok", "-okdir"].contains(t[i]) {
                var j = i + 1
                var inner: [Word] = []
                while j < args.count, t[j] != ";", t[j] != "+", t[j] != "\\;" {
                    var w = args[j]
                    if w.text.contains("{}") { w.text = w.text.replacingOccurrences(of: "{}", with: "$FOUND"); w.dynamic = true }
                    inner.append(w); j += 1
                }
                if !inner.isEmpty {
                    var sub = Context(cwd: ctx.cwd, ws: ctx.ws)
                    analyzeCommand(Command(words: inner), &sub, depth: depth + 1)
                    ctx.absorb(sub, prefix: "for each file found: ")
                }
                i = j + 1
                continue
            }
            if ["-fprint", "-fprint0", "-fprintf", "-fls"].contains(t[i]), i + 1 < args.count { checkTargets([args[i + 1]], &ctx) }
            i += 1
        }
    }

    private static func isShipped(_ w: Word, _ ctx: Context) -> Bool {
        guard let ps = paths(w, ctx), ps.count == 1, let text = ctx.ws.trustedScripts[ps[0]] else { return false }
        return (try? String(contentsOfFile: ps[0], encoding: .utf8)) == text
    }

    private static func scriptFile(_ w: Word, _ ctx: inout Context, depth: Int) {
        guard let ps = paths(w, ctx), let p = ps.first,
              let body = ctx.pending[p] ?? (try? String(contentsOfFile: p, encoding: .utf8)), body.count < 200_000 else {
            ctx.add(.program, "runs a script that cannot be read in advance"); return
        }
        // Positional parameters ($1 …) stay unknown, so what they name is asked about.
        analyze(body, &ctx, depth: depth + 1)
    }

    /// Inline scripts (python -c, node -e, heredocs) and script files: look for calls that delete,
    /// move, rename, start other programs or use the network.
    private static func scanInterpreter(_ name: String, _ args: [Word], _ heredoc: String, _ ctx: inout Context, ownEnvironment: Bool) {
        let t = args.map(\.text)
        var code = heredoc
        let inline = t.firstIndex { $0 == "-c" || $0 == "-e" || $0 == "--eval" || $0 == "-p" || $0 == "-E" || $0 == "-r"
            || (name == "perl" && $0.range(of: #"^-[a-zA-Z]*[eE]$"#, options: .regularExpression) != nil) }
        if t == ["--version"] || t == ["-V"] || t == ["-v"] { return }
        if let ci = inline, ci + 1 < args.count {
            if args[ci + 1].dynamic { ctx.add(.program, "runs \(name) code that is only known when it runs") }
            code += "\n" + t[ci + 1]
        } else if name.hasPrefix("python"), let mi = t.firstIndex(of: "-m"), mi + 1 < t.count {
            let module = t[mi + 1]
            let rest = Array(args.dropFirst(mi + 2))
            switch module {
            case "pip": packageManager("pip", rest, &ctx, own: ownEnvironment)
            case "venv", "ensurepip":
                if module == "venv", let target = rest.first(where: { !$0.text.hasPrefix("-") }), let ps = paths(target, ctx), ps.count == 1,
                   ctx.ws.owns(ps[0]) { ctx.createsEnvironment = true; return }
                ctx.add(.program, "sets up a Python environment")
            case "json.tool", "this", "timeit", "calendar": return
            case "zipfile", "tarfile":
                if rest.first?.text == "-l" || rest.first?.text == "--list" { return }
                ctx.add(.overwrite, "packs or unpacks an archive and may replace files with the same names")
            default: ctx.add(.program, "runs the Python module '\(clean(module))', which cannot be checked", subject: module)
            }
            return
        } else if let script = args.first(where: { !$0.text.hasPrefix("-") }), script.text != "-" {
            if let ps = paths(script, ctx), let p = ps.first,
               let body = ctx.pending[p] ?? (try? String(contentsOfFile: p, encoding: .utf8)), body.count < 500_000 {
                code += "\n" + body
            } else {
                ctx.add(.program, "runs a \(name) script that cannot be read in advance", subject: name); return
            }
        }
        guard !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            ctx.add(.program, "runs \(name) with code that cannot be seen", subject: name); return
        }
        let patterns: [(Kind, String, String)] = [
            (.delete, #"os\.(remove|unlink|rmdir|removedirs)\b"#, "deletes files"),
            (.delete, #"\brmtree\b"#, "deletes folders"),
            (.move, #"shutil\.move\b|os\.(rename|replace|renames)\b|\.rename\s*\("#, "moves or renames files"),
            (.delete, #"\.(unlink|rmdir)\s*\(|\bunlink\b"#, "deletes files"),
            (.delete, #"send2trash|\btrash\("#, "moves files to the Trash"),
            (.program, #"subprocess|os\.system|os\.popen|os\.exec|os\.spawn|pty\.spawn|commands\.|__import__|importlib|\beval\s*\(|\bexec\s*\(|ctypes|getattr\s*\(\s*os"#, "starts other programs or hides what it does"),
            (.program, #"pip\s+install|ensurepip"#, "installs Python packages"),
            (.delete, #"fs\.(unlink|rm|rmdir)|unlinkSync|rmSync|rmdirSync"#, "deletes files"),
            (.move, #"fs\.rename|renameSync"#, "moves or renames files"),
            (.program, #"child_process|execSync|spawnSync|\bexecFile|Deno\.(run|Command)|\bqx\b|open3|IO\.popen"#, "starts other programs"),
            (.delete, #"File\.(delete|unlink)|FileUtils\.(rm|remove)"#, "deletes files"),
            (.move, #"File\.rename|FileUtils\.mv"#, "moves or renames files"),
            (.program, #"\bsystem\s*\(|Process\(\)|NSTask|%x"#, "starts other programs"),
            (.permissions, #"\bchmod\b|\bchown\b"#, "changes permissions"),
            (.edit, #"truncate\s*\(|['"]r\+b?['"]|['"]ab?\+?['"]\s*\)"#, "changes files in place"),
            (.internet, #"\brequests\.|urllib|http\.client|httpx|aiohttp|\bsocket\b|smtplib|ftplib|paramiko|\bfetch\s*\(|https?\.(get|request)|Net::HTTP|URLSession|webbrowser"#, "uses the internet"),
        ]
        for (kind, re, what) in patterns where code.range(of: re, options: .regularExpression) != nil {
            ctx.add(kind, "runs a \(name) script that \(what)", kind == .internet ? [] : nil)
        }
        // Files the script names: outside the chosen folder they need a yes like any other path.
        let literal = try! NSRegularExpression(pattern: #"['"]((?:/|~/|\.\./)[^'"\n]{1,400}|[^'"\n]{1,300}\.[A-Za-z0-9]{1,5})['"]"#)
        let ns = code as NSString
        var named: [String] = []
        for m in literal.matches(in: code, range: NSRange(location: 0, length: ns.length)) {
            let raw = ns.substring(with: m.range(at: 1))
            if raw.contains("://") || raw.contains("{") || raw.contains("%") { continue }
            named.append(resolve(raw, ctx.cwd))
        }
        // … and those handed over as arguments.
        ctx.mentioned += named
        let writes = code.range(of: #"(open|write_text|write_bytes)\s*\([^)]*['"](w|wb|a|ab|w\+|r\+|x|xb)['"]|\.save\s*\(|\.to_(csv|excel|json)\s*\(|\.write(_text|_bytes)?\s*\(|copyfile|copy2?\s*\(|write_images|writeFile|File\.write"#,
                                options: .regularExpression) != nil
        guard writes else { return }
        var hit: [String] = []
        for p in named where Paths.kind(p) == .file && !ctx.ws.owns(p) && !hit.contains(p) { hit.append(p) }
        // The files the script reads are named too; drop those it clearly opens for reading.
        let maybeReplaced = hit.filter { p in
            let n = NSRegularExpression.escapedPattern(for: (p as NSString).lastPathComponent)
            let reads = code.range(of: #"(open|load_workbook|Document|Image\.open|read_\w+|PdfReader|append)\s*\(\s*[^)\n]*"# + n + #"['"]\s*(\)|,\s*(['"]rb?['"]|data_only|read_only|encoding|newline))"#, options: .regularExpression) != nil
            let writesIt = code.range(of: n + #"['"]\s*,\s*(mode\s*=\s*)?['"][wa]"#, options: .regularExpression) != nil
                || code.range(of: #"(save|to_csv|to_excel|to_json|copyfile|copy2?|write)\s*\([^)\n]*"# + n, options: .regularExpression) != nil
            return writesIt || !reads
        }
        if !maybeReplaced.isEmpty {
            ctx.add(.overwrite, "runs a \(name) script that may replace \(names(maybeReplaced))", maybeReplaced)
        }
    }

    // MARK: - Places

    /// Remember what the words of a command point at, for the "outside the chosen folder" check.
    private static func note(_ words: [Word], _ ctx: inout Context) {
        for w in words {
            var w = w
            if w.text.hasPrefix("-") {
                guard let eq = w.text.firstIndex(of: "=") else { continue }
                w.text = String(w.text[w.text.index(after: eq)...])
            }
            if w.text.contains("://") || w.text.isEmpty { continue }
            if let ps = paths(w, ctx) { ctx.mentioned += ps.prefix(400) }
        }
    }

    /// Personal files outside the chosen folder: reading or writing them needs a yes.
    private static func checkPlaces(_ ctx: inout Context) {
        var reads: [String] = [], writes: [String] = []
        var seen = Set<String>()
        for p in ctx.mentioned where seen.insert(p).inserted {
            let real = Paths.canonical(p)
            if Paths.isSecret(real) { ctx.refused = "Keys, passwords, mail and browser data are never available here."; continue }
            guard p != "/", Paths.isPersonal(real) else { continue }
            if Paths.kind(p) != nil { if !ctx.ws.covers(p) { reads.append(p) } }
            else if !ctx.ws.allowsSaving(p), Paths.kind((p as NSString).deletingLastPathComponent) == .folder, p.hasPrefix("/") { writes.append(p) }
        }
        // The folder the work happens in, when a command moves elsewhere.
        if !reads.isEmpty { ctx.add(.readOutside, "uses \(names(reads)), outside the chosen folder", reads) }
        if !writes.isEmpty { ctx.add(.saveOutside, "saves to \(names(writes)), outside the chosen folder", writes) }
        // A changed target outside the folder needs the place as well; Access adds it from the targets.
    }

    // MARK: - Paths

    /// Where a word points, or nil when it depends on something only known at run time.
    /// Loop variables of an enclosing `for f in …` are substituted, globs expanded.
    private static func paths(_ w: Word, _ ctx: Context, asPath: Bool = true) -> [String]? {
        if w.brace { return nil }
        var texts = [w.text]
        if w.dynamic {
            guard let subst = substitute(w.text, ctx) else { return nil }
            texts = subst
        }
        var out: [String] = []
        for t in texts {
            let expanded = t.hasPrefix("~") ? (t as NSString).expandingTildeInPath : t
            if !asPath && !w.glob && !expanded.contains("/") {
                // plain loop word ("1 2 3") — keep it as is
                out.append(expanded); continue
            }
            let abs = resolve(expanded, ctx.cwd)
            if w.glob {
                guard let g = expandGlob(abs) else { return nil }
                out += g
            } else {
                out.append(abs)
            }
        }
        return out
    }

    private static func resolve(_ p: String, _ cwd: String) -> String {
        let expanded = p.hasPrefix("~") ? (p as NSString).expandingTildeInPath : p
        let abs = expanded.hasPrefix("/") ? expanded : (cwd as NSString).appendingPathComponent(expanded)
        return (abs as NSString).standardizingPath
    }

    /// `$f`, `${f}`, `${f%.png}`, `${f%%.*}`, `${f#*/}`, `${f:r}`, `$f:t:r`, `$HOME`.
    private static func substitute(_ text: String, _ ctx: Context) -> [String]? {
        if text.contains("$(") || text.contains("`") { return nil }
        let re = try! NSRegularExpression(pattern: #"\$\{([A-Za-z_][A-Za-z0-9_]*)([^}]*)\}|\$([A-Za-z_][A-Za-z0-9_]*)((?::[rthe])*)"#)
        let ns = text as NSString
        let matches = re.matches(in: text, range: NSRange(location: 0, length: ns.length))
        if matches.isEmpty { return text.contains("$") ? nil : [text] }
        var varName: String?
        for m in matches {
            let n = m.range(at: 1).location != NSNotFound ? ns.substring(with: m.range(at: 1)) : ns.substring(with: m.range(at: 3))
            if n == "HOME" || ctx.ws.vars[n] != nil { continue }
            if varName == nil { varName = n } else if varName != n { return nil }
        }
        let values: [String]
        if let v = varName {
            guard let bound = ctx.loopVars[v], let vs = bound else { return nil }
            values = vs
        } else {
            values = [""]
        }
        var results: [String] = []
        for value in values {
            var s = ""
            var last = 0
            for m in matches {
                s += ns.substring(with: NSRange(location: last, length: m.range.location - last))
                let isBrace = m.range(at: 1).location != NSNotFound
                let n = isBrace ? ns.substring(with: m.range(at: 1)) : ns.substring(with: m.range(at: 3))
                let op = isBrace ? ns.substring(with: m.range(at: 2)) : ns.substring(with: m.range(at: 4))
                let base = n == "HOME" ? NSHomeDirectory() : (ctx.ws.vars[n] ?? value)
                guard let r = applyOp(base, op) else { return nil }
                s += r
                last = m.range.location + m.range.length
            }
            s += ns.substring(from: last)
            if s.contains("$") { return nil }
            results.append(s)
        }
        return results
    }

    private static func applyOp(_ v: String, _ op: String) -> String? {
        if op.isEmpty { return v }
        if op.hasPrefix(":") {
            var s = v
            for m in op.split(separator: ":") {
                switch m {
                case "r": s = (s as NSString).deletingPathExtension
                case "t": s = (s as NSString).lastPathComponent
                case "h": s = (s as NSString).deletingLastPathComponent
                case "e": s = (s as NSString).pathExtension
                default: return nil
                }
            }
            return s
        }
        let chars = Array(v)
        func match(_ pat: String, _ str: String) -> Bool { fnmatch(pat, str, 0) == 0 }
        if op.hasPrefix("%%") {
            let pat = String(op.dropFirst(2))
            for k in 0...chars.count where match(pat, String(chars[k...])) { return String(chars[..<k]) }
            return v
        }
        if op.hasPrefix("%") {
            let pat = String(op.dropFirst())
            for k in stride(from: chars.count, through: 0, by: -1) where match(pat, String(chars[k...])) { return String(chars[..<k]) }
            return v
        }
        if op.hasPrefix("##") {
            let pat = String(op.dropFirst(2))
            for k in stride(from: chars.count, through: 0, by: -1) where match(pat, String(chars[..<k])) { return String(chars[k...]) }
            return v
        }
        if op.hasPrefix("#") {
            let pat = String(op.dropFirst())
            for k in 0...chars.count where match(pat, String(chars[..<k])) { return String(chars[k...]) }
            return v
        }
        return nil
    }

    /// One-level glob (`/dir/*.png`, `/dir/*.(jpg|png)(N)`); `**` and globs in folder names are not
    /// expanded (nil).
    private static func expandGlob(_ abs: String) -> [String]? {
        let dir = (abs as NSString).deletingLastPathComponent
        var pat = (abs as NSString).lastPathComponent
        if dir.contains(where: { "*?[(".contains($0) }) || pat.contains("**") || pat.contains("^") || pat.contains("~") || pat.contains("#") { return nil }
        // zsh qualifiers at the end: (N) no error when empty, (.) files only, (/) folders only.
        if let r = pat.range(of: #"\([N./]+\)$"#, options: .regularExpression) { pat.removeSubrange(r) }
        var patterns = [pat]
        while let i = patterns.firstIndex(where: { $0.contains("(") }) {
            let p = patterns.remove(at: i)
            guard let o = p.firstIndex(of: "("), let c = p[o...].firstIndex(of: ")") else { return nil }
            let inner = p[p.index(after: o)..<c]
            if inner.contains("(") || !inner.contains("|") { return nil }
            patterns += inner.split(separator: "|", omittingEmptySubsequences: false).map { p[..<o] + $0 + p[p.index(after: c)...] }.map { String($0) }
            if patterns.count > 60 { return nil }
        }
        // zsh globs are case-sensitive; hidden files only match a pattern that starts with a dot.
        return Paths.entries(dir).filter { n in
            patterns.contains { ($0.hasPrefix(".") || !n.hasPrefix(".")) && fnmatch($0, n, 0) == 0 }
        }.sorted().map { (dir as NSString).appendingPathComponent($0) }
    }

    private static func checkTargets(_ words: [Word], _ ctx: inout Context,
                                     verb: String = "replaces the existing file",
                                     unknown: String = "writes files whose names are only known when it runs (they may replace existing ones)") {
        for w in words {
            if ["/dev/null", "/dev/stdout", "/dev/stderr", "-"].contains(w.text) { continue }
            guard let ps = paths(w, ctx) else { ctx.add(.overwrite, unknown); continue }
            ctx.mentioned += ps.prefix(400)
            let ex = existing(ps, ctx).filter { !$0.hasPrefix("/dev/") }
            if !ex.isEmpty { ctx.add(.overwrite, "\(verb) \(names(ex))", ex) }
        }
    }

    // MARK: - Small helpers

    private static func isAssignment(_ t: String) -> Bool {
        t.range(of: #"^[A-Za-z_][A-Za-z0-9_]*(\[[^\]]*\])?\+?="#, options: .regularExpression) != nil
    }

    /// Arguments that are not options. Values of common short options with arguments are skipped
    /// only for the tools that need it (callers pick `optionValue` for those).
    private static func positional(_ args: [Word]) -> [Word] {
        var out: [Word] = []
        var afterDashDash = false
        for a in args {
            if afterDashDash { out.append(a); continue }
            if a.text == "--" { afterDashDash = true; continue }
            if a.text.hasPrefix("-"), a.text.count > 1 { continue }
            out.append(a)
        }
        return out
    }

    private static func optionValue(_ args: [Word], _ names: [String]) -> Word? {
        for (i, a) in args.enumerated() {
            if names.contains(a.text), i + 1 < args.count { return args[i + 1] }
            for n in names where n.hasPrefix("--") && a.text.hasPrefix(n + "=") {
                return Word(text: String(a.text.dropFirst(n.count + 1)), dynamic: a.dynamic, glob: a.glob)
            }
        }
        return nil
    }

    /// Writing through a link changes the file it leads to: that one is named and saved too.
    static func withDestinations(_ kind: Kind, _ targets: [String]?) -> [String]? {
        guard [.overwrite, .edit, .append, .permissions].contains(kind), let targets else { return targets }
        return targets.flatMap { p -> [String] in
            let link = Paths.canonical(p, followLast: false), real = Paths.canonical(p)
            return link != real && Paths.kind(link) != nil ? [p, real] : [p]
        }
    }

    /// Existing items that are not the app's own.
    private static func existing(_ ps: [String], _ ctx: Context) -> [String] {
        ps.filter { Paths.kind($0) != nil && !ctx.ws.owns($0) }
    }

    /// What all these words point at, or nil when any of them is only known when it runs.
    private static func targets(_ words: [Word], _ ctx: Context) -> [String]? {
        var out: [String] = []
        for w in words { guard let ps = paths(w, ctx) else { return nil }; out += ps }
        return out
    }

    private static func describe(_ words: [Word], _ ctx: Context, fallback: String) -> String {
        var ps: [String] = []
        for w in words {
            guard let p = paths(w, ctx) else { return fallback + " chosen when it runs" }
            ps += p
        }
        return ps.isEmpty ? fallback : names(ps)
    }

    static func names(_ ps: [String]) -> String {
        let shown = ps.prefix(3).map(display)
        let more = ps.count > 3 ? " and \(ps.count - 3) more" : ""
        return shown.joined(separator: ", ") + more
    }

    static func display(_ p: String) -> String {
        let home = NSHomeDirectory()
        return clean(p == home || p.hasPrefix(home + "/") ? "~" + p.dropFirst(home.count) : p)
    }

    /// File names are data: strip line breaks, control and text-direction characters, so a name
    /// cannot fake a line of the question or of the log.
    public static func clean(_ s: String, limit: Int = 160) -> String {
        var out = ""
        for u in s.unicodeScalars {
            let c = u.properties.generalCategory
            if c == .control || c == .format || c == .lineSeparator || c == .paragraphSeparator || c == .privateUse || c == .surrogate {
                if out.last != " " { out.append(" ") }
            } else { out.unicodeScalars.append(u) }
        }
        return out.count > limit ? out.prefix(limit * 2 / 3) + "…" + out.suffix(limit / 3) : out
    }
}
