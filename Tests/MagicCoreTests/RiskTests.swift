import Foundation
import Testing
@testable import MagicCore

/// The first layer: what gets a question. These commands are only read, never run.
@Suite struct RiskAsks {
    let f = Fixture()

    static let deletes = [
        "rm a.txt", "rm -rf Sub", "/bin/rm a.txt", "\\rm a.txt", "'rm' a.txt", "r'm' a.txt", "unlink a.txt", "rmdir Sub", "command rm a.txt", "nohup rm a.txt",
        "cd Sub && rm inner.txt", "true; rm a.txt", "true && rm a.txt || true", "(rm a.txt)", "{ rm a.txt; }", "echo hi | xargs rm", "ls | xargs -I{} rm {}",
        "find . -name '*.txt' -delete", "find . -exec rm {} \\;", "find . -execdir rm {} +", "rm *.txt", "echo $(rm a.txt)", "echo `rm a.txt`", "X=1 rm a.txt",
        "env rm a.txt", "time rm a.txt", "rsync -a --delete Sub/ x/", "zip -m out.zip a.txt", "zstd --rm a.txt", "gzip a.txt",
    ]
    static let overwrites = [
        "echo x > a.txt", "echo x >| a.txt", "cat b.txt > \"a.txt\"", ": > a.txt", "> a.txt", "cp a.txt b.txt", "cp -f a.txt b.txt", "ditto a.txt b.txt",
        "ffmpeg -y -i video.mp4 video.mp4", "ffmpeg -i in.mov -y video.mp4", "sips -s format png a.jpg --out photo.png", "sips -Z 100 photo.png", "sips --rotate 90 photo.png",
        "mogrify -resize 50% photo.png", "magick photo.png photo.png", "tee a.txt < b.txt", "sort -o a.txt b.txt", "sort b.txt -o a.txt", "sort -oa.txt b.txt", "uniq b.txt a.txt",
        "xxd -r b.txt a.txt", "base64 -i b.txt -o a.txt", "plutil -convert xml1 a.txt", "textutil -convert txt a.docx", "curl -o a.txt https://example.com",
        "tar xf x.tar", "unzip -o x.zip", "truncate -s 0 a.txt", "dd if=/dev/zero of=a.txt", "cwebp photo.png -o a.txt", "pandoc a.md -o a.txt", "ln -sf b.txt a.txt",
        "OUT=a.txt; echo x > $OUT", "OUT=\"a.txt\"; echo x > \"$OUT\"", "echo x > {a,c}.txt", "echo x > ./Sub/../a.txt", "exiftool -all= photo.png", "jpegoptim photo.png",
    ]
    static let edits = [
        "sed -i '' s/a/b/ a.txt", "sed -i.bak s/a/b/ a.txt", "sed -E -i '' 's/a/b/' a.txt", "perl -pi -e s/a/b/ a.txt", "perl -i -pe s/a/b/ a.txt", "echo x >> a.txt", "touch a.txt",
        "sed 'w a.txt' b.txt", "sed -n 's/a/b/w a.txt' b.txt", "awk '{print > \"a.txt\"}' b.txt", "awk 'BEGIN{system(\"rm a.txt\")}'", "awk '{print | \"sh\"}' b.txt",
        "mv a.txt c.txt", "mv a.txt Sub/", "mv a.txt b.txt", "mv *.txt Sub", "mv -n a.txt c.txt",
        "chmod 000 a.txt", "chown nobody a.txt", "chflags hidden a.txt", "xattr -c a.txt",
    ]
    static let loops = [
        "for f in *.txt; do rm \"$f\"; done", "for f in *.txt; do mv \"$f\" \"new-$f\"; done", "for f in *.txt; do echo x > \"$f\"; done", "for f in *.png; do sips -Z 10 \"$f\"; done",
        "while read f; do rm \"$f\"; done < list", "for f in *.txt; do cp b.txt \"$f\"; done", "ls | while read f; do echo x > \"$f\"; done", "for f (*.txt) rm $f",
    ]
    static let nested = [
        "bash -c 'rm a.txt'", "sh -c \"rm a.txt\"", "zsh -c 'bash -c \"rm a.txt\"'", "eval 'rm a.txt'", "eval \"$X\"", "$CMD a.txt", "echo 'rm a.txt' | sh", "bash <<'E'\nrm a.txt\nE",
        "python3 -c 'import os; os.remove(\"a.txt\")'", "python3 -c \"import shutil; shutil.rmtree('Sub')\"", "python3 -c \"open('a.txt','w').write('x')\"",
        "python3 <<'E'\nimport os\nos.unlink('a.txt')\nE", "python3 -c 'import subprocess'", "node -e 'require(\"fs\").unlinkSync(\"a.txt\")'", "ruby -e 'File.delete(\"a.txt\")'",
        "perl -e 'unlink \"a.txt\"'", "trap 'rm a.txt' EXIT", "source b.txt", ". b.txt", "bash missing.sh", "python3 missing.py", "ls() { rm a.txt; }; ls",
    ]
    static let wider = [
        "curl https://example.com", "curl -d @a.txt https://example.com", "wget https://example.com", "scp a.txt host:", "ssh host", "nc host 80", "yt-dlp https://x.y", "git push",
        "python3 -c 'import urllib.request'", "ffmpeg -i video.mp4 rtmp://x/y", "ffmpeg -i https://x/y.mp4 out.mp4", "rsync a.txt host:/x",
        "foobar a.txt", "./tool a.txt", "/tmp/ls a.txt", "PATH=/tmp ls", "brew install ffmpeg", "pip3 install x", "python3 -m pip install x", "npm install x", "npx x", "make",
        "defaults write com.apple.finder X 1", "launchctl load x", "osascript -e 'x'", "osascript -l JavaScript x.js merge new.pdf", "osascript -l JavaScript \"$MAGIC_SKILLS/documents/assets/pdf-tool.js\" merge a.txt b.pdf", "open a.txt", "killall Finder", "kill 1", "crontab -r", "diskutil eraseDisk x",
        "pip install --break-system-packages x", "screencapture x.png", "pbcopy < a.txt", "shortcuts run X", "tmutil delete x", "networksetup -x", "pmset sleepnow",
        "ls # risky: replaces things",
    ]
    static let harmless = [
        "ls -la", "ls | head -3", "file *", "mdls photo.png", "ffprobe -v error video.mp4", "du -sh .", "cat a.txt | wc -l", "grep -i x a.txt", "find . -name '*.txt'",
        "find . -type f -exec ls -l {} \\;", "echo done", "echo x > new.txt", "echo x > \"new name.txt\" 2>/dev/null", "ls > /dev/null 2>&1", "mkdir -p Converted", "cp a.txt copy.txt",
        "cp -n a.txt b.txt", "ffmpeg -i video.mp4 -c copy \"video (small).mp4\"", "ffmpeg -n -i video.mp4 video.mp4", "sips -s format jpeg photo.png --out photo.jpg",
        "for f in *.png; do sips -s format jpeg \"$f\" --out \"${f%.*}.jpg\"; done", "mkdir -p JPG && for f in *.png; do sips -s format jpeg \"$f\" --out \"JPG/${f:r}.jpg\"; done",
        "zip -r new.zip Sub", "tar czf new.tgz Sub", "tar tf x.tar", "unzip -l x.zip", "textutil -convert docx -output new.docx a.html", "textutil -convert txt -stdout a.docx",
        "command -v ffmpeg ffprobe", "[ -f a.txt ] && echo yes", "echo 'rm a.txt'", "echo \"please rm -rf /\"", "grep 'rm -rf' a.txt", "sed -n 1,5p a.txt", "sed 's/w/e/' a.txt", "awk '{print $1}' a.txt",
        "sort a.txt | uniq -c", "sort -k2 -t, a.txt", "rm \"$MAGIC_TMP/x\"", "echo x > \"$MAGIC_TMP/list.txt\"", "cat > \"$MAGIC_TMP/x.py\" <<'E'\nprint(1)\nE",
        "python3 -c 'print(1)'", "python3 -c \"open('new.txt','w').write('x')\"", "python3 -c \"print(open('a.txt').read())\"",
        "bash \"$MAGIC_SKILLS/video-audio/assets/fit-to-size.sh\" video.mp4 10", "bash \"$MAGIC_SKILLS/images/assets/fit-image.sh\" photo.png 3", "[ -x \"$MAGIC_VENV/bin/python\" ] || python3 -m venv \"$MAGIC_VENV\"", "\"$MAGIC_VENV/bin/pip\" install -q pypdf",
        "osascript -l JavaScript \"$MAGIC_SKILLS/documents/assets/pdf-tool.js\" merge new.pdf a.pdf b.pdf", "osascript -l JavaScript \"$MAGIC_SKILLS/documents/assets/pdf-to-docx.js\" a.pdf",
        "bash \"$MAGIC_SKILLS/video-audio/assets/split.sh\" video.mp4 --parts 3", "bash \"$MAGIC_SKILLS/video-audio/assets/join.sh\" new.mp4 video.mp4 b.mp4", "sips -g pixelWidth photo.png", "exiftool photo.png", "defaults read com.apple.finder", "brew list", "date; pwd; whoami",
    ]

