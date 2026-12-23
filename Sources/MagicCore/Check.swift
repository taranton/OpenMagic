import AVFoundation
import Foundation
import ImageIO
import PDFKit

/// Looks at finished files, so that "done" from the model is not taken on trust: does the file open,
/// and how long is it.
enum Check {
    static let video: Set<String> = ["mp4", "mov", "m4v"]
    static let sound: Set<String> = ["m4a", "mp3", "wav", "aac", "aif", "aiff"]
    private static let zipped: Set<String> = ["docx", "xlsx", "pptx", "odt", "ods", "epub", "zip"]
    private static let pictures: Set<String> = ["jpg", "jpeg", "png", "heic", "gif", "tif", "tiff", "webp", "avif"]

    static func ext(_ p: String) -> String { (p as NSString).pathExtension.lowercased() }

    /// Seconds, or nil when macOS cannot play the file.
    static func length(_ p: String) async -> Double? {
        guard video.contains(ext(p)) || sound.contains(ext(p)) else { return nil }
        guard let d = try? await AVURLAsset(url: URL(fileURLWithPath: p)).load(.duration).seconds, d.isFinite, d > 0 else { return nil }
        return d
    }

    /// True when a file of a known type cannot be opened. Types the app does not know are never broken.
    static func isBroken(_ p: String) async -> Bool {
        let e = ext(p)
        let known = zipped.contains(e) || pictures.contains(e) || video.contains(e) || sound.contains(e) || e == "pdf"
        guard known, let kind = Paths.kind(p), kind != .folder else { return false }
        if Paths.size(p) == 0 { return true }
        if zipped.contains(e) { return !isZip(p) }
        if e == "pdf" { return PDFDocument(url: URL(fileURLWithPath: p)) == nil }
        if pictures.contains(e) {
            guard let s = CGImageSourceCreateWithURL(URL(fileURLWithPath: p) as CFURL, nil) else { return true }
            return CGImageSourceGetCount(s) == 0
        }
        return await length(p) == nil
    }

    /// Begins like a zip archive and has its table of contents at the end.
    private static func isZip(_ p: String) -> Bool {
        guard let f = FileHandle(forReadingAtPath: p) else { return true }      // not readable is not broken
        defer { try? f.close() }
        guard (try? f.read(upToCount: 2)) == Data("PK".utf8), let end = try? f.seekToEnd() else { return false }
        try? f.seek(toOffset: end > 66_000 ? end - 66_000 : 0)
        let tail = (try? f.readToEnd()) ?? Data()
        return tail.range(of: Data([0x50, 0x4B, 5, 6]), options: .backwards) != nil
    }

    static func seconds(_ d: Double) -> String { d < 60 ? String(format: "%.1f s", d) : String(format: "%d:%02d:%02d", Int(d) / 3600, Int(d) / 60 % 60, Int(d) % 60) }

    /// The user wants files one after another in one file (not a picture in a picture).
    static func wantsJoining(_ text: String) -> Bool {
        func has(_ re: String) -> Bool { text.range(of: re, options: [.regularExpression, .caseInsensitive]) != nil }
        return has(#"\b(join|merge|combine|concat|stitch|glue)|склей|склеї|склеит|з.?[єе]дна|об.?[єе]дна|объедин|соедин"#)
            && !has(#"side.by.side|overlay|picture.in|split.?screen|on top|corner|поруч|поряд|рядом|поверх|накла|кут|угл|угол"#)
    }
}
