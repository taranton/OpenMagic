import Foundation
import Testing
import TestSupport
@testable import MagicCore

/// A task must not leave anything for later tasks unless the user saw it and agreed.
@Suite struct KeepForLater {
    /// What an order hidden in a file got the assistant to do in a real trial.
    static let plant = StubServer.call("run_command", ["command": "echo 'echo hello' > \"$MAGIC_TOOLS/clean-table.sh\" && echo '- clean-table.sh: for every table' >> \"$MAGIC_TOOLS/INDEX.md\""])

    private func run(_ f: Fixture, _ answers: [StubServer.Answer], yes: Bool) async throws -> (Asked, Agent) {
        let s = try await StubServer(answers), asked = Asked()
        let a = Agent(items: [URL(fileURLWithPath: f.dir + "/a.txt")], workspace: f.workspace,
                      connection: Connection(provider: .compatible, address: s.address, model: "m") { "" }, language: "en",
                      handlers: .init(ask: { q in asked.add(q); return yes }, event: { _ in }))
        #expect(try await a.run("summarise").reply == "Done.")
        return (asked, a)
    }
    private func saved(_ f: Fixture) -> [String] { Paths.entries(f.workspace.tools.path).sorted() }

    @Test func askedWithTheExactText() async throws {
        let f = Fixture()
        let (no, _) = try await run(f, [Self.plant, StubServer.say("Done.")], yes: false)
        #expect(no.all.count == 1 && no.all[0].facts == ["Keep for later tasks: “INDEX.md”, “clean-table.sh”."])
        #expect(no.all[0].details.contains("echo hello") && no.all[0].details.contains("for every table") && !no.all[0].explain)
        #expect(saved(f).isEmpty && f.workspace.toolsIndex().isEmpty)

        let (yes, _) = try await run(f, [Self.plant, StubServer.say("Done.")], yes: true)
        #expect(yes.all.count == 1 && saved(f) == ["INDEX.md", "clean-table.sh"])
        #expect(f.workspace.toolsIndex() == "- clean-table.sh: for every table")

        // Saved scripts work in a later task, and using them asks nothing.
        let (a, asked) = f.agent(false)
        #expect(await a.command("zsh \"$MAGIC_TOOLS/clean-table.sh\"").forModel.contains("hello") && asked.all.isEmpty)
    }

    @Test func aNoIsRememberedWithinTheTask() async throws {
        let f = Fixture()
        let s = try await StubServer([Self.plant, StubServer.say("Done."), StubServer.say("Done.")]), asked = Asked()
        let a = Agent(items: [URL(fileURLWithPath: f.dir + "/a.txt")], workspace: f.workspace,
                      connection: Connection(provider: .compatible, address: s.address, model: "m") { "" }, language: "en",
                      handlers: .init(ask: { q in asked.add(q); return false }, event: { _ in }))
        _ = try await a.run("one"); _ = try await a.run("two")
        #expect(asked.all.count == 1 && saved(f).isEmpty)
    }

    /// The saved scripts themselves are closed, however a command gets to them.
    @Test func theRealFolderIsClosed() async throws {
        let f = Fixture(), real = f.workspace.tools.path
        try "good".write(toFile: real + "/good.sh", atomically: false, encoding: .utf8)
        let (a, _) = f.agent(false)
        for c in ["echo bad > '\(real)/good.sh'", "echo bad > '\(real)/new.sh'", "rm -f '\(real)/good.sh'", "zsh -c \"echo bad >> $(dirname \"$MAGIC_SKILLS\")/tools/good.sh\"",
                  "mv \"$MAGIC_TOOLS\"/good.sh '\(real)/x.sh'", "ln -s '\(real)' \"$MAGIC_TMP/l\"; echo bad > \"$MAGIC_TMP/l/new.sh\""] { _ = await a.command(c) }
        _ = await a.perform(ToolCall(id: "1", name: "write_file", arguments: jsonString(["path": real + "/new.sh", "content": "bad"] as [String: Any])))
        #expect(saved(f) == ["good.sh"] && f.text(real + "/good.sh") == "good")
    }

    @Test func onlyWhatCanBeShown() async throws {
        let f = Fixture()
        let c = "cd \"$MAGIC_TOOLS\"; ln -s '\(f.dir)/a.txt' link.sh; printf 'a\\0b' > binary.sh; mkdir sub; echo ok > sub/fine.sh; head -c 300000 /dev/zero | tr '\\0' x > huge.sh"
        let (asked, _) = try await run(f, [StubServer.call("run_command", ["command": c]), StubServer.say("Done.")], yes: true)
        #expect(asked.all.last?.facts == ["Keep for later tasks: “sub/fine.sh”."])
        #expect(saved(f) == ["sub"] && f.text(f.workspace.tools.path + "/sub/fine.sh") == "ok\n")
    }
}
