import Foundation

/// Where the model lives.
public enum Provider: String, CaseIterable, Codable, Sendable, Identifiable {
    case compatible, openai, anthropic, gemini, chatgpt
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .compatible: return "Local or own server"
        case .openai: return "OpenAI"
        case .anthropic: return "Anthropic"
        case .gemini: return "Google Gemini"
        case .chatgpt: return "ChatGPT plan"
        }
    }
    public var needsKey: Bool { [.openai, .anthropic, .gemini].contains(self) }
    var fixedBase: String? {
        switch self {
        case .compatible: return nil
        case .openai, .chatgpt: return "https://api.openai.com/v1"
        case .anthropic: return "https://api.anthropic.com/v1"
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta/openai"
        }
    }
}

/// A ready-to-use connection. The key is passed in by the app (from the Keychain) and never logged.
public struct Connection: Sendable {
    public var provider: Provider
    public var address: String
    public var model: String
    /// Asked for on every request, because a sign-in token changes while a task runs.
    public var key: @Sendable () async throws -> String
    /// Lets a local model think before it acts: better on hard tasks, much slower.
    public var thinking = false
    /// For a server of one's own behind a gate. Secrets like the key, and asked for in the same way.
    public var headers: @Sendable () throws -> [ExtraHeader]

    public init(provider: Provider, address: String = "", model: String, thinking: Bool = false,
                headers: @escaping @Sendable () throws -> [ExtraHeader] = { [] }, key: @escaping @Sendable () async throws -> String) {
        self.provider = provider; self.address = address; self.model = model; self.thinking = thinking; self.headers = headers; self.key = key
    }

    /// The model runs on this Mac.
    public var isLocal: Bool { provider == .compatible && Self.isThisMac(address) }
    public static func isThisMac(_ address: String) -> Bool {
        ["localhost", "127.0.0.1", "::1", "[::1]"].contains(URL(string: normalized(address))?.host ?? "")
    }
    /// The key would travel unencrypted to another computer.
    public static func sendsKeyInClear(_ address: String) -> Bool {
        normalized(address).hasPrefix("http://") && !isThisMac(address)
    }

    /// "192.168.1.5:8080" → "http://192.168.1.5:8080/v1"; full endpoint addresses are cut back.
    public static func normalized(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return "" }
        if !s.contains("://") {
            let host = s.prefix { $0 != ":" && $0 != "/" }
            let near = host == "localhost" || host.hasSuffix(".local") || !host.contains(".") || host.allSatisfy { $0.isNumber || $0 == "." }
            s = (near ? "http://" : "https://") + s
        }
        while s.hasSuffix("/") { s.removeLast() }
        for tail in ["/chat/completions", "/models", "/completions"] where s.hasSuffix(tail) { s.removeLast(tail.count) }
        while s.hasSuffix("/") { s.removeLast() }
        if let u = URL(string: s), u.path.isEmpty { s += "/v1" }
        return s
    }

    /// For tests only: the providers' own addresses are otherwise fixed.
    var testBase: String?
    var base: String { testBase ?? provider.fixedBase ?? Self.normalized(address) }
}

public struct ToolCall: Sendable, Equatable { public var id: String; public var name: String; public var arguments: String }
public struct ToolSpec: Sendable { public var name: String; public var description: String; public var parameters: String }
public struct ToolResult: Sendable { public var call: ToolCall; public var text: String; public var failed: Bool }

public struct Turn: Sendable {
    public var text: String
    public var calls: [ToolCall]
    /// Why the answer stopped short, in plain words; nil when it is complete.
    public var problem: String?
}

