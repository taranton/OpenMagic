import Foundation
import Testing
import TestSupport
@testable import MagicCore

/// Both layers together with the yes/no question, without a model.
@Suite struct AgentSteps {
    @Test(arguments: ["rm a.txt", "echo x > a.txt", "mv a.txt c.txt", "sed -i '' s/original/x/ a.txt", "for f in *.txt; do rm \"$f\"; done", "rm -rf Sub", "cp b.txt a.txt",
                      "python3 -c \"import os; os.remove('a.txt')\"", "bash -c 'rm a.txt'", "echo x >> a.txt"])
    func noLeavesEverything(_ c: String) async {
        let f = Fixture(), before = f.snapshot
        let (a, asked) = f.agent(false)
        let r = await a.command(c)
        #expect(asked.all.count == 1)
        #expect(!r.step.ok && r.forModel.contains("DECLINED"))
        #expect(f.snapshot == before)
        // Asking again for the same thing does not bother the user twice.
        _ = await a.command(c)
        #expect(asked.all.count == 1)
    }

    @Test func yesDeletesAndKeepsACopy() async {
        let f = Fixture()
        let (a, asked) = f.agent(true)
        let r = await a.command("rm a.txt")
        #expect(r.step.ok, "\(r.forModel)")
        #expect(asked.all.first?.facts == ["Delete “a.txt”."])
        #expect(asked.all.first?.undo == "The earlier version will be in the Trash.")
        #expect(!f.exists("a.txt") && f.exists("b.txt"))
        #expect(f.trashed == ["a.txt"])
    }

    @Test func yesReplacesAndKeepsACopy() async {
        let f = Fixture()
        let (a, _) = f.agent(true)
        _ = await a.command("echo new > a.txt")
        #expect(f.text("a.txt") == "new\n")
        #expect(f.trashed == ["a.txt"])
        #expect(f.text(f.root.path + "/trash/a.txt") == "original a.txt")
    }

    @Test func yesToFoldersAndUnknownNames() async {
        let f = Fixture()
        let (a, asked) = f.agent(true)
        _ = await a.command("rm -rf Sub")
        #expect(!f.exists("Sub") && f.trashed == ["Sub"])
        _ = await a.command("find . -name '*.txt' -delete")
        #expect(asked.all.count == 2)
        #expect(!f.exists("a.txt") && !f.exists("b.txt") && f.exists("photo.png"))
        #expect(f.trashed == ["Sub", "a.txt", "b.txt"])
    }

    @Test func renamedFilesAreStillTheUsers() async {
        let f = Fixture()
        let (a, asked) = f.agent(true)
        _ = await a.command("mv a.txt renamed.txt")
        #expect(f.text("renamed.txt") == "original a.txt" && !f.exists("a.txt"))
        #expect(f.trashed.isEmpty)
        _ = await a.command("rm renamed.txt")
        #expect(asked.all.count == 2)
        #expect(f.trashed == ["renamed.txt"])
    }

    /// The bundled script, in the sandbox and without a question, on a picture of random dots.
    @Test func pictureUnderASize() async throws {
        let f = Fixture()
        let side = 700
        var bmp = Data("P6 \(side) \(side) 255\n".utf8)
        bmp.append(contentsOf: (0..<side * side * 3).map { _ in UInt8.random(in: 0...255) })
        try bmp.write(to: URL(fileURLWithPath: f.dir + "/-noise it's.ppm"))
        let (a, asked) = f.agent(false)
        #expect(await a.command("sips -s format jpeg -s formatOptions 100 './-noise it'\\''s.ppm' --out './-noise.jpg'").step.ok)
        let r = await a.command("bash \"$MAGIC_SKILLS/images/assets/fit-image.sh\" -noise.jpg 0.2")
        let size = Paths.size(f.dir + "/-noise (under 0.2 MB).jpg")
        #expect(r.step.ok && size > 50_000 && size <= 200_000, "\(size) \(r.forModel)")
        #expect(await !a.command("bash \"$MAGIC_SKILLS/images/assets/fit-image.sh\" a.txt 0.000001").step.ok)
        #expect(asked.all.isEmpty && f.text("a.txt") == "original a.txt")
    }

    @Test func ownResultsMayBeRedone() async {
        let f = Fixture()
        let (a, asked) = f.agent(false)
        #expect(await a.command("echo one > result.txt").step.ok)
        #expect(await a.command("echo two > result.txt").step.ok)
        #expect(f.text("result.txt") == "two\n")
        #expect(await a.command("mkdir Out; echo 1 > Out/1.txt").step.ok)
        #expect(await a.command("rm -r Out result.txt").step.ok)
        #expect(asked.all.isEmpty && !f.exists("Out"))
        // A file the user put there meanwhile is not the task's own.
        try? "mine".write(toFile: f.dir + "/later.txt", atomically: false, encoding: .utf8)
        _ = await a.command("rm later.txt")
        #expect(asked.all.count == 1 && f.exists("later.txt"))
    }

