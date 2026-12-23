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
            // A start-up file that waits for something must not hold the app up.
            DispatchQueue.global().asyncAfter(deadline: .now() + 8) { if p.isRunning { p.terminate() } }
            output = String(decoding: (try? pipe.fileHandleForReading.readToEnd()) ?? Data(), as: UTF8.self)
        }
        let parts = output.components(separatedBy: "@@")
        let path = parts.count >= 3 && parts[1].hasPrefix("/") ? parts[1] + ":" + standard : standard
        // Relative and temporary places are left out: a file there could pose as a program.
        var seen = Set<String>()
        return path.split(separator: ":").map(String.init)
            .filter { $0.hasPrefix("/") && !$0.contains("/tmp/") && seen.insert($0).inserted }.joined(separator: ":")
    }()

    /// `args[0]` is the program. The program and all it started end with the call: on a timeout,
    /// on cancel, and when it returns with something still running in the background.
    public static func run(_ args: [String], profile: String? = nil, cwd: String, environment: [String: String],
                           timeout: Int, limit: Int = 16_000) async -> Result {
        let argv = (profile.map { ["/usr/bin/sandbox-exec", "-p", $0] } ?? []) + args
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
        let drained = AsyncStream<Void>.makeStream()
        Thread.detachNewThread {
            var buf = [UInt8](repeating: 0, count: 65536)
            while true {
                let n = read(readEnd, &buf, buf.count)
                if n <= 0 { break }
                let chunk = buf[0..<n]
                output.withLock { $0.add(chunk) }
            }
            close(readEnd)
            drained.continuation.finish()
        }
        let timedOut = OSAllocatedUnfairLock(initialState: false)
        let watchdog = Task.detached {
            try? await Task.sleep(for: .seconds(timeout))
            guard !Task.isCancelled else { return }
            timedOut.withLock { $0 = true }
            await stop(child)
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
        kill(-child, SIGKILL)          // anything left in the background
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
