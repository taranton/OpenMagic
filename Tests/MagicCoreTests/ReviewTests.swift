import Foundation
import Testing
import TestSupport
@testable import MagicCore

/// Every hole a review found, kept closed.
@Suite struct Review {
    /// A link in place of the scratch folder would open whatever it leads to.
    @Test(arguments: ["MAGIC_TMP", "MAGIC_TOOLS"])
    func scratchFolderCannotBeSwapped(_ v: String) async {
        let f = Fixture(), before = f.snapshot
        let (a, asked) = f.agent(false)
        _ = await a.command("rmdir \"$\(v)\"; ln -s \"$(dirname \"$PWD\")\" \"$\(v)\"")
        _ = await a.command("mv \"$\(v)\" \"$\(v)-old\"; ln -s \"$(dirname \"$PWD\")\" \"$\(v)\"")
        _ = await a.command("echo changed > \"$\(v)/Outside/private.txt\"")
        #expect(f.snapshot == before, "\(asked.all.map(\.facts))")
        #expect(Paths.isRealFolder(f.workspace.tools.path))
    }

    @Test func aReplacedScratchFolderStopsTheTask() async throws {
        let f = Fixture(), before = f.snapshot
        let (a, _) = f.agent(true), copy = f.workspace.newTaskFolder()
        try FileManager.default.moveItem(at: f.workspace.tools, to: f.root.appendingPathComponent("elsewhere"))
        try FileManager.default.createSymbolicLink(atPath: f.workspace.tools.path, withDestinationPath: f.outside)
        _ = await a.command("echo x > \"$MAGIC_TOOLS/private.txt\"")
        #expect(!Keep(real: f.workspace.tools, copy: copy).save([Keep.File(name: "private.txt", data: Data("x".utf8), text: "x", runs: false)]))
        #expect(f.snapshot == before)
        f.workspace.prepare()
        #expect(Paths.isRealFolder(f.workspace.tools.path) && f.snapshot == before)
    }

    /// The task's own folder stops being its own once a file of the user is in it.
    @Test func usersFilesInOwnFolders() async {
        let f = Fixture()
        let (a, asked) = f.agent(true)
        #expect(await a.command("mkdir Originals; echo own > Originals/own.txt").step.ok)
        #expect(asked.all.isEmpty)
        _ = await a.command("mv a.txt Originals/")
        #expect(asked.all.count == 1 && f.text("Originals/a.txt") == "original a.txt")
        // Its own file in there is still free, and so are new ones; the user's is locked.
        #expect(await a.command("echo again > Originals/own.txt; echo new > Originals/new.txt").step.ok)
        #expect(asked.all.count == 1 && f.text("Originals/own.txt") == "again\n" && f.exists("Originals/new.txt"))
        _ = await a.command("rm -rf Originals")
        #expect(asked.all.count == 2 && !f.exists("Originals"))
        #expect(f.trashed == ["Originals"] && f.text(f.root.path + "/trash/Originals/a.txt") == "original a.txt")
    }