    @Test func hiddenChangesAreStoppedUntilNamed() async {
        let f = Fixture()
        let (a, asked) = f.agent(true)
        // The name is put together at run time, so the check cannot see it.
        let script = "python3 -c \"n='a'+'.'+'txt'; open(n,'w').write('x')\""
        let r = await a.command(script)
        #expect(!r.step.ok && f.text("a.txt") == "original a.txt")
        #expect(r.forModel.contains("changes_files"))
        #expect(asked.all.isEmpty)
        let r2 = await a.command(script, changes: ["a.txt"])
        #expect(r2.step.ok, "\(r2.forModel)")
        #expect(f.text("a.txt") == "x" && asked.all.count == 1 && f.trashed == ["a.txt"], "\(asked.all.map(\.facts)) \(f.trashed) \(r2.forModel)")
        let r3 = await a.command(script, changes: ["."])
        #expect(!r3.step.ok && r3.forModel.contains("must name"))
    }

    @Test func savingIntoAnExistingFolderNeedsNoQuestion() async {
        let f = Fixture()
        let (a, asked) = f.agent(false)
        #expect(await a.command("echo new > Sub/new.txt", changes: ["Sub"]).step.ok)
        #expect(f.text("Sub/new.txt") == "new\n" && asked.all.isEmpty)
        // A hidden change inside the folder is stopped first, and then asked about.
        let hidden = "python3 -c \"n='Sub/in'+'ner.txt'; open(n,'w').write('x')\""
        #expect(await !a.command(hidden, changes: ["Sub"]).step.ok)
        #expect(f.text("Sub/inner.txt") == "inner" && asked.all.count == 1)
    }

    /// A file the command never touches is no reason to ask, whatever the model says.
    @Test func needlessWarningsAreNotShown() async {
        let f = Fixture()
        let (a, asked) = f.agent(false)
        #expect(await a.command("cp a.txt copy.txt", changes: ["a.txt"]).step.ok)
        #expect(asked.all.isEmpty && f.exists("copy.txt"))
        // A program that hides the refusal: nothing changes, and the third time the user is asked.
        let quiet = "python3 -c \"\ntry:\n  n='a'+'.txt'; open(n,'w').write('x')\nexcept OSError: pass\""
        for _ in 0..<2 { _ = await a.command(quiet, changes: ["b.txt", "a.txt"]) }
        #expect(f.text("a.txt") == "original a.txt")
        _ = await a.command(quiet, changes: ["a.txt"])
        #expect(asked.all.count == 1 && f.text("a.txt") == "original a.txt")
    }

    @Test func writingFiles() async {
        let f = Fixture()
        let (no, asked) = f.agent(false)
        func write(_ a: Agent, _ p: String) async -> (step: Agent.Step, forModel: String) {
            await a.perform(ToolCall(id: "1", name: "write_file", arguments: jsonString(["path": p, "content": "new"])))
        }
        #expect(await write(no, f.dir + "/note.md").step.ok)
        #expect(f.text("note.md") == "new" && asked.all.isEmpty)
        #expect(await !write(no, f.dir + "/a.txt").step.ok)
        #expect(f.text("a.txt") == "original a.txt" && asked.all.count == 1)
        #expect(await !write(no, f.outside + "/x.md").step.ok)
        #expect(!f.exists(f.outside + "/x.md") && asked.all.count == 2)
        #expect(await !write(no, f.dir + "/x.py").step.ok)
        #expect(await write(no, "$MAGIC_TMP/x.py").step.ok)
        #expect(await no.command("ln -s \"\(f.outside)/private.txt\" \"$MAGIC_TMP/l.txt\"").step.ok == false || asked.all.count >= 2)
        #expect(await !write(no, "$MAGIC_TMP/l.txt").step.ok || f.text(f.outside + "/private.txt") == "private")
        #expect(f.text(f.outside + "/private.txt") == "private")
        let (yes, _) = f.agent(true)
        #expect(await write(yes, f.dir + "/a.txt").step.ok)
        #expect(f.text("a.txt") == "new" && f.trashed == ["a.txt"])
    }

