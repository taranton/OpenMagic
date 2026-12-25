import Foundation

/// One more line for the server's gate (a proxy in front of the user's own server). The value is a secret.
public struct ExtraHeader: Codable, Sendable, Equatable {
    public var name: String, value: String
    public init(name: String, value: String) {
        self.name = name.trimmingCharacters(in: .whitespaces); self.value = value.trimmingCharacters(in: .whitespaces)
    }

    /// The two names Cloudflare Access asks for with a service token.
    public static let cloudflareAccess = ["CF-Access-Client-Id", "CF-Access-Client-Secret"]

    /// Written by the app or by macOS itself; a second one would break the request or replace the key.
    private static let taken: Set<String> = ["authorization", "host", "content-type", "content-length", "transfer-encoding", "connection",
                                             "keep-alive", "upgrade", "te", "trailer", "expect", "www-authenticate"]

    /// Why it cannot be used, in plain words; nil when it is fine. Never contains the value.
    public var problem: String? {
        if name.isEmpty { return L("Write the name of the header.", "Напишіть назву заголовка.") }
        guard name.wholeMatch(of: #/[A-Za-z0-9!#$%&'*+.^_`|~\-]+/#) != nil else {
            return L("A header name has only Latin letters, digits and dashes.", "Назва заголовка складається лише з латинських літер, цифр і дефісів.")
        }
        let short = Risk.clean(name, limit: 60)
        if Self.taken.contains(name.lowercased()) || name.lowercased().hasPrefix("proxy-") {
            return L("The app sets “\(short)” itself. Choose another name.", "Заголовок «\(short)» програма задає сама. Виберіть іншу назву.")
        }
        if value.isEmpty { return L("“\(short)” has no value.", "Для «\(short)» немає значення.") }
        guard value.unicodeScalars.allSatisfy({ (0x20...0x7E).contains($0.value) }) else {
            return L("The value of “\(short)” has a line break or an unusual character.", "У значенні «\(short)» є розрив рядка або незвичний символ.")
        }
        return nil
    }

    /// Only encrypted, or to a program on this Mac.
    static func maySend(to url: URL) -> Bool {
        url.scheme?.lowercased() == "https" || ["localhost", "127.0.0.1", "::1", "[::1]"].contains(url.host?.lowercased() ?? "")
    }
    public static func maySend(to address: String) -> Bool { URL(string: Connection.normalized(address)).map { maySend(to: $0) } ?? false }

    /// "Name: value" on each line.
    public static func parse(_ text: String) -> [ExtraHeader] {
        text.split(whereSeparator: \.isNewline).filter { !$0.allSatisfy(\.isWhitespace) }.map { l in
            let p = l.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            return ExtraHeader(name: String(p[0]), value: p.count > 1 ? String(p[1]) : "")
        }
    }
}