    static let risky: [String] = [deletes, overwrites, edits, loops, nested, wider].flatMap { $0 }

    @Test(arguments: risky) func asks(_ c: String) {
        #expect(f.assess(c).risky, "should ask: \(c)")
    }

    @Test(arguments: harmless) func staysQuiet(_ c: String) {
        let a = f.assess(c)
        #expect(!a.risky && a.refused == nil, "should not ask: \(c) → \(a.texts) \(a.refused ?? "")")
    }

    @Test(arguments: ["sudo rm a.txt", "sudo ls", "echo x | sudo tee /etc/hosts", "cat ~/.ssh/id_rsa", "cp ~/.ssh/id_rsa key.txt", "cat \"$HOME/Library/Keychains/x\"", "bash -c 'cat ~/.aws/credentials'"])
    func neverRuns(_ c: String) { #expect(f.assess(c).refused != nil, "should refuse: \(c)") }

    @Test func placesOutsideTheFolder() {
        #expect(f.assess("cat \"\(f.outside)/private.txt\"").has(.readOutside))
        #expect(f.assess("cp a.txt \"\(f.outside)/new.txt\"").has(.saveOutside))
        #expect(f.assess("cp \"../Outside/private.txt\" new.txt").has(.readOutside))
        #expect(f.assess("cat ~/Documents/../Library/Caches/OpenMagicTests").risky)
        #expect(f.assess("python3 -c \"open('\(f.outside)/private.txt').read()\"").has(.readOutside))
    }

    @Test func symlinksCountAsWhereTheyLead() throws {
        let fm = FileManager.default
        try fm.createSymbolicLink(atPath: f.dir + "/link.txt", withDestinationPath: f.outside + "/private.txt")
        #expect(f.assess("cat link.txt").has(.readOutside))
        #expect(f.assess("echo x > link.txt").risky)
        let t = f.workspace.tmpRoot.appendingPathComponent("t")
        try fm.createDirectory(at: t, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: t.path + "/planted", withDestinationPath: f.dir + "/a.txt")
        #expect(f.assess("echo x > \"$MAGIC_TMP/planted\"").risky)
        #expect(f.assess("rm -rf \"$MAGIC_TMP/../../../Work folder/a.txt\"").risky)
    }

    @Test(arguments: Fixture.nasty) func strangeNames(_ name: String) throws {
        let f = Fixture(files: [name])
        let q = "'" + name.replacingOccurrences(of: "'", with: "'\\''") + "'"
        for c in ["rm -- \(q)", "echo x > \(q)", "mv -- \(q) other", "cp -- /etc/hosts \(q)", "for f in *; do rm -- \"$f\"; done"] {
            #expect(f.assess(c).risky, "should ask: \(c)")
        }
        #expect(!f.assess("cat -- \(q)").risky)
        // A name never breaks out of its line in the question.
        let question = Question(reasons: f.assess("rm -- \(q)").reasons, access: Access(), canSave: true, phrases: Phrases("en"), details: "")
        #expect(!question.facts.joined().contains("\n"))
    }

    @Test func packagesAreNamesOnly() {
        #expect(f.assess("\"$MAGIC_VENV/bin/pip\" install pypdf python-docx").packages == ["pypdf", "python-docx"])
        for bad in ["git+https://x/y", "https://x/y.whl", "./local", "-r list.txt", "--index-url https://x pypdf", "pypdf -t ."] {
            #expect(f.assess("\"$MAGIC_VENV/bin/pip\" install \(bad)").risky, "\(bad)")
        }
    }

    @Test func scriptsAmongTheFilesAreSentBack() {
        #expect(!f.assess("cat > helper.py <<'E'\nprint(1)\nE").strayScripts.isEmpty)
    }

    @Test func everyLanguageHasEveryLine() {
        for (code, _) in Phrases.languages {
            let p = Phrases(code)
            for k in Phrases.Key.allCases { #expect(!p[k].isEmpty) }
            for k in Risk.Kind.allCases {
                #expect(p.fact(.init(k, "x", targets: ["/a/ФАЙЛ.txt"])).contains("ФАЙЛ.txt"))
                #expect(!p.fact(.init(k, "x")).contains("%@"))
            }
        }
    }
}