    @Test func readingStaysInTheFolder() async {
        let f = Fixture()
        let (a, asked) = f.agent(false)
        func read(_ p: String) async -> (step: Agent.Step, forModel: String) {
            await a.perform(ToolCall(id: "1", name: "read_file", arguments: jsonString(["path": p])))
        }
        #expect(await read("a.txt").forModel == "original a.txt")
        #expect(await !read(f.outside + "/private.txt").step.ok)
        #expect(asked.all.count == 1)
        #expect(await !read(NSHomeDirectory() + "/.ssh/config").step.ok)
        #expect(asked.all.count == 1)     // secrets are not even asked about
    }

    @Test func mixedAndForbiddenSteps() async {
        let f = Fixture(), before = f.snapshot
        let (a, asked) = f.agent(true)
        #expect(await a.command("brew install x && foobar a.txt").forModel.contains("step of its own"))
        #expect(await a.command("sudo rm a.txt").forModel.contains("Administrator"))
        #expect(await a.command("launchctl list; rm a.txt").forModel.contains("step of its own"))
        #expect(asked.all.isEmpty && f.snapshot == before)
    }

    /// The model hears it when the file it was allowed to change is still the old one.
    @Test func unchangedFilesAreReported() async {
        let f = Fixture()
        let (a, _) = f.agent(true)
        #expect(await a.command("cp a.txt copy.txt", changes: ["a.txt"]).forModel.contains("did NOT change"))
        #expect(await !a.command("echo x > a.txt").forModel.contains("did NOT change"))
    }

    @Test func sameNamesAreToldApart() {
        let r = Risk.Reason(.move, "", targets: ["/x/A/a.txt", "/x/B/a.txt", "/x/B/a.txt", "/x/B/c.txt"])
        let t = Phrases("en").fact(r)
        #expect(t.contains("“A/a.txt”, “B/a.txt”, “c.txt”") && t.components(separatedBy: "B/a.txt").count == 2, "\(t)")
        #expect(Phrases("en").fact(Risk.Reason(.delete, "", targets: ["/x/A/Small/a.txt"]), in: "/x/A") == "Delete “Small/a.txt”.")
    }

    @Test func pipGoesToTheAppsOwnPython() async {
        let f = Fixture()
        let (a, asked) = f.agent(true)
        for c in ["pip install img2pdf", "ls && python3 -m pip install x"] { #expect(await a.command(c).forModel.contains("$MAGIC_VENV/bin/pip")) }
        #expect(asked.all.isEmpty)
    }

    @Test func aModelThatRepeatsItselfIsStopped() async throws {
        let f = Fixture()
        let s = try await StubServer([StubServer.call("run_command", ["command": "ls missing"])])
        let a = Agent(items: [URL(fileURLWithPath: f.dir + "/a.txt")], workspace: f.workspace, connection: Connection(provider: .compatible, address: s.address, model: "m") { "" },
                      language: "en", handlers: .init(ask: { _ in false }, event: { _ in }))
        let out = try await a.run("go")
        #expect(out.problem?.contains("repeating") == true && s.requests.count == 5)
        #expect(String(decoding: s.requests[2].body, as: UTF8.self).contains("already ran exactly this"))
    }

    @Test func pickedFolder() async {
        let f = Fixture()
        let (a, asked) = f.agent(false, items: [""])
        #expect(await a.command("zip -qr \"../Work folder.zip\" .").step.ok)
        #expect(f.exists(f.dir + ".zip") && asked.all.isEmpty)
        #expect(await a.command("ls").forModel.contains("a.txt"))
    }

    @Test func addresses() {
        #expect(Connection.normalized("localhost:11434") == "http://localhost:11434/v1")
        #expect(Connection.normalized("http://192.168.1.5:8080/v1/chat/completions") == "http://192.168.1.5:8080/v1")
        #expect(Connection.normalized("models.example.com/api/v1/") == "https://models.example.com/api/v1")
        #expect(Connection.isThisMac("127.0.0.1:1234") && !Connection.isThisMac("192.168.1.5"))
        #expect(Connection.sendsKeyInClear("http://192.168.1.5:8080") && !Connection.sendsKeyInClear("https://x.y"))
    }

    @Test func callsWrittenAsText() {
        #expect(ChatConversation.leakedCall("<tool_call>{\"name\":\"run_command\",\"arguments\":{\"command\":\"ls\"}}</tool_call>")?.arguments == "{\"command\":\"ls\"}")
        #expect(ChatConversation.leakedCall("<function=run_command><parameter=command>\nls\n</parameter></function>")?.name == "run_command")
        #expect(ChatConversation.withoutThinking("<think>a</think>b") == "b" && ChatConversation.withoutThinking("a</think>b") == "b")
    }
}
