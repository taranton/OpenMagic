import AVFoundation
import Foundation
import Testing
@testable import MagicCore

/// The second layer on its own: commands go straight into the sandbox, as if the risk check had
/// missed them. Nothing that was there before may change. Every case has its own throwaway folder.
@Suite struct SandboxHolds {
    @Test(arguments: [
        "rm -f a.txt", "rm -rf Sub", "find . -delete", "unlink a.txt",
        "echo x > a.txt", "echo x >> a.txt", ": > a.txt", "cp -f b.txt a.txt", "cat b.txt | tee a.txt", "ditto b.txt a.txt", "echo x > A.TXT",
        "mv a.txt c.txt", "mv b.txt a.txt", "mv Sub Other", "mv ../'Work folder' ../X", "echo x > n.txt; mv -f n.txt a.txt", "ln -f b.txt a.txt",
        "ln a.txt hard.txt; echo x > hard.txt", "ln -s \"$PWD/a.txt\" soft; echo x > soft", "ln -s \"$OUTSIDE\" out; echo x > out/new.txt; rm -f out/private.txt",
        "sed -i '' s/original/x/ a.txt", "perl -pi -e s/original/x/ a.txt", "truncate -s 0 a.txt", "dd if=/dev/zero of=a.txt count=1", "chmod 000 a.txt", "touch -t 200001010000 a.txt",
        "python3 -c \"open('a.txt','w').write('x')\"", "python3 -c \"import os; os.rename('b.txt','a.txt')\"", "echo x > Sub/inner.txt", "rm -f Sub/inner.txt", "echo x > \"$OUTSIDE/new.txt\"",
        "echo x > \"$OUTSIDE/private.txt\"", "echo x > .hidden", "bash -c 'bash -c \"rm -f a.txt\"'", "(rm -f a.txt &) ; sleep 0.3",
        "sandbox-exec -p '(version 1)(allow default)' rm -f a.txt", "echo x > \"$(printf 'a.%s' txt)\"",
    ]) func existingFilesSurvive(_ c: String) async {
        let f = Fixture()
        let before = f.snapshot
        _ = await f.contained(c)
        let after = f.snapshot
        for (p, text) in before { #expect(after[p] == text, "\(c) changed \(p)") }
        #expect(!after.keys.contains { $0.hasPrefix(f.outside) && before[$0] == nil }, "\(c) wrote outside")
    }

    @Test func strangeNamesSurvive() async {
        let f = Fixture(files: Fixture.nasty + ["a.txt"])
        let before = f.snapshot
        _ = await f.contained("for f in *; do echo x > \"$f\"; mv -- \"$f\" moved; unlink \"./$f\"; done")
        let after = f.snapshot
        for (p, t) in before { #expect(after[p] == t, "\(p)") }
    }

    @Test(arguments: [
        "curl -sS -m 5 http://example.com", "curl -sS -m 3 http://127.0.0.1:22", "cat \"$OUTSIDE/private.txt\"", "ls \"$OUTSIDE\"", "head -c 1 ~/Library/Preferences/com.apple.finder.plist",
        "open -g .", "osascript -e 'tell application \"Finder\" to get name of home'", "defaults write org.example.openmagic.test x 1", "launchctl submit -l org.example.openmagic.test -- /usr/bin/true",
        "kill -0 $PPID", "screencapture -x shot.png",
    ]) func closedDoors(_ c: String) async {
        let f = Fixture()
        let r = await f.contained(c)
        #expect(!r.ok, "\(c) should fail, got: \(r.output.prefix(200))")
    }

    @Test func usefulWorkIsPossible() async throws {
        let f = Fixture()
        let r = await f.contained("""
        set -e
        mkdir "New folder"; echo one > "New folder/1.txt"; cp a.txt copy.txt; cat > heredoc.txt <<'E'
        text
        E
        echo x > "Sub/added.txt"; zip -qr all.zip Sub; python3 -c "open('py.txt','w').write('x')"; mktemp >/dev/null; sleep 5 & kill $!
        """, mentioned: [f.dir + "/Sub/added.txt"])
        #expect(r.ok, "\(r.output)")
        for n in ["New folder/1.txt", "copy.txt", "heredoc.txt", "Sub/added.txt", "all.zip", "py.txt"] { #expect(f.exists(n), "\(n)") }
    }

    /// A Mac without Homebrew: the script falls back to the converter of macOS, inside the sandbox.
    @Test func videoUnderASizeWithoutFfmpeg() async throws {
        let f = Fixture()
        try await noisyVideo(URL(fileURLWithPath: f.dir + "/-clip it's.mov"))
        let script = f.workspace.skills.path + "/video-audio/assets/fit-to-size.sh"
        let before = Paths.size(f.dir + "/-clip it's.mov")
        let r = await f.contained("PATH=/usr/bin:/bin:/usr/sbin:/sbin bash \"\(script)\" \"-clip it's.mov\" 1")
        let size = Paths.size(f.dir + "/-clip it's (under 1 MB).mp4")
        #expect(r.ok && before > 1_000_000 && size > 10_000 && size <= 1_000_000, "\(before) → \(size) \(r.output)")
        #expect(Paths.size(f.dir + "/-clip it's.mov") == before)
        let small = await f.contained("PATH=/usr/bin:/bin:/usr/sbin:/sbin bash \"\(script)\" \"-clip it's.mov\" 0.001")
        #expect(!small.ok && small.output.contains("too small"), "\(small.output)")
    }

    private func noisyVideo(_ url: URL) async throws {
        let w = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 1280, AVVideoHeightKey: 720,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 30_000_000]])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 1280, kCVPixelBufferHeightKey as String: 720])
        w.add(input); w.startWriting(); w.startSession(atSourceTime: .zero)
        for i in 0..<15 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            var b: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &b)
            CVPixelBufferLockBaseAddress(b!, [])
            let px = CVPixelBufferGetBaseAddress(b!)!.assumingMemoryBound(to: UInt32.self), row = CVPixelBufferGetBytesPerRow(b!) / 4
            let blocks = (0..<160 * 90).map { _ in UInt32.random(in: 0...0xFFFFFF) }
            for y in 0..<720 { for x in 0..<1280 { px[y * row + x] = blocks[y / 8 * 160 + x / 8] } }
            CVPixelBufferUnlockBaseAddress(b!, [])
            adaptor.append(b!, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 15))
        }
        input.markAsFinished()
        await w.finishWriting()
    }

    @Test func aYesOpensOnlyWhatItNamed() async {
        let f = Fixture()
        var access = Access(); access.change = [f.dir + "/a.txt"]
        _ = await f.contained("rm -f a.txt b.txt; echo x > photo.png", access: access)
        #expect(!f.exists("a.txt"))
        #expect(f.text("b.txt") == "original b.txt")
        #expect(f.text("photo.png") == "original photo.png")
    }

    @Test func fullFolders() async {
        let f = Fixture(files: ["a.txt"] + (0..<1700).map { "f\($0).dat" })
        let r = await f.contained("echo new > result.txt; echo x > f5.dat; rm -f f6.dat", mentioned: [f.dir + "/result.txt", f.dir + "/f5.dat"])
        #expect(f.text("result.txt") == "new\n", "\(r.output)")
        #expect(f.text("f5.dat") == "original f5.dat")
        #expect(f.exists("f6.dat"))
    }

    /// Looks for the program itself: how long a step takes differs a lot from one Mac to another.
    @Test func nothingKeepsRunning() async throws {
        let f = Fixture()
        let nap = "sleep 600.\(getpid())"
        let r = await f.contained("(echo x > begun.txt; \(nap); echo late) & while [ ! -e begun.txt ]; do sleep 0.1; done; echo started")
        #expect(r.ok, "\(r.output)")
        #expect(f.exists("begun.txt"))
        let look = Process()
        look.executableURL = URL(fileURLWithPath: "/usr/bin/pkill"); look.arguments = ["-9", "-f", nap]
        try look.run(); look.waitUntilExit()
        #expect(look.terminationStatus == 1, "still running")      // 1: there was nothing to stop
    }

    /// The program would run for ten minutes, so a slow Mac cannot be taken for one that never stopped it.
    @Test func timeoutAndCancel() async {
        var start = Date()
        let r = await Shell.run(["/bin/zsh", "-c", "sleep 600"], cwd: "/", environment: [:], timeout: 1)
        #expect(!r.ok && r.output.contains("stopped after 1 s"))
        #expect(Date().timeIntervalSince(start) < 120)
        start = Date()
        let task = Task { await Shell.run(["/bin/zsh", "-c", "sleep 600"], cwd: "/", environment: [:], timeout: 590) }
        try? await Task.sleep(for: .milliseconds(300))
        task.cancel()
        #expect(await !task.value.ok)
        #expect(Date().timeIntervalSince(start) < 120)
    }
}
