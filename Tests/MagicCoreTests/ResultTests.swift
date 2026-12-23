import AppKit
import Foundation
import PDFKit
import Testing
import TestSupport
@testable import MagicCore

/// PDF into Word, splitting and joining with the bundled scripts, and the app's own look at results.
@Suite struct ResultTests {
    static let hasFFmpeg = Shell.userPath.split(separator: ":").contains { FileManager.default.isExecutableFile(atPath: $0 + "/ffmpeg") }

    /// A plain sound file of this many seconds.
    static func wav(_ path: String, _ seconds: Double) throws {
        let rate = 8000, n = Int(Double(rate) * seconds) * 2
        func le(_ v: Int, _ bytes: Int) -> Data { Data((0..<bytes).map { UInt8(v >> (8 * $0) & 255) }) }
        var d = Data("RIFF".utf8) + le(36 + n, 4) + Data("WAVEfmt ".utf8) + le(16, 4) + le(1, 2) + le(1, 2)
        d += le(rate, 4) + le(rate * 2, 4) + le(2, 2) + le(16, 2) + Data("data".utf8) + le(n, 4) + Data(count: n)
        try d.write(to: URL(fileURLWithPath: path))
    }

    static func pdf(_ path: String, _ text: String) throws {
        var box = CGRect(x: 0, y: 0, width: 500, height: 700)
        let c = try #require(CGContext(URL(fileURLWithPath: path) as CFURL, mediaBox: &box, nil))
        c.beginPDFPage(nil)
        let s = NSAttributedString(string: text, attributes: [.font: NSFont(name: "Helvetica", size: 13)!])
        let frame = CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(s), CFRange(), CGPath(rect: box.insetBy(dx: 50, dy: 50), transform: nil), nil)
        CTFrameDraw(frame, c); c.endPDFPage(); c.closePDF()
    }

    @Test func pdfIntoWord() async throws {
        let f = Fixture()
        let long = "Цей абзац довший за один рядок на сторінці, тож у файлі Word він має знову стати одним абзацом, а не трьома окремими рядками."
        try Self.pdf(f.dir + "/Договір it's.pdf", "Service agreement\n" + long + "\n1. First point\n2. Second point")
        let (a, asked) = f.agent(false)
        let c = "osascript -l JavaScript \"$MAGIC_SKILLS/documents/assets/pdf-to-docx.js\" \"Договір it's.pdf\""
        let r = await a.command(c)
        #expect(r.step.ok && r.forModel.contains("OUTPUT=") && !r.forModel.contains("cannot be opened"), "\(r.forModel)")
        #expect(await !Check.isBroken(f.dir + "/Договір it's.docx"))
        let t = await a.command("textutil -convert txt -stdout \"Договір it's.docx\"").forModel
        #expect(t.contains(long) && t.contains("\n1. First point\n2. Second point"), "\(t)")
        // A second time: another name, the first file stays.
        #expect(await a.command(c).step.ok)
        #expect(f.exists("Договір it's 2.docx") && asked.all.isEmpty)
        #expect(await !a.command("osascript -l JavaScript \"$MAGIC_SKILLS/documents/assets/pdf-to-docx.js\" a.txt").step.ok)
    }

    @Test(.enabled(if: hasFFmpeg)) func splitAndJoin() async throws {
        let f = Fixture()
        try Self.wav(f.dir + "/it's 100%.wav", 9); try Self.wav(f.dir + "/b.wav", 4)
        let (a, asked) = f.agent(false)
        let ff = "ffmpeg -v error -f lavfi -i testsrc=size=320x240:rate=25:duration="
        #expect(await a.command(ff + "9 -c:v libx264 long.mp4").step.ok)
        #expect(await a.command(ff + "4 -vf scale=640:360 -c:v libx264 other.mov").step.ok)
        for (n, ext, how) in [("it's 100%.wav", "wav", "--parts 3"), ("long.mp4", "mp4", "--every=3")] {
            let r = await a.command("bash \"$MAGIC_SKILLS/video-audio/assets/split.sh\" \"\(n)\" \(how)")
            let dir = f.dir + "/\((n as NSString).deletingPathExtension) (3 parts)"
            let parts = Paths.entries(dir).filter { !$0.hasPrefix(".") }.sorted()
            #expect(r.step.ok && parts.count == 3 && r.forModel.contains("length of the new files"), "\(r.forModel)")
            for p in parts {
                let d = await Check.length(dir + "/" + p) ?? 0
                #expect(Check.ext(p) == ext && abs(d - 3) < 0.2, "\(p) \(d)")
            }
        }
        // A bare number is not guessed: the message names the option.
        let bare = await a.command("bash \"$MAGIC_SKILLS/video-audio/assets/split.sh\" long.mp4 3")
        #expect(!bare.step.ok && bare.forModel.contains("\"long.mp4\" --parts 3"), "\(bare.forModel)")
        let j = "bash \"$MAGIC_SKILLS/video-audio/assets/join.sh\" "
        for (args, out, want) in [("\"All.wav\" \"it's 100%.wav\" b.wav", "All.wav", 13.0), ("All.mp4 long.mp4 other.mov", "All.mp4", 13), ("long.mp4 long.mp4 other.mov", "long (joined).mp4", 22)] {
            let r = await a.command(j + args)
            #expect(r.step.ok, "\(r.forModel)")
            let d = await Check.length(f.dir + "/" + out)
            #expect(d.map { abs($0 - want) < 0.4 } == true, "\(out) \(d ?? -1)")
        }
        #expect(await !a.command(j + "x.mp4 b.wav long.mp4").step.ok)
        #expect(!f.exists("x.mp4") && asked.all.isEmpty)
    }

    @Test func brokenResultsAreSeen() async throws {
        let f = Fixture()
        try "plain text".write(toFile: f.dir + "/x.docx", atomically: true, encoding: .utf8)
        try Self.wav(f.dir + "/s.wav", 1)
        try Self.pdf(f.dir + "/p.pdf", "x")
        for n in ["x.docx", "photo.png", "video.mp4"] { #expect(await Check.isBroken(f.dir + "/" + n), "\(n)") }
        for n in ["a.txt", "s.wav", "p.pdf", "Sub", "missing.pdf"] { #expect(await !Check.isBroken(f.dir + "/" + n), "\(n)") }
        let (a, _) = f.agent(false)
        #expect(await a.command("cp a.txt new.docx").forModel.contains("cannot be opened"))
        #expect(await a.command("zip -q new.zip a.txt").forModel.contains("cannot be opened") == false)
    }

    private func agent(_ f: Fixture, _ s: StubServer, _ items: [String]) -> Agent {
        Agent(items: items.map { URL(fileURLWithPath: f.dir + "/" + $0) }, workspace: f.workspace, connection: Connection(provider: .compatible, address: s.address, model: "m") { "" },
              language: "en", handlers: .init(ask: { _ in false }, event: { _ in }))
    }

    /// The model says "done" twice about a file that does not open: once it is sent back, then the user is told.
    @Test func doneIsNotTakenOnTrust() async throws {
        let f = Fixture()
        let s = try await StubServer([StubServer.call("run_command", ["command": "cp a.txt a.docx"]), StubServer.say("Converted."), StubServer.say("Really converted.")])
        let out = try await agent(f, s, ["a.txt"]).run("Convert to Word")
        #expect(s.requests.count == 3 && String(decoding: s.requests[2].body, as: UTF8.self).contains("the task is not done"))
        #expect(out.problem?.contains("a.docx") == true && out.problem?.contains("cannot be opened") == true)
        // Repaired in the second try: nothing to report.
        let g = Fixture()
        let t = try await StubServer([StubServer.call("run_command", ["command": "cp a.txt a.docx"]), StubServer.say("Converted."),
                                      StubServer.call("run_command", ["command": "rm a.docx && textutil -convert docx -output a.docx a.txt"]), StubServer.say("Now it is right.")])
        let good = try await agent(g, t, ["a.txt"]).run("Convert to Word")
        #expect(good.problem == nil && good.reply == "Now it is right." && good.made.count == 1)
    }

    @Test func aLostPartIsSeen() async throws {
        for (task, sent) in [("Join these into one", 3), ("Склей ці файли", 3), ("З'єднай їх в один файл", 3), ("Put one over the other, side by side: combine", 2), ("Copy the second", 2)] {
            let f = Fixture()
            try Self.wav(f.dir + "/1.wav", 6); try Self.wav(f.dir + "/2.wav", 8)
            let s = try await StubServer([StubServer.call("run_command", ["command": "cp 1.wav '1 copy.wav'; cp 2.wav all.wav"]), StubServer.say("Joined."), StubServer.say("Joined.")])
            let out = try await agent(f, s, ["1.wav", "2.wav"]).run(task)
            #expect(s.requests.count == sent && (out.problem != nil) == (sent == 3), "\(task) \(out.problem ?? "-")")
        }
    }
}