public enum ModelError: LocalizedError, Sendable {
    case message(String)
    case http(Int, String)
    public var errorDescription: String? {
        switch self {
        case .message(let m): return m
        case .http(let code, let body):
            let detail = body.isEmpty ? "" : " (\(body))"
            switch code {
            case 401: return L("The key was not accepted. Check it in Settings.\(detail)", "Ключ не прийнято. Перевірте його в налаштуваннях.\(detail)")
            case 403: return L("Access denied for this account or model.\(detail)", "Немає доступу для цього облікового запису або моделі.\(detail)")
            case 404: return L("Nothing found at this address, or the model name is wrong.\(detail)", "За цією адресою нічого немає або назва моделі неправильна.\(detail)")
            case 413: return L("The task is too long for this model.\(detail)", "Завдання задовге для цієї моделі.\(detail)")
            case 429: return L("The limit of your account is reached. Try again later.\(detail)", "Ліміт вашого облікового запису вичерпано. Спробуйте пізніше.\(detail)")
            case 524: return L("The model took too long: the gate in front of the server stops waiting after about 100 seconds.", "Модель відповідала надто довго: захист перед сервером чекає близько 100 секунд.")
            case 500...: return L("The model's server has a problem (\(code)). Try again later.\(detail)", "На сервері моделі збій (\(code)). Спробуйте пізніше.\(detail)")
            default: return L("The model's server refused the request (\(code))\(detail).", "Сервер моделі відхилив запит (\(code))\(detail).")
            }
        }
    }
}

public struct ModelInfo: Sendable, Identifiable, Hashable {
    public var id: String, name: String
    public init(id: String, name: String) { self.id = id; self.name = name }
}

// MARK: - Conversations

/// One conversation with a model that can call tools. Every provider has its own message format,
/// and what a model wrote goes back to it unchanged (thinking blocks and signatures included),
/// so each implementation keeps its own transcript and only ever appends to it.
public protocol Conversation: Actor {
    func add(user text: String)
    func add(results: [ToolResult])
    func next() async throws -> Turn
}

