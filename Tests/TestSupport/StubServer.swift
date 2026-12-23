import Foundation
import Network

/// A pretend model server on this Mac: gives the prepared answers in order (the last one again
/// and again) and keeps what it was asked.
public final class StubServer: @unchecked Sendable {
    public struct Request: Sendable {
        public var method: String, path: String, headers: [String: String], body: Data
        public var json: [String: Any] { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:] }
    }
    public struct Answer: Sendable {
        var status: Int, body: String, headers: [String: String]
        public init(_ body: String, status: Int = 200, headers: [String: String] = [:]) { self.status = status; self.body = body; self.headers = headers }
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "stub")
    private let lock = NSLock()
    private var answers: [Answer]
    private var seen: [Request] = []
    public var requests: [Request] { lock.withLock { seen } }
    public var address: String { "http://127.0.0.1:\(listener.port!.rawValue)/v1" }

    public init(_ answers: [Answer]) async throws {
        self.answers = answers
        let p = NWParameters.tcp
        p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: p)
        listener.newConnectionHandler = { [weak self] c in
            guard let self else { c.cancel(); return }
            c.start(queue: queue)
            read(c, Data())
        }
        await withCheckedContinuation { (k: CheckedContinuation<Void, Never>) in
            nonisolated(unsafe) var waiting = true
            listener.stateUpdateHandler = { s in if case .ready = s, waiting { waiting = false; k.resume() } }
            listener.start(queue: queue)
        }
    }
    deinit { listener.cancel() }

    private func read(_ c: NWConnection, _ sofar: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] d, _, done, error in
            guard let self else { c.cancel(); return }
            let all = sofar + (d ?? Data())
            guard let end = all.range(of: Data("\r\n\r\n".utf8)) else {
                if done || error != nil { c.cancel() } else { read(c, all) }
                return
            }
            let lines = String(decoding: all[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            var headers: [String: String] = [:]
            for l in lines.dropFirst() { if let i = l.firstIndex(of: ":") { headers[l[..<i].lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces) } }
            let body = Data(all[end.upperBound...])
            if body.count < Int(headers["content-length"] ?? "0")!, !done, error == nil { read(c, all); return }
            let first = lines[0].split(separator: " ").map(String.init)
            let a: Answer = lock.withLock {
                self.seen.append(Request(method: first[0], path: first[1], headers: headers, body: body))
                return self.answers.count > 1 ? self.answers.removeFirst() : self.answers[0]
            }
            var out = "HTTP/1.1 \(a.status) X\r\nContent-Length: \(a.body.utf8.count)\r\nConnection: close\r\n"
            for (k, v) in a.headers { out += "\(k): \(v)\r\n" }
            c.send(content: Data((out + "\r\n" + a.body).utf8), completion: .contentProcessed { _ in c.cancel() })
        }
    }

    // Ready-made answers in the chat/completions format.
    public static func say(_ text: String) -> Answer {
        Answer(json(["choices": [["message": ["role": "assistant", "content": text], "finish_reason": "stop"]]]))
    }
    public static func call(_ tool: String, _ args: [String: Any]) -> Answer {
        Answer(json(["choices": [["message": ["role": "assistant", "content": "", "tool_calls": [["id": "c1", "type": "function", "function": ["name": tool, "arguments": json(args)]]]],
                                  "finish_reason": "tool_calls"]]]))
    }
    public static func json(_ o: Any) -> String { String(decoding: try! JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self) }
}
