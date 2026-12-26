import Foundation
import Testing
import TestSupport
@testable import MagicCore

/// What goes to each provider and what is made of its answers, against a pretend server.
@Suite struct ModelConnections {
    static let tool = ToolSpec(name: "report_number", description: "d", parameters: #"{"type":"object","properties":{"number":{"type":"integer"}}}"#)

    func connection(_ p: Provider, _ s: StubServer, model: String = "m", key: String = "test-key") -> Connection {
        var c = Connection(provider: p, address: s.address, model: model) { key }
        if p != .compatible { c.testBase = s.address }
        return c
    }

    @Test func newestPlainFlashIsSuggested() {
        func pick(_ ids: String...) -> String? { Models.newestFlash(ids.map { ModelInfo(id: $0, name: $0) }) }
        #expect(pick("gemini-2.5-flash", "gemini-3.10-flash", "gemini-3.8-flash", "gemini-3.1-pro-preview") == "gemini-3.10-flash")
        #expect(pick("gemini-9-flash-lite", "gemini-9-flash-image", "gemini-3-flash", "gemini-2.5-flash") == "gemini-3-flash")
        #expect(pick("models/gemini-3.8-flash", "gemini-flash-latest") == "models/gemini-3.8-flash")
        #expect(pick("gemini-3.1-pro-preview") == nil)
    }

    // MARK: Chat completions

    @Test func chatRoundTrip() async throws {
        let s = try await StubServer([StubServer.call("report_number", ["number": 7]), StubServer.say("<think>hm</think>Done")])
        let chat = Models.conversation(connection(.compatible, s), system: "sys", tools: [Self.tool])
        await chat.add(user: "hi")
        let t = try await chat.next()
        #expect(t.calls == [ToolCall(id: "c1", name: "report_number", arguments: #"{"number":7}"#)] && t.problem == nil)
        await chat.add(results: [ToolResult(call: t.calls[0], text: "ok", failed: false)])
        #expect(try await chat.next().text == "Done")
        let r = s.requests
        #expect(r.map(\.path) == ["/v1/chat/completions", "/v1/chat/completions"] && r[0].headers["authorization"] == "Bearer test-key")
        let m = r[1].json["messages"] as! [[String: Any]]
        #expect(m.map { $0["role"] as! String } == ["system", "user", "assistant", "tool"])
        #expect(m[3]["tool_call_id"] as? String == "c1" && m[3]["content"] as? String == "ok")
    }

    @Test func noKeyMeansNoHeader() async throws {
        let s = try await StubServer([StubServer.say("x")])
        let chat = Models.conversation(connection(.compatible, s, key: ""), system: "", tools: [])
        await chat.add(user: "hi"); _ = try await chat.next()
        #expect(s.requests[0].headers["authorization"] == nil)
    }

    @Test func unknownFieldsAreDropped() async throws {
        let s = try await StubServer([.init(#"{"error":{"message":"unknown field chat_template_kwargs"}}"#, status: 400), StubServer.say("fine")])
        let chat = Models.conversation(connection(.compatible, s), system: "", tools: [])
        await chat.add(user: "hi")
        #expect(try await chat.next().text == "fine")
        #expect(s.requests[0].json["chat_template_kwargs"] != nil && s.requests[1].json["chat_template_kwargs"] == nil)
        #expect(s.requests[1].json["max_tokens"] == nil)
    }

    @Test func geminiGetsItsMessageBackUnchanged() async throws {
        let first = #"{"choices":[{"finish_reason":"tool_calls","message":{"role":"assistant","tool_calls":[{"id":"g1","type":"function","extra_content":{"google":{"thought_signature":"SIG"}},"function":{"name":"report_number","arguments":"{\"number\":7}"}}]}}]}"#
        let s = try await StubServer([.init(first), StubServer.say("ok")])
        let chat = Models.conversation(connection(.gemini, s), system: "", tools: [Self.tool])
        await chat.add(user: "hi")
        let t = try await chat.next()
        await chat.add(results: [ToolResult(call: t.calls[0], text: "ok", failed: false)])
        _ = try await chat.next()
        #expect(String(decoding: s.requests[1].body, as: UTF8.self).contains(#""thought_signature":"SIG""#))
        #expect(s.requests[0].json["temperature"] == nil && s.requests[0].json["chat_template_kwargs"] == nil)
    }

    /// A call that was cut in the middle must never run.
    @Test func cutOffCallsDoNotRun() async throws {
        let s = try await StubServer([.init(#"{"choices":[{"finish_reason":"length","message":{"content":"","tool_calls":[{"id":"1","function":{"name":"run_command","arguments":"{\"command\":\"rm -rf "}}]}}]}"#)])
        let chat = Models.conversation(connection(.compatible, s), system: "", tools: [Self.tool])
        await chat.add(user: "hi")
        let t = try await chat.next()
        #expect(t.calls.isEmpty && t.problem != nil)
    }

    // MARK: Anthropic

    @Test func anthropicRoundTrip() async throws {
        let first = #"{"stop_reason":"tool_use","content":[{"type":"thinking","thinking":"","signature":"SIG"},{"type":"text","text":"Looking"},{"type":"tool_use","id":"t1","name":"report_number","input":{"number":7}}]}"#
        let s = try await StubServer([.init(first), .init(#"{"stop_reason":"end_turn","content":[{"type":"text","text":"Done"}]}"#)])
        let chat = Models.conversation(connection(.anthropic, s, model: "claude-opus-5-6"), system: "sys", tools: [Self.tool])
        await chat.add(user: "hi")
        let t = try await chat.next()
        #expect(t.text == "Looking" && t.calls == [ToolCall(id: "t1", name: "report_number", arguments: #"{"number":7}"#)])
        await chat.add(results: [ToolResult(call: t.calls[0], text: "no", failed: true)])
        #expect(try await chat.next().text == "Done")
        let r = s.requests
        #expect(r[0].path == "/v1/messages" && r[0].headers["x-api-key"] == "test-key" && r[0].headers["authorization"] == nil)
        #expect(r[0].headers["anthropic-version"] != nil && r[0].json["system"] as? String == "sys" && r[0].json["temperature"] == nil)
        let m = r[1].json["messages"] as! [[String: Any]]
        let back = m[1]["content"] as! [[String: Any]], result = (m[2]["content"] as! [[String: Any]])[0]
        #expect(back[0]["signature"] as? String == "SIG" && back.count == 3)
        #expect(result["tool_use_id"] as? String == "t1" && result["is_error"] as? Bool == true)
    }

    @Test(arguments: ["refusal", "schema_enforcement_failed", "max_tokens"])
    func anthropicUnusableAnswersRunNothing(_ stop: String) async throws {
        let s = try await StubServer([.init(#"{"stop_reason":"\#(stop)","content":[{"type":"tool_use","id":"t","name":"run_command","input":{"command":"rm x"}}]}"#)])
        let chat = Models.conversation(connection(.anthropic, s), system: "", tools: [Self.tool])
        await chat.add(user: "hi")
        let t = try await chat.next()
        #expect(t.calls.isEmpty && t.problem != nil)
    }

    // MARK: OpenAI

    static func events(_ e: [String]) -> StubServer.Answer { .init(e.map { "data: \($0)\n\n" }.joined(), headers: ["Content-Type": "text/event-stream"]) }

    @Test(arguments: [Provider.openai, .chatgpt])
    func responsesRoundTrip(_ p: Provider) async throws {
        let s = try await StubServer([
            Self.events([#"{"type":"response.created"}"#,
                         #"{"type":"response.completed","response":{"output":[{"type":"reasoning","id":"r1","encrypted_content":"ENC","summary":[]},{"type":"function_call","id":"f1","status":"completed","call_id":"c9","name":"report_number","arguments":"{\"number\":7}"}]}}"#]),
            Self.events([#"{"type":"response.completed","response":{"output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Done"}]}]}}"#])])
        let chat = Models.conversation(connection(p, s), system: "sys", tools: [Self.tool])
        await chat.add(user: "hi")
        let t = try await chat.next()
        #expect(t.calls == [ToolCall(id: "c9", name: "report_number", arguments: #"{"number":7}"#)])
        await chat.add(results: [ToolResult(call: t.calls[0], text: "ok", failed: false)])
        #expect(try await chat.next().text == "Done")
        let r = s.requests
        #expect(r[0].path == "/v1/responses" && r[0].json["store"] as? Bool == false && r[0].json["instructions"] as? String == "sys")
        let input = r[1].json["input"] as! [[String: Any]]
        #expect(input.count == 4 && input[1]["encrypted_content"] as? String == "ENC" && input[3]["call_id"] as? String == "c9")
    }

    /// Without the closing event the answer is unfinished, whatever arrived before.
    @Test func brokenStreamIsAnError() async throws {
        let s = try await StubServer([Self.events([#"{"type":"response.output_item.done","item":{"type":"function_call","call_id":"1","name":"run_command","arguments":"{}"}}"#])])
        let chat = Models.conversation(connection(.openai, s), system: "", tools: [Self.tool])
        await chat.add(user: "hi")
        await #expect(throws: ModelError.self) { _ = try await chat.next() }
    }

    // MARK: Lists, check, errors

    @Test func modelLists() async throws {
        let a = try await StubServer([.init(#"{"data":[{"id":"models/g-pro"},{"id":"text-embedding-3"},{"id":"g-flash","display_name":"Flash"}]}"#)])
        let l = try await Models.list(connection(.gemini, a))
        #expect(Set(l.map(\.id)) == ["g-pro", "g-flash"] && l.contains { $0.name == "Flash" })
        let b = try await StubServer([.init(#"{"models":[{"slug":"a","display_name":"A","visibility":"list"},{"slug":"b","visibility":"hide"}]}"#)])
        #expect(try await Models.list(connection(.chatgpt, b)).map(\.id) == ["a"])
    }

    @Test func toolCheck() async throws {
        let good = try await StubServer([StubServer.call("report_number", ["number": 7])])
        #expect(try await Models.checkTools(connection(.compatible, good)) == .yes)
        let talks = try await StubServer([StubServer.say("The number is 7")])
        #expect(try await Models.checkTools(connection(.compatible, talks)) == .no)
        let refuses = try await StubServer([.init(#"{"error":{"message":"m does not support tools"}}"#, status: 400)])
        #expect(try await Models.checkTools(connection(.compatible, refuses)) == .no)
        #expect(refuses.requests.count == 1)
    }

    @Test func errorsInPlainWords() async throws {
        let s = try await StubServer([.init(#"{"error":{"message":"bad key"}}"#, status: 401)])
        do { _ = try await Models.list(connection(.openai, s)); Issue.record("no error") }
        catch { #expect(error.localizedDescription.contains("key was not accepted") && !error.localizedDescription.contains("test-key")) }
        do { _ = try await Models.list(Connection(provider: .compatible, address: "http://127.0.0.1:9", model: "") { "" }); Issue.record("no error") }
        catch { #expect(error.localizedDescription.contains("Is the server running")) }
        let web = try await StubServer([.init("<html>")])
        await #expect(throws: ModelError.self) { _ = try await Models.list(connection(.compatible, web)) }
    }

    /// A redirect to another host must not take the key along.
    @Test func keyStaysWithItsHost() async throws {
        let other = try await StubServer([.init(#"{"data":[]}"#)])
        let port = URL(string: other.address)!.port!
        let s = try await StubServer([.init("", status: 302, headers: ["Location": "http://localhost:\(port)/v1/models"])])
        _ = try? await Models.list(connection(.compatible, s))
        #expect(other.requests.isEmpty)
    }

    // MARK: Additional headers

    static let gate = [ExtraHeader(name: "X-Gate-Id", value: "gate-id"), ExtraHeader(name: "X-Gate-Secret", value: "gate-secret")]
    func guarded(_ s: StubServer, _ p: Provider = .compatible, _ h: [ExtraHeader] = gate) -> Connection {
        var c = connection(p, s); c.headers = { h }; return c
    }

    @Test func headersGoWithEveryRequest() async throws {
        let s = try await StubServer([.init(#"{"data":[{"id":"m"}]}"#), StubServer.call("report_number", ["number": 7]), StubServer.say("x")])
        let c = guarded(s)
        _ = try await Models.list(c)
        #expect(try await Models.checkTools(c) == .yes)
        let chat = Models.conversation(c, system: "", tools: []); await chat.add(user: "hi"); _ = try await chat.next()
        #expect(s.requests.map(\.path) == ["/v1/models", "/v1/chat/completions", "/v1/chat/completions"])
        for r in s.requests { #expect(r.headers["x-gate-id"] == "gate-id" && r.headers["x-gate-secret"] == "gate-secret" && r.headers["authorization"] == "Bearer test-key") }
    }

    @Test func headersOnlyForTheOwnServerAndOnlyEncrypted() async throws {
        func sent(_ p: Provider, _ address: String) async throws -> Bool {
            let r = try await HTTP.request(Connection(provider: p, address: address, model: "m", headers: { Self.gate }) { "k" }, "GET", "/models", body: nil)
            return r.value(forHTTPHeaderField: "X-Gate-Secret") != nil
        }
        for a in ["https://ai.example.com", "ai.example.com/v1", "http://localhost:8080", "127.0.0.1:1234", "http://[::1]:8080/v1"] { #expect(try await sent(.compatible, a), "\(a)") }
        for a in ["http://ai.example.com", "HTTP://ai.example.com/v1", "192.168.1.5:8080", "box.local:8080", "http://localhost.example.com"] {
            #expect(try await !sent(.compatible, a), "\(a)")
            #expect(!ExtraHeader.maySend(to: a), "\(a)")
        }
        for p in [Provider.openai, .anthropic, .gemini] { #expect(try await !sent(p, "")) }
    }

    @Test func headersStayWithTheirHost() async throws {
        let other = try await StubServer([.init(#"{"data":[]}"#)])
        let port = URL(string: other.address)!.port!
        let s = try await StubServer([.init("<html>", status: 302, headers: ["Location": "http://localhost:\(port)/login"])])
        do { _ = try await Models.list(guarded(s)); Issue.record("no error") }
        catch { #expect(error.localizedDescription.contains("did not accept the additional headers")) }
        #expect(other.requests.isEmpty && s.requests.count == 1)
        do { _ = try await Models.list(connection(.compatible, s)); Issue.record("no error") }
        catch { #expect(error.localizedDescription.contains("sign-in page")) }
    }

    @Test func refusalsAtTheGate() async throws {
        func said(_ a: StubServer.Answer, _ h: [ExtraHeader] = Self.gate) async throws -> String {
            let s = try await StubServer([a])
            do { _ = try await Models.list(guarded(s, .compatible, h)); return "" } catch { return error.localizedDescription }
        }
        #expect(try await said(.init("<html>Forbidden", status: 403)).contains("did not accept the additional headers"))
        #expect(try await said(.init("<html>Forbidden", status: 403), []).contains("Access denied"))
        #expect(try await said(.init(#"{"error":{"message":"model not allowed"}}"#, status: 403)).contains("model not allowed"))
        let echo = try await said(.init(#"{"error":{"message":"bad header gate-secret"}}"#, status: 400))
        #expect(echo.contains("•••") && !echo.contains("gate-secret"))
        #expect(try await said(.init("<html>", status: 524)).contains("100 seconds"))
    }

    @Test func unusableHeadersAreRefused() async throws {
        for n in ["Authorization", "HOST", "content-type", "Content-Length", "Proxy-Authorization", "", "Two words", "Назва", "A:B", "A\r\nB"] {
            #expect(ExtraHeader(name: n, value: "v").problem != nil, "\(n)")
        }
        for v in ["", "a\nb", "a\r\nHost: x", "a\u{0}", "ключ"] {
            let p = ExtraHeader(name: "X-A", value: v).problem
            #expect(p != nil && (v.isEmpty || !p!.contains(v)))
        }
        #expect(ExtraHeader(name: " X-A ", value: " b c ") == ExtraHeader(name: "X-A", value: "b c") && Self.gate.allSatisfy { $0.problem == nil })
        let s = try await StubServer([.init("{}")])
        await #expect(throws: ModelError.self) { _ = try await Models.list(guarded(s, .compatible, [ExtraHeader(name: "Authorization", value: "x")])) }
        #expect(s.requests.isEmpty)
        #expect(ExtraHeader.parse("X-A: 1:2\n\nX-B:z\n") == [ExtraHeader(name: "X-A", value: "1:2"), ExtraHeader(name: "X-B", value: "z")])
    }

    @Test func overloadIsTriedAgain() async throws {
        let s = try await StubServer([.init("{}", status: 503, headers: ["retry-after": "0"]), StubServer.say("fine")])
        let chat = Models.conversation(connection(.compatible, s), system: "", tools: [])
        await chat.add(user: "hi")
        #expect(try await chat.next().text == "fine")
    }
}