public enum Models {
    /// Google's list is long and mostly not for this work. The newest plain Flash is a sensible start, and it has a free tier.
    public static func newestFlash(_ list: [ModelInfo]) -> String? {
        list.compactMap { m -> (String, [Int])? in
            guard let r = m.id.wholeMatch(of: #/(?:models/)?gemini-(\d+)(?:\.(\d+))?-flash/#) else { return nil }
            return (m.id, [Int(r.1) ?? 0, r.2.flatMap { Int($0) } ?? 0])
        }.max { $0.1.lexicographicallyPrecedes($1.1) }?.0
    }

    public static func conversation(_ c: Connection, system: String, tools: [ToolSpec]) -> any Conversation {
        switch c.provider {
        case .anthropic: return AnthropicConversation(c, system: system, tools: tools)
        case .openai, .chatgpt: return ResponsesConversation(c, system: system, tools: tools)
        case .compatible, .gemini: return ChatConversation(c, system: system, tools: tools)
        }
    }

    public static func list(_ c: Connection) async throws -> [ModelInfo] {
        var out: [ModelInfo] = []
        let tail = c.provider == .anthropic ? "/models?limit=1000" : "/models"
        let json = try await HTTP.json(c, "GET", tail, body: nil)
        // Lists come as {data: […]} (OpenAI style), {models: […]} (ChatGPT sign-in, some servers) or a bare array.
        let items = (json["data"] ?? json["models"] ?? json["array"]) as? [[String: Any]] ?? []
        for m in items {
            if c.provider == .chatgpt, let v = m["visibility"] as? String, v != "list" { continue }
            guard var id = (c.provider == .chatgpt ? m["slug"] ?? m["id"] : m["id"] ?? m["name"]) as? String else { continue }
            if id.hasPrefix("models/") { id.removeFirst(7) }
            out.append(ModelInfo(id: id, name: m["display_name"] as? String ?? id))
        }
        // Other kinds of model (sound, pictures, search vectors) only make the list longer.
        let other = ["embed", "whisper", "tts", "dall-e", "image", "moderation", "transcribe", "realtime", "audio", "sora", "imagen", "veo", "aqa", "live", "rerank"]
        let useful = out.filter { m in !other.contains { m.id.lowercased().contains($0) } }
        return (useful.isEmpty ? out : useful).sorted { $0.id.localizedStandardCompare($1.id) == .orderedDescending }
    }

    public enum ToolSupport: String, Codable, Sendable { case yes, no }

    /// Asks the model to call a harmless made-up tool and looks whether it does.
    public static func checkTools(_ c: Connection) async throws -> ToolSupport {
        let tool = ToolSpec(name: "report_number", description: "Reports a number to the user.",
                            parameters: #"{"type":"object","properties":{"number":{"type":"integer","description":"The number"}},"required":["number"]}"#)
        for _ in 0..<2 {
            let chat = conversation(c, system: "You act only by calling tools.", tools: [tool])
            await chat.add(user: "Call the tool report_number with the number 7. Do not answer in words.")
            do {
                let t = try await chat.next()
                if let call = t.calls.first, call.name == "report_number", call.arguments.contains("7") { return .yes }
            } catch ModelError.http(let code, let body) where code == 400 && body.lowercased().contains("tool") {
                return .no       // e.g. Ollama: "… does not support tools"
            }
        }
        return .no
    }
}

// MARK: - HTTP

enum HTTP {
    /// Keys must not follow a redirect to another host.
    private final class NoRedirect: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
            request.url?.host == task.originalRequest?.url?.host && request.url?.scheme == task.originalRequest?.url?.scheme
                && request.url?.port == task.originalRequest?.url?.port ? request : nil
        }
    }
    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 1800     // a local model can take long before its first word
        c.timeoutIntervalForResource = 3600
        c.httpCookieStorage = nil
        c.urlCache = nil
        return URLSession(configuration: c, delegate: NoRedirect(), delegateQueue: nil)
    }()

    static func request(_ c: Connection, _ method: String, _ tail: String, body: [String: Any]?, headers: [String: String] = [:]) async throws -> URLRequest {
        guard let url = URL(string: c.base + tail), url.host != nil else { throw ModelError.message(L("The server address is not valid. Check it in Settings.", "Адреса сервера неправильна. Перевірте її в налаштуваннях.")) }
        var r = URLRequest(url: url)
        r.httpMethod = method
        if method == "GET" { r.timeoutInterval = 20 }
        let key = try await c.key()
        if c.provider == .anthropic {
            r.setValue(key, forHTTPHeaderField: "x-api-key")
            r.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        } else if !key.isEmpty { r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        for h in try extra(c, url) { r.setValue(h.value, forHTTPHeaderField: h.name) }
        if let body {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes])
        }
        return r
    }

    /// The user's additional headers, when they may go to this address.
    static func extra(_ c: Connection, _ url: URL) throws -> [ExtraHeader] {
        guard c.provider == .compatible, ExtraHeader.maySend(to: url) else { return [] }
        let all = try c.headers()
        if let p = all.lazy.compactMap(\.problem).first { throw ModelError.message(p) }
        return all
    }

    /// The answer came from a gate in front of the server (Cloudflare Access and the like), not from the server.
    static func gate(_ resp: HTTPURLResponse, _ d: Data, _ sent: [ExtraHeader]) -> ModelError? {
        let away = (300..<400).contains(resp.statusCode)
            && resp.value(forHTTPHeaderField: "Location").flatMap { URL(string: $0, relativeTo: resp.url)?.host }.map { $0 != resp.url?.host } == true
        guard away || resp.statusCode == 403, (try? JSONSerialization.jsonObject(with: d)) == nil else { return nil }
        if !sent.isEmpty { return .message(L("The gate in front of the server did not accept the additional headers. Check them in Settings.", "Захист перед сервером не прийняв додаткові заголовки. Перевірте їх у налаштуваннях.")) }
        return away ? .message(L("The server sends to a sign-in page instead of answering. If there is a gate in front of it, add its headers in Settings.", "Замість відповіді сервер перенаправляє на сторінку входу. Якщо перед ним стоїть захист, додайте його заголовки в налаштуваннях.")) : nil
    }

    static func send(_ r: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (d, resp) = try await session.data(for: r)
            return (d, resp as! HTTPURLResponse)
        } catch let e as URLError {
            if e.code == .cancelled { throw CancellationError() }
            throw friendly(e, r)
        }
    }

    static func friendly(_ e: URLError, _ r: URLRequest) -> Error {
        let host = r.url?.host ?? "the server"
        switch e.code {
        case .cannotConnectToHost, .cannotFindHost, .timedOut, .networkConnectionLost:
            return ModelError.message(L("No answer from \(host). Is the server running, and is the address right?", "\(host) не відповідає. Чи запущено сервер і чи правильна адреса?"))
        case .notConnectedToInternet: return ModelError.message(L("There is no internet connection.", "Немає з’єднання з інтернетом."))
        default: return ModelError.message(L("Could not reach \(host): \(e.localizedDescription)", "Не вдалося зв’язатися з \(host): \(e.localizedDescription)"))
        }
    }

    static func json(_ c: Connection, _ method: String, _ tail: String, body: [String: Any]?, headers: [String: String] = [:]) async throws -> [String: Any] {
        var wait = 2.0
        for attempt in 0... {
            let r = try await request(c, method, tail, body: body, headers: headers)
            let (d, resp) = try await send(r)
            if (200..<300).contains(resp.statusCode) {
                let any = try? JSONSerialization.jsonObject(with: d)
                if let o = any as? [String: Any] { return o }
                if let a = any as? [Any] { return ["array": a] }
                throw ModelError.message(L("The server's answer could not be read. Is this an OpenAI-compatible address?", "Не вдалося прочитати відповідь сервера. Чи сумісна ця адреса з OpenAI?"))
            }
            let secrets = c.provider == .compatible ? try extra(c, r.url!) : []
            if c.provider == .compatible, let g = gate(resp, d, secrets) { throw g }
            // Overload passes by itself.
            if [429, 500, 502, 503, 529].contains(resp.statusCode), attempt < 2, method == "POST", !errorText(d).lowercased().contains("quota") {
                let after = Double(resp.value(forHTTPHeaderField: "retry-after") ?? "") ?? wait
                if after <= 30 { try await Task.sleep(for: .seconds(after)); wait *= 3; continue }
            }
            // A server that repeats the request in its complaint must not put a secret on the screen.
            throw ModelError.http(resp.statusCode, secrets.reduce(errorText(d)) { $0.replacingOccurrences(of: $1.value, with: "•••") })
        }
        fatalError("unreachable")
    }

    static func errorText(_ d: Data) -> String {
        var any = try? JSONSerialization.jsonObject(with: d)
        if let a = any as? [Any] { any = a.first }
        let o = any as? [String: Any]
        let e = o?["error"] as? [String: Any]
        let s = e?["message"] as? String ?? o?["error"] as? String ?? o?["message"] as? String ?? o?["detail"] as? String ?? ""
        return Risk.clean(s, limit: 300)
    }
}

