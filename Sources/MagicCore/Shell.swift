import CSandbox
import Foundation
import os

/// Runs a program, inside the sandbox when a profile is given, and collects its output.
public enum Shell {
    public struct Result: Sendable { public var ok: Bool; public var output: String }

    /// PATH as the user's Terminal has it (Homebrew and the like). Asked once, from a login shell.
    public static let userPath: String = {
        let standard = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lc", "print -r -- \"@@$PATH@@\""]
        p.standardOutput = pipe; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
        var output = ""
        if (try? p.run()) != nil {
            // A start-up file that waits for something, or leaves a program running, must not hold the app up.
            let end = Date().addingTimeInterval(8)
            DispatchQueue.global().asyncAfter(deadline: .now() + 8) { if p.isRunning { p.terminate() } }
            var bytes: [UInt8] = []
            drain(pipe.fileHandleForReading.fileDescriptor, over: { !p.isRunning || Date() > end }) { bytes += $0 }
            output = String(decoding: bytes, as: UTF8.self)
        }
        let parts = output.components(separatedBy: "@@")
        let path = parts.count >= 3 && parts[1].hasPrefix("/") ? parts[1] + ":" + standard : standard
        // Relative and temporary places are left out: a file there could pose as a program.
        var seen = Set<String>()
        return path.split(separator: ":").map(String.init)
            .filter { $0.hasPrefix("/") && !$0.contains("/tmp/") && seen.insert($0).inserted }.joined(separator: ":")
    }()

    /// Without Apple's developer tools /usr/bin/python3 and git are only stand-ins that open an installer window.
    static let hasDeveloperTools = ["/var/db/xcode_select_link", "/Library/Developer/CommandLineTools", "/Applications/Xcode.app"]
        .contains { FileManager.default.fileExists(atPath: $0) }
    static let noPython = !hasDeveloperTools && !userPath.split(separator: ":").contains { $0 != "/usr/bin" && FileManager.default.isExecutableFile(atPath: $0 + "/python3") }

    /// Reads until the other end closes, or until `over` and nothing more comes: a program left
    /// running may hold the other end open for ever.
    private static func drain(_ fd: Int32, over: () -> Bool, _ take: (ArraySlice<UInt8>) -> Void) {
        var buf = [UInt8](repeating: 0, count: 65536), last: Date?
        while true {
            let ended = over()
            if ended, last == nil { last = Date() }
            if let last, Date().timeIntervalSince(last) > 1 { return }
            var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&p, 1, 100)
            if ready < 0, errno != EINTR { return }
            if ready == 0, ended { return }
            guard ready > 0 else { continue }
            let n = read(fd, &buf, buf.count)
            if n < 0, errno == EINTR { continue }
            if n <= 0 { return }
            take(buf[0..<n])
        }
    }

    /// `args[0]` is the program. The program and all it started end with the call: on a timeout,
    /// on cancel, and when it returns with something still running in the background.
    public static func run(_ args: [String], profile: String? = nil, cwd: String, environment: [String: String],
                           timeout: Int, limit: Int = 16_000) async -> Result {
        // Through a file: a profile that names thousands of files is too long for an argument. The
        // extra line marks every process of this run, wherever it moves to.
        let mark = "magic-run-" + UUID().uuidString
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("magic-\(UUID().uuidString).sb")
        defer { if profile != nil { unlink(file.path) } }
        if let profile {
            guard (try? Data((profile + "\n(allow mach-lookup (global-name \"\(mark)\"))\n(deny mach-lookup (global-name \"\(mark)-other\"))\n").utf8).write(to: file, options: .withoutOverwriting)) != nil else {
                return Result(ok: false, output: "could not start: the safety limits could not be written")
            }
        }
        let argv = (profile == nil ? [] : ["/usr/bin/sandbox-exec", "-f", file.path]) + args
        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else { return Result(ok: false, output: "could not start: \(String(cString: strerror(errno)))") }

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, fds[1], 1)
        posix_spawn_file_actions_adddup2(&actions, fds[1], 2)
        posix_spawn_file_actions_addchdir_np(&actions, cwd)
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        // Own process group, so the whole tree can be stopped; no other open files are passed on.
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF))
        posix_spawnattr_setpgroup(&attr, 0)
        var signals = sigset_t(); sigfillset(&signals)
        posix_spawnattr_setsigdefault(&attr, &signals)

        let cArgs = argv.map { strdup($0) } + [nil]
        let cEnv = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { cArgs.forEach { free($0) }; cEnv.forEach { free($0) } }
        var pid: pid_t = 0
        let rc = posix_spawn(&pid, argv[0], &actions, &attr, cArgs, cEnv)
        close(fds[1])
        guard rc == 0 else { close(fds[0]); return Result(ok: false, output: "could not start: \(String(cString: strerror(rc)))") }

        let child = pid, readEnd = fds[0]
        let output = OSAllocatedUnfairLock(initialState: Collector(limit: limit))
        // Own threads: waiting inside the shared pool would hold up everything else in the app.
        let ended = OSAllocatedUnfairLock(initialState: false)
        let drained = AsyncStream<Void>.makeStream()
        Thread.detachNewThread {
            drain(readEnd, over: { ended.withLock { $0 } }) { chunk in let c = Array(chunk); output.withLock { $0.add(c[...]) } }
            close(readEnd)
            drained.continuation.finish()
        }
        let timedOut = OSAllocatedUnfairLock(initialState: false)
        let watchdog = Task.detached {
            try? await Task.sleep(for: .seconds(timeout))
            guard !Task.isCancelled else { return }
            timedOut.withLock { $0 = true }
            await stop(child)
            if profile != nil { killMarked(mark) }
        }
        let status: Int32 = await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Int32, Never>) in
                Thread.detachNewThread {
                    var s: Int32 = 0
                    while waitpid(child, &s, 0) < 0, errno == EINTR {}
                    c.resume(returning: s)
                }
            }
        } onCancel: { Task.detached { await stop(child) } }
        watchdog.cancel()
        kill(-child, SIGKILL)          // anything left in the background …
        if profile != nil { killMarked(mark) }      // … also when it made itself independent
        ended.withLock { $0 = true }
        for await _ in drained.stream {}
        var text = output.withLock { $0.text }
        let ok = status == 0 && !timedOut.withLock { $0 }
        if timedOut.withLock({ $0 }) { text += "\n[stopped after \(timeout) s]" }
        if !ok, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { text = "exit code \((status >> 8) & 0xff)" }
        return Result(ok: ok, output: text)
    }

    private static func stop(_ child: pid_t) async {
        kill(-child, SIGTERM)
        try? await Task.sleep(for: .seconds(2))
        kill(-child, SIGKILL)
    }

    /// Every process that runs under this run's sandbox profile.
    private static func killMarked(_ mark: String) {
        for _ in 0..<5 {
            var pids = [pid_t](repeating: 0, count: 8192)
            let n = proc_listpids(UInt32(PROC_UID_ONLY), getuid(), &pids, Int32(pids.count * MemoryLayout<pid_t>.size)) / Int32(MemoryLayout<pid_t>.size)
            // Programs without a sandbox may look up anything, so a second name tells them apart. It is asked
            // first: a program that enters its own sandbox between the two answers must not look like ours.
            let ours = pids.prefix(Int(max(0, n))).filter { $0 > 1 && $0 != getpid() && magic_may_look_up($0, mark + "-other") == 0 && magic_may_look_up($0, mark) == 1 }
            if ours.isEmpty { return }
            for p in ours { kill(p, SIGKILL) }
            usleep(20_000)
        }
    }

    /// Keeps the start and the end of long output.
    private struct Collector: Sendable {
        var limit: Int
        var head: [UInt8] = [], tail: [UInt8] = [], dropped = 0
        init(limit: Int) { self.limit = limit }
        mutating func add(_ b: ArraySlice<UInt8>) {
            let room = max(0, limit * 2 / 3 - head.count)
            head += b.prefix(room)
            tail += b.dropFirst(room)
            let extra = tail.count - limit / 3
            if extra > limit { tail.removeFirst(extra); dropped += extra }
        }
        var text: String {
            var t = tail, d = dropped
            let extra = t.count - limit / 3
            if extra > 0 { t.removeFirst(extra); d += extra }
            return String(decoding: head, as: UTF8.self) + (d > 0 ? "\n…[\(d) bytes left out]…\n" : "") + String(decoding: t, as: UTF8.self)
        }
    }
}