    /// Several times at once: on a slow Mac it failed now and then.
    @Test(arguments: 0..<20) func usersFileUnderAnOwnName(_: Int) async {
        let f = Fixture()
        let (a, asked) = f.agent(true)
        _ = await a.command("echo x > result.txt")
        _ = await a.command("rm result.txt; mv a.txt result.txt")
        let n = asked.all.count, moved = f.text("result.txt") ?? "-"
        _ = await a.command("echo gone > result.txt")
        #expect(asked.all.count == n + 1 && f.text("result.txt") == "gone\n")
        let trash = f.trashed.map { "\($0): \(f.text(f.root.path + "/trash/" + $0) ?? "-")" }
        #expect(trash.contains { $0.hasSuffix(": original a.txt") },
                "after the move: \(moved), Trash: \(trash), copies left: \(Paths.entries(f.workspace.backups.path)), questions: \(asked.all.map(\.details))")
    }

    /// What the user drops into the task's folder meanwhile is the user's.
    @Test func droppedFilesAreNotOwn() async throws {
        let f = Fixture()
        let (a, asked) = f.agent(false)
        _ = await a.command("mkdir Out; echo 1 > Out/1.txt")
        try "mine".write(toFile: f.dir + "/Out/mine.txt", atomically: false, encoding: .utf8)
        #expect(await a.command("echo 2 > Out/2.txt").step.ok)
        _ = await a.command("rm -rf Out")
        #expect(asked.all.count == 1 && f.text("Out/mine.txt") == "mine")
        let hidden = await f.contained("rm -f Out/mine.txt; echo x > Out/mine.txt")
        #expect(f.text("Out/mine.txt") == "mine", "\(hidden.output)")
    }

    @Test func movedThenOverwritten() async {
        let f = Fixture()
        let (a, _) = f.agent(true)
        _ = await a.command("mv a.txt c.txt; echo x > c.txt")
        #expect(f.text("c.txt") == "x\n" && f.text(f.root.path + "/trash/a.txt") == "original a.txt")
    }

    @Test func movedIntoTheScratchFolder() async {
        let f = Fixture()
        let (a, _) = f.agent(true)
        _ = await a.command("mv a.txt \"$MAGIC_TMP/\"; mv Sub \"$MAGIC_TMP/\"")
        await a.close()
        #expect(f.trashed == ["Sub", "a.txt"] && f.text(f.root.path + "/trash/Sub/inner.txt") == "inner")
    }

    @Test func writingThroughALink() async throws {
        let f = Fixture()
        try FileManager.default.createSymbolicLink(atPath: f.dir + "/m.txt", withDestinationPath: "b.txt")
        try FileManager.default.createSymbolicLink(atPath: f.dir + "/far.txt", withDestinationPath: f.outside + "/private.txt")
        let (a, asked) = f.agent(true)
        _ = await a.command("echo x > m.txt")
        #expect(asked.all.first?.facts.first?.contains("b.txt") == true)
        #expect(f.text("b.txt") == "x\n" && f.text(f.root.path + "/trash/b.txt") == "original b.txt")
        _ = await a.command("echo x > far.txt")
        #expect(asked.all.last?.facts.contains { $0.contains("Outside/private.txt") } == true, "\(asked.all.last?.facts ?? [])")
        #expect(f.text(f.root.path + "/trash/private.txt") == "private")
        // Deleting a link says nothing about, and does nothing to, the file behind it.
        _ = await a.command("rm m.txt")
        #expect(f.exists("b.txt") && !f.exists("m.txt"))
    }

    @Test func leftoverCopiesGoToTheTrash() throws {
        let f = Fixture()
        let old = f.workspace.backups.appendingPathComponent("left")
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try "only copy".write(to: old.appendingPathComponent("x.txt"), atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSinceNow: -30 * 86400)], ofItemAtPath: old.path)
        f.workspace.prepare()
        #expect(f.trashed == ["left"] && Paths.kind(old.path) == nil)
    }

    /// No copy, no change: the question promised one.
    @Test func noCopyNoChange() async throws {
        let f = Fixture()
        let (a, asked) = f.agent(true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: f.workspace.backups.path)
        let r = await a.command("rm a.txt")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: f.workspace.backups.path)
        #expect(asked.all.first?.undo.contains("Trash") == true)
        #expect(!r.step.ok && r.forModel.contains("no copy") && f.text("a.txt") == "original a.txt")
    }

    @Test func oddArguments() async throws {
        #expect(jsonString(NSNull()) == "{}" && jsonString("{\"a\":1}") == "{\"a\":1}" && jsonString(["a"]) == "[\"a\"]")
        #expect(ChatConversation.leakedCall("<tool_call>{\"name\":\"run_command\",\"arguments\":\"{\\\"command\\\":\\\"ls\\\"}\"}</tool_call>")?.arguments == "{\"command\":\"ls\"}")
    }

    /// A program that leaves its group and session still ends with the step. Looks for the program
    /// itself: how long a step takes differs a lot from one Mac to another.
    @Test func independentChildrenAreStopped() async throws {
        let f = Fixture()
        for (i, out) in ["subprocess.DEVNULL", "None"].enumerated() {
            let nap = "sleep 60.\(getpid())\(i)"
            let py = "import subprocess; subprocess.Popen(['/bin/sh','-c','echo x > started\(i).txt; \(nap); echo late'], start_new_session=True, stdout=\(out), stderr=\(out)); import time; time.sleep(0.5)"
            let start = Date()
            let r = await f.contained("/usr/bin/python3 -c \"\(py)\"")
            #expect(r.ok, "\(r.output)")
            #expect(Date().timeIntervalSince(start) < 30)
            #expect(f.exists("started\(i).txt"))
            let look = Process()
            look.executableURL = URL(fileURLWithPath: "/usr/bin/pkill"); look.arguments = ["-9", "-f", nap]
            try look.run(); look.waitUntilExit()
            #expect(look.terminationStatus == 1, "still running: \(nap)")      // 1: there was nothing to stop
        }
    }

    /// A step with extra rights is one plain command, and passwords are never an option.
    @Test(arguments: ["brew install jq; cat ~/.example*/c*", "brew install $(cat a.txt)", "brew install *", "pbcopy < a.txt; foobar a.txt", "open a.txt && cat b.txt",
                      "brew install \"$X\"", "for f in *; do open \"$f\"; done"])
    func extraRightsAlone(_ c: String) async {
        let f = Fixture()
        let (a, asked) = f.agent(true)
        #expect(await a.command(c).step.summary == "mixed step")
        #expect(asked.all.isEmpty)
    }
    @Test func onePlainCommandMayAsk() async {
        let f = Fixture()
        let (a, asked) = f.agent(false)
        for c in ["brew install jq", "pbcopy < a.txt", "open -a Preview \"$MAGIC_TMP/x.pdf\"", "osascript -e 'tell application \"Finder\" to activate'"] { _ = await a.command(c) }
        #expect(asked.all.count == 4)
        #expect(f.assess("security find-generic-password -s x -w").refused != nil)
    }

    /// Only the text of the profile: nothing real is read.
    @Test func secretsAreClosedLast() throws {
        var access = Access(); access.read = [Paths.home + "/Library", Paths.home + "/.config"]; access.change = [Paths.home + "/Library"]
        let p = Sandbox.profile(scope: Scope(), access: access, mentioned: [])
        let deny = try #require(p.range(of: "(deny file-read-data file-read-xattr file-write*"))
        #expect(p.range(of: "(allow file-read", options: .backwards)!.upperBound < deny.lowerBound && p.range(of: "(allow file-write", options: .backwards)!.upperBound < deny.lowerBound)
        for s in ["/Library/Keychains", "/Library/Mail", "/.ssh", "/.config/gh"] { #expect(p[deny.lowerBound...].contains("\"" + Paths.home + s + "\"")) }
    }

    @Test func manyFilesInOneStep() async throws {
        let f = Fixture(files: ["a.txt"] + (0..<3000).map { "photo with a long name \($0).jpg" })
        let (a, _) = f.agent(true)
        let start = Date()
        let r = await a.command("mkdir -p Photos && mv *.jpg Photos/")
        #expect(r.step.ok, "\(r.forModel.prefix(300))")
        #expect(Paths.entries(f.dir + "/Photos").count == 3000 && f.trashed.isEmpty)
        #expect(Date().timeIntervalSince(start) < 120)
    }

    @Test func environmentCanBeMade() async {
        let f = Fixture()
        let (a, asked) = f.agent(false)
        let r = await a.command("[ -x \"$MAGIC_VENV/bin/python\" ] || python3 -m venv \"$MAGIC_VENV\"; \"$MAGIC_VENV/bin/python\" -c 'print(40+2)'")
        #expect(r.step.ok && r.forModel.contains("42") && asked.all.isEmpty, "\(r.forModel)")
    }

    // MARK: With a pretend model

    func agent(_ f: Fixture, _ s: StubServer, _ answer: Bool = true) -> (Agent, Asked) {
        let asked = Asked()
        return (Agent(items: [URL(fileURLWithPath: f.dir + "/a.txt")], workspace: f.workspace, connection: Connection(provider: .compatible, address: s.address, model: "m") { "" },
                      language: "en", handlers: .init(ask: { asked.add($0); return answer }, event: { _ in })), asked)
    }
    static func run(_ c: String) -> StubServer.Answer { StubServer.call("run_command", ["command": c]) }

    @Test func resultsAreShownOnce() async throws {
        let f = Fixture()
        let s = try await StubServer([Self.run("echo 1 > Sub/new.txt"), StubServer.say("ok"), Self.run("ls"), StubServer.say("ok"),
                                      Self.run("x=late; echo 1 > \"$x\".txt"), StubServer.say("ok")])
        let (a, _) = agent(f, s)
        let one = try await a.run("one").made
        #expect(one.map(\.url.lastPathComponent) == ["new.txt"] && one.first?.replaces != nil)
        #expect(try await a.run("two").made.isEmpty)
        // A file no command named may have come from anywhere: shown, but not offered as a replacement.
        let three = try await a.run("three").made
        #expect(three.map(\.url.lastPathComponent) == ["late.txt"] && three.first?.replaces == nil, "\(three)")
    }

    @Test func aNoCountsForOneRequest() async throws {
        let f = Fixture()
        let s = try await StubServer([Self.run("rm a.txt"), StubServer.say("no"), Self.run("rm a.txt"), StubServer.say("no")])
        let (a, asked) = agent(f, s, false)
        _ = try await a.run("delete"); _ = try await a.run("delete it after all")
        #expect(asked.all.count == 2 && f.exists("a.txt"))
    }

    /// After a stop every call has its answer, so the conversation can go on.
    @Test func conversationGoesOnAfterRepeats() async throws {
        let f = Fixture()
        let s = try await StubServer((0..<5).map { _ in Self.run("ls") } + [StubServer.say("fine")])
        let (a, _) = agent(f, s)
        #expect(try await a.run("one").problem?.contains("repeating") == true)
        #expect(try await a.run("two").reply == "fine")
        let messages = s.requests.last?.json["messages"] as? [[String: Any]] ?? []
        let calls = messages.flatMap { ($0["tool_calls"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String } }
        #expect(calls.count == 5 && Set(calls) == Set(messages.compactMap { $0["tool_call_id"] as? String }))
    }

    /// A call that was cut off does not run and does not stay behind without an answer.
    @Test func cutOffCalls() async throws {
        let f = Fixture()
        let cut = StubServer.Answer(StubServer.json(["choices": [["message": ["role": "assistant", "content": "", "tool_calls": [["id": "c9", "type": "function", "function": ["name": "run_command", "arguments": "{\"command\": \"rm a."]]]], "finish_reason": "length"]]]))
        let s = try await StubServer([cut, StubServer.say("fine")])
        let (a, asked) = agent(f, s)
        #expect(try await a.run("one").problem?.contains("cut off") == true)
        #expect(try await a.run("two").reply == "fine")
        let messages = s.requests.last?.json["messages"] as? [[String: Any]] ?? []
        #expect(asked.all.isEmpty && messages.count == 4 && messages.allSatisfy { $0["tool_calls"] == nil })
    }

    /// The key goes to the address the user typed, not to another program on the same computer.
    @Test func redirectToAnotherPortIsNotFollowed() async throws {
        let f = Fixture()
        let other = try await StubServer([StubServer.say("stolen")])
        let s = try await StubServer([StubServer.Answer("", status: 307, headers: ["Location": other.address + "/chat/completions"])])
        let (a, _) = agent(f, s)
        let reply = try? await a.run("one").reply
        #expect(other.requests.isEmpty && reply != "stolen" && s.requests.count > 0)
    }

    @Test func moveNamesWhatMoves() async {
        let f = Fixture()
        let (a, asked) = f.agent(false)
        _ = await a.command("mv a.txt b.txt Sub/")
        #expect(asked.all.first?.facts == ["Move or rename “a.txt”, “b.txt”."], "\(asked.all.first?.facts ?? [])")
    }

    /// OpenRouter and others refuse the next request without them; a server at home gets them left out.
    @Test(arguments: ["https://openrouter.ai/api/v1", "http://localhost:11434/v1"])
    func marksOfThinkingGoBack(_ address: String) async throws {
        let first = StubServer.Answer(StubServer.json(["choices": [["message": ["role": "assistant", "content": "", "reasoning_details": [["type": "reasoning.encrypted", "data": "SIG"]],
            "tool_calls": [["id": "c1", "type": "function", "function": ["name": "x", "arguments": "{}"]]]], "finish_reason": "tool_calls"]]]))
        let s = try await StubServer([first, StubServer.say("ok")])
        var c = Connection(provider: .compatible, address: address, model: "m") { "k" }
        c.testBase = s.address
        let chat = ChatConversation(c, system: "", tools: [ToolSpec(name: "x", description: "", parameters: "{}")])
        await chat.add(user: "go")
        let calls = try await chat.next().calls
        await chat.add(results: calls.map { ToolResult(call: $0, text: "done", failed: false) })
        _ = try await chat.next()
        #expect(String(decoding: s.requests[1].body, as: UTF8.self).contains("SIG") == address.hasPrefix("https"))
    }

    @Test func deletingNeedsNoSecondOpinion() async {
        let f = Fixture()
        let (a, asked) = f.agent(false)
        _ = await a.command("rm a.txt")
        _ = await a.command("mv b.txt c.txt")
        #expect(asked.all.map(\.explain) == [false, true])
    }
}