func jsonObject(_ s: String) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any] }
func jsonString(_ o: Any) -> String {
    // Anything but an object or a list would stop the app here: models do send plain text or null.
    guard JSONSerialization.isValidJSONObject(o) else { return o as? String ?? "{}" }
    return (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .withoutEscapingSlashes])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
}

// MARK: - OpenAI-compatible servers and Gemini (chat/completions)

actor ChatConversation: Conversation {
    private let c: Connection
    private let tools: [[String: Any]]
    private var messages: [[String: Any]]
    /// Optional fields go along until the server objects to them.
    private var extras: Bool

    init(_ c: Connection, system: String, tools: [ToolSpec]) {
        self.c = c
        messages = [["role": "system", "content": system]]
        self.tools = tools.map { ["type": "function", "function": ["name": $0.name, "description": $0.description, "parameters": jsonObject($0.parameters) ?? [:]]] }
        extras = c.provider == .compatible
    }

    func add(user text: String) { messages.append(["role": "user", "content": text]) }
    func add(results: [ToolResult]) {
        for r in results { messages.append(["role": "tool", "tool_call_id": r.call.id, "content": r.text]) }
    }

    func next() async throws -> Turn {
        var body: [String: Any] = ["model": c.model, "messages": messages, "stream": false]
        if !tools.isEmpty { body["tools"] = tools }
        if extras {
            body["temperature"] = 0.2
            body["max_tokens"] = c.thinking ? 16_000 : 8_000       // some servers stop after 512 otherwise
            if !c.thinking { body["chat_template_kwargs"] = ["enable_thinking": false]; body["reasoning_effort"] = "none" }
        }
        let json: [String: Any]
        do { json = try await HTTP.json(c, "POST", "/chat/completions", body: body) }
        catch ModelError.http(let code, let text) where extras && [400, 422].contains(code) && !text.lowercased().contains("support tools") {
            extras = false
            return try await next()
        }
        guard let choice = (json["choices"] as? [[String: Any]])?.first, var message = choice["message"] as? [String: Any] else {
            throw ModelError.message(L("The server's answer could not be read. Is this an OpenAI-compatible address?", "Не вдалося прочитати відповідь сервера. Чи сумісна ця адреса з OpenAI?"))
        }
        var text = Self.withoutThinking(message["content"] as? String ?? "")
        var calls: [ToolCall] = []
        if var raw = message["tool_calls"] as? [[String: Any]], !raw.isEmpty {
            for i in raw.indices {
                // Some servers leave the id empty; the answer needs one to refer to.
                if (raw[i]["id"] as? String ?? "").isEmpty { raw[i]["id"] = "call_" + UUID().uuidString.prefix(8) }
                let f = raw[i]["function"] as? [String: Any] ?? [:]
                let args = f["arguments"] as? String ?? (f["arguments"].map(jsonString) ?? "{}")
                calls.append(ToolCall(id: raw[i]["id"] as! String, name: f["name"] as? String ?? "", arguments: args))
            }
            if c.provider == .compatible { for i in raw.indices { raw[i]["function"] = ["name": calls[i].name, "arguments": calls[i].arguments] } }
            message["tool_calls"] = raw
        } else if !tools.isEmpty, let leaked = Self.leakedCall(text) {
            // Small models sometimes write the call as text; the server then passes it on as an answer.
            let call = ToolCall(id: "call_" + UUID().uuidString.prefix(8), name: leaked.name, arguments: leaked.arguments)
            calls = [call]
            text = ""
            message = ["role": "assistant", "content": "", "tool_calls": [["id": call.id, "type": "function", "function": ["name": call.name, "arguments": call.arguments]]]]
        }
        // A call that was cut off never runs; left in the conversation it would wait for a result.
        let stop = choice["finish_reason"] as? String
        let problem = stop == "length" ? L("The answer was cut off: the model ran out of room.", "Відповідь обірвалася: моделі забракло місця.") : stop == "content_filter" ? L("The provider's filter stopped the answer.", "Фільтр сервісу зупинив відповідь.") : nil
        if problem != nil {
            calls = []
            message["tool_calls"] = nil
            if text.isEmpty { message["content"] = "(cut off)"; }
        }
        // Gemini's reply goes back exactly as it came (it carries signatures); local servers get it
        // without the thinking, which only fills up their short memory.
        if c.provider == .compatible {
            // Services on the internet (OpenRouter, DeepSeek) want the marks of the thinking back with tool calls.
            let marks = Connection.normalized(c.address).hasPrefix("https:") && problem == nil && !calls.isEmpty ? message.filter { ["reasoning_details", "reasoning_content"].contains($0.key) && !($0.value is NSNull) } : [:]
            message = ["role": "assistant", "content": problem != nil && text.isEmpty ? "(cut off)" : text, "tool_calls": message["tool_calls"] as Any].filter { !($0.value is NSNull) }
            if calls.isEmpty { message["tool_calls"] = nil }
            message.merge(marks) { old, _ in old }
        }
        messages.append(message)
        return Turn(text: text, calls: calls, problem: problem)
    }

    static func withoutThinking(_ s: String) -> String {
        var out = s
        for (a, b) in [("<think>", "</think>"), ("<thinking>", "</thinking>"), ("<|channel>thought", "<channel|>")] {
            while let o = out.range(of: a) {
                if let e = out.range(of: b, range: o.upperBound..<out.endIndex) { out.removeSubrange(o.lowerBound..<e.upperBound) }
                else { out.removeSubrange(o.lowerBound...) }
            }
            if let e = out.range(of: b) { out = String(out[e.upperBound...]) }
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `<tool_call>{"name":…}</tool_call>` or `<function=name><parameter=key>value</parameter></function>`.
    static func leakedCall(_ text: String) -> (name: String, arguments: String)? {
        if let o = text.range(of: "<tool_call>"), let e = text.range(of: "</tool_call>", range: o.upperBound..<text.endIndex),
           let j = jsonObject(text[o.upperBound..<e.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)), let name = j["name"] as? String {
            return (name, jsonString(j["arguments"] ?? [String: Any]()))
        }
        guard let f = text.range(of: "<function="), let n = text.range(of: ">", range: f.upperBound..<text.endIndex),
              let end = text.range(of: "</function>", range: n.upperBound..<text.endIndex) else { return nil }
        var args: [String: Any] = [:]
        var at = n.upperBound
        while let p = text.range(of: "<parameter=", range: at..<end.lowerBound), let k = text.range(of: ">", range: p.upperBound..<end.lowerBound) {
            guard let close = text.range(of: "</parameter>", range: k.upperBound..<end.lowerBound) else { return nil }
            args[String(text[p.upperBound..<k.lowerBound])] = text[k.upperBound..<close.lowerBound].trimmingCharacters(in: .newlines)
            at = close.upperBound
        }
        return (String(text[f.upperBound..<n.lowerBound]), jsonString(args))
    }
}

// MARK: - Anthropic (messages)

actor AnthropicConversation: Conversation {
    private let c: Connection
    private let system: String
    private let tools: [[String: Any]]
    private var messages: [[String: Any]] = []

    init(_ c: Connection, system: String, tools: [ToolSpec]) {
        self.c = c; self.system = system
        self.tools = tools.map { ["name": $0.name, "description": $0.description, "input_schema": jsonObject($0.parameters) ?? [:]] }
    }

    func add(user text: String) { messages.append(["role": "user", "content": text]) }
    func add(results: [ToolResult]) {
        messages.append(["role": "user", "content": results.map {
            ["type": "tool_result", "tool_use_id": $0.call.id, "content": $0.text, "is_error": $0.failed] as [String: Any]
        }])
    }

    func next() async throws -> Turn {
        var body: [String: Any] = ["model": c.model, "max_tokens": 16000, "system": system, "messages": messages, "cache_control": ["type": "ephemeral"]]
        if !tools.isEmpty { body["tools"] = tools }
        var headers: [String: String] = [:]
        // Newest models may decline a harmless request by mistake; the server then hands it to another one.
        if ["claude-opus-5", "claude-sonnet-5-5", "claude-sonnet-5-6", "claude-fable-5-1", "claude-fable-5-2"].contains(where: { c.model.hasPrefix($0) }) {
            body["fallbacks"] = "default"
            headers["anthropic-beta"] = "server-side-fallback-2026-07-01"
        }
        let json = try await HTTP.json(c, "POST", "/messages", body: body, headers: headers)
        let content = json["content"] as? [[String: Any]] ?? []
        let stop = json["stop_reason"] as? String ?? ""
        let text = content.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined(separator: "\n")
        switch stop {
        case "refusal": return Turn(text: text, calls: [], problem: L("The model declined this request.", "Модель відмовилася виконувати цей запит."))
        case "schema_enforcement_failed": return Turn(text: "", calls: [], problem: L("The model's answer was not usable. Try again.", "Відповідь моделі непридатна. Спробуйте ще раз."))
        default: break
        }
        let whole = stop == "tool_use" || stop == "pause_turn" ? content : content.filter { $0["type"] as? String != "tool_use" }
        if !whole.isEmpty { messages.append(["role": "assistant", "content": whole]) }
        if stop == "pause_turn" { return try await next() }
        let calls = stop == "tool_use" ? content.filter { $0["type"] as? String == "tool_use" }.map {
            ToolCall(id: $0["id"] as? String ?? "", name: $0["name"] as? String ?? "", arguments: jsonString($0["input"] ?? [String: Any]()))
        } : []
        return Turn(text: text.trimmingCharacters(in: .whitespacesAndNewlines), calls: calls,
                    problem: stop == "max_tokens" || stop == "model_context_window_exceeded" ? L("The answer was cut off: the model ran out of room.", "Відповідь обірвалася: моделі забракло місця.") : nil)
    }
}

// MARK: - OpenAI with a key, and the ChatGPT sign-in (responses)

actor ResponsesConversation: Conversation {
    private let c: Connection
    private let system: String
    private let tools: [[String: Any]]
    private var input: [[String: Any]] = []

    init(_ c: Connection, system: String, tools: [ToolSpec]) {
        self.c = c; self.system = system
        self.tools = tools.map { ["type": "function", "name": $0.name, "description": $0.description, "strict": false, "parameters": jsonObject($0.parameters) ?? [:]] }
    }

    func add(user text: String) { input.append(["role": "user", "content": text]) }
    func add(results: [ToolResult]) {
        for r in results { input.append(["type": "function_call_output", "call_id": r.call.id, "output": r.text]) }
    }

    func next() async throws -> Turn {
        // Nothing is stored at OpenAI; the reasoning comes back encrypted and is sent along next time.
        var body: [String: Any] = ["model": c.model, "instructions": system, "input": input, "store": false, "stream": true]
        if c.provider == .openai { body["include"] = ["reasoning.encrypted_content"] }
        if !tools.isEmpty { body["tools"] = tools }
        let response: [String: Any]
        do { response = try await stream(body) }
        catch ModelError.http(400, let text) where body["include"] != nil && text.lowercased().contains("encrypted") {
            body["include"] = nil      // models without reasoning
            response = try await stream(body)
        }
        let output = response["output"] as? [[String: Any]] ?? []
        var text = "", calls: [ToolCall] = [], refusal = false
        for item in output {
            switch item["type"] as? String {
            case "message":
                for part in item["content"] as? [[String: Any]] ?? [] {
                    if let t = part["text"] as? String { text += t }
                    if let t = part["refusal"] as? String { text += t; refusal = true }
                }
            case "function_call":
                calls.append(ToolCall(id: item["call_id"] as? String ?? "", name: item["name"] as? String ?? "", arguments: item["arguments"] as? String ?? "{}"))
            default: break
            }
            // Reasoning can only be replayed with its encrypted content.
            if item["type"] as? String == "reasoning", item["encrypted_content"] as? String == nil { continue }
            var back = item
            if c.provider == .chatgpt || back["type"] as? String != "reasoning" { back["id"] = nil }
            back["status"] = nil
            input.append(back)
        }
        return Turn(text: text.trimmingCharacters(in: .whitespacesAndNewlines), calls: calls, problem: refusal && calls.isEmpty && text.isEmpty ? L("The model declined this request.", "Модель відмовилася виконувати цей запит.") : nil)
    }

    /// The answer counts only when `response.completed` arrives.
    private func stream(_ body: [String: Any]) async throws -> [String: Any] {
        let r = try await HTTP.request(c, "POST", "/responses", body: body, headers: ["Accept": "text/event-stream"])
        do {
            let (bytes, resp) = try await HTTP.session.bytes(for: r)
            let code = (resp as! HTTPURLResponse).statusCode
            guard code == 200 else {
                var d = Data()
                for try await b in bytes { d.append(b); if d.count > 20_000 { break } }
                let error = (jsonObject(String(decoding: d, as: UTF8.self))?["error"] as? [String: Any])?["code"] as? String ?? ""
                if error == "subscription_sharing_usage_limit_exceeded" {
                    throw ModelError.message(L("The limit of your ChatGPT plan is reached. See chatgpt.com/settings/usage.", "Ліміт вашої підписки ChatGPT вичерпано. Дивіться chatgpt.com/settings/usage."))
                }
                if error == "user_not_eligible" { throw ModelError.message(L("This ChatGPT account cannot be used in other apps. Use a key instead.", "Цей обліковий запис ChatGPT не можна використовувати в інших програмах. Скористайтеся ключем.")) }
                throw ModelError.http(code, HTTP.errorText(d))
            }
            var items: [[String: Any]] = []
            for try await line in bytes.lines where line.hasPrefix("data:") {
                guard let e = jsonObject(String(line.dropFirst(5))) else { continue }
                switch e["type"] as? String {
                case "response.output_item.done": if let i = e["item"] as? [String: Any] { items.append(i) }
                case "response.completed":
                    var done = e["response"] as? [String: Any] ?? [:]
                    if (done["output"] as? [Any] ?? []).isEmpty { done["output"] = items }
                    return done
                case "response.incomplete": throw ModelError.message(L("The answer was cut off: the model ran out of room.", "Відповідь обірвалася: моделі забракло місця."))
                case "response.failed", "error":
                    let err = (e["response"] as? [String: Any])?["error"] as? [String: Any] ?? e["error"] as? [String: Any] ?? e
                    throw ModelError.message(Risk.clean(err["message"] as? String ?? L("The model's server stopped with an error.", "Сервер моделі зупинився через помилку."), limit: 300))
                default: break
                }
            }
            throw ModelError.message(L("The connection ended before the answer was complete. Try again.", "З’єднання обірвалося до кінця відповіді. Спробуйте ще раз."))
        } catch let e as URLError {
            if e.code == .cancelled { throw CancellationError() }
            throw HTTP.friendly(e, r)
        }
    }
}
