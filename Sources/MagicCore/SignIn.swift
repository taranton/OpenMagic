import CryptoKit
import Foundation
import Network
import Security

/// "Continue with ChatGPT": the route OpenAI documents for open-source and local apps
/// (https://developers.openai.com/siwc/token-sharing-open-source). The app registers itself as
/// what it is during the first sign-in and gets its own client id; it never uses another
/// product's identity. The user signs in on OpenAI's page in their own browser.
public actor ChatGPTSignIn {
    public struct Tokens: Codable, Sendable {
        var clientID: String
        var access: String
        var refresh: String
        var id: String
        var expires: Date
        public var email: String?
    }
    /// Kept in the Keychain by the app.
    public struct Store: Sendable {
        public var load: @Sendable () -> Data?
        public var save: @Sendable (Data?) -> Void
        public init(load: @escaping @Sendable () -> Data?, save: @escaping @Sendable (Data?) -> Void) { self.load = load; self.save = save }
    }

    private static let port: UInt16 = 1455
    private static let redirect = "http://127.0.0.1:1455/auth/callback"
    private static let resource = "https://api.openai.com/v1"
    private static let issuer = "https://auth.openai.com"
    private static let tokenURL = "https://auth.openai.com/api/accounts/oauth/token"
    private static let scopeNeeded = "chatgpt.tokens.use.direct"

    private let store: Store
    private let appName: String
    /// A random id of this installation, made once and kept.
    private let hostID: String
    private var tokens: Tokens?
    private var refreshing: Task<Tokens, Error>?

    public init(appName: String, hostID: String, store: Store) {
        self.appName = appName; self.hostID = hostID; self.store = store
        tokens = store.load().flatMap { try? JSONDecoder().decode(Tokens.self, from: $0) }
    }

    public var isSignedIn: Bool { !(tokens?.refresh ?? "").isEmpty }
    public var email: String? { tokens?.email }

    // MARK: Sign in

    /// Opens the browser and waits for the user to come back from OpenAI's page.
    public func signIn(open: @escaping @Sendable (URL) -> Void) async throws {
        let verifier = Self.random(48), state = Self.random(24), nonce = Self.random(24)
        let challenge = Self.base64url(Data(SHA256.hash(data: Data(verifier.utf8))))
        let known = tokens?.clientID
        var q = [
            "client_id": known ?? "dynamic_agent_client", "ext_agent_host_id": "urn:uuid:\(hostID)",
            "response_type": "code", "redirect_uri": Self.redirect,
            "scope": "openid profile email offline_access resource.invoke \(Self.scopeNeeded)",
            "resource": Self.resource, "state": state, "nonce": nonce, "code_challenge": challenge, "code_challenge_method": "S256",
        ]
        if known == nil { q["agent_name_hint"] = appName }
        var url = URLComponents(string: "https://auth.openai.com/api/accounts/authorize")!
        url.queryItems = q.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }

        // The listener is ready before the browser opens, and takes one visit only.
        let page = url.url!
        let back = try await Callback.wait(port: Self.port, path: "/auth/callback", state: state, ready: { open(page) })
        if let e = back["error"] {
            throw ModelError.message(e == "access_denied" ? L("Sign-in was declined.", "Вхід відхилено.") : L("Sign-in failed: \(Risk.clean(back["error_description"] ?? e, limit: 200))", "Не вдалося ввійти: \(Risk.clean(back["error_description"] ?? e, limit: 200))"))
        }
        guard let code = back["code"] else { throw ModelError.message(L("Sign-in did not finish. Try again.", "Вхід не завершено. Спробуйте ще раз.")) }
        let client = back["client_id"] ?? known ?? ""
        guard !client.isEmpty, known == nil || known == client else { throw ModelError.message(L("Sign-in returned a different app identity. Sign out and try again.", "Під час входу повернулися дані іншої програми. Вийдіть і спробуйте ще раз.")) }
        if let granted = back["scope"], !granted.split(separator: " ").contains(Substring(Self.scopeNeeded)) {
            throw ModelError.message(L("The permission to use your ChatGPT plan was not given.", "Дозвіл користуватися вашою підпискою ChatGPT не надано."))
        }
        let json = try await Self.token(["grant_type": "authorization_code", "client_id": client, "code": code, "code_verifier": verifier,
                                         "redirect_uri": Self.redirect, "resource": Self.resource])
        guard let id = json["id_token"] as? String else { throw ModelError.message(L("Sign-in did not return an identity. Try again.", "Вхід не підтвердив, хто ви. Спробуйте ще раз.")) }
        let claims = try await Self.verify(id, client: client, nonce: nonce)
        try keep(json, client: client, email: claims["email"] as? String, oldRefresh: nil, oldID: id)
    }

    public func signOut() async {
        if let t = tokens, let conf = try? await Self.get(Self.issuer + "/.well-known/openid-configuration"), let end = conf["revocation_endpoint"] as? String,
           let u = URL(string: end), u.host == "auth.openai.com" {
            _ = try? await HTTP.send(Self.form(u, ["token": t.refresh, "token_type_hint": "refresh_token", "client_id": t.clientID]))
        }
        tokens = nil
        store.save(nil)
    }

    /// A token that is valid now. The refresh token changes with every use, so refreshes never overlap.
    public func accessToken() async throws -> String {
        guard let t = tokens else { throw ModelError.message(L("Sign in with ChatGPT in Settings first.", "Спершу ввійдіть через ChatGPT у налаштуваннях.")) }
        if t.expires.timeIntervalSinceNow > 120 { return t.access }
        if let refreshing { return try await refreshing.value.access }
        let work = Task { () throws -> Tokens in
            let json = try await Self.token(["grant_type": "refresh_token", "client_id": t.clientID, "refresh_token": t.refresh, "resource": Self.resource])
            try keep(json, client: t.clientID, email: t.email, oldRefresh: t.refresh, oldID: t.id)
            return tokens!
        }
        refreshing = work
        defer { refreshing = nil }
        do { return try await work.value.access }
        catch ModelError.http(let code, _) where [400, 401].contains(code) {
            throw ModelError.message(L("The ChatGPT sign-in has ended. Sign in again in Settings.", "Термін входу в ChatGPT минув. Увійдіть знову в налаштуваннях."))
        }
    }

    private func keep(_ json: [String: Any], client: String, email: String?, oldRefresh: String?, oldID: String) throws {
        guard let access = json["access_token"] as? String, let refresh = json["refresh_token"] as? String ?? oldRefresh else {
            throw ModelError.message(L("Sign-in did not return what is needed. Try again.", "Вхід не повернув потрібних даних. Спробуйте ще раз."))
        }
        let t = Tokens(clientID: client, access: access, refresh: refresh, id: json["id_token"] as? String ?? oldID,
                       expires: Date().addingTimeInterval(json["expires_in"] as? Double ?? 3000), email: email)
        tokens = t
        store.save(try JSONEncoder().encode(t))
    }

    // MARK: Requests

    private static func form(_ u: URL, _ fields: [String: String]) -> URLRequest {
        var r = URLRequest(url: u)
        r.httpMethod = "POST"; r.timeoutInterval = 30
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let ok = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        r.httpBody = Data(fields.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: ok)!)" }.joined(separator: "&").utf8)
        return r
    }
    private static func token(_ fields: [String: String]) async throws -> [String: Any] {
        let (d, resp) = try await HTTP.send(form(URL(string: tokenURL)!, fields))
        guard resp.statusCode == 200, let j = jsonObject(String(decoding: d, as: UTF8.self)) else { throw ModelError.http(resp.statusCode, HTTP.errorText(d)) }
        return j
    }
    private static func get(_ s: String) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: s)!); r.timeoutInterval = 20
        let (d, resp) = try await HTTP.send(r)
        guard resp.statusCode == 200, let j = jsonObject(String(decoding: d, as: UTF8.self)) else { throw ModelError.http(resp.statusCode, "") }
        return j
    }

    // MARK: Identity token

    private static func verify(_ jwt: String, client: String, nonce: String) async throws -> [String: Any] {
        let keys = try await get(issuer + "/.well-known/jwks.json")["keys"] as? [[String: Any]] ?? []
        return try check(jwt, keys: keys, client: client, nonce: nonce, now: Date())
    }

    static func check(_ jwt: String, keys: [[String: Any]], client: String, nonce: String, now: Date) throws -> [String: Any] {
        let bad = ModelError.message(L("The sign-in answer could not be verified. Try again.", "Не вдалося перевірити відповідь під час входу. Спробуйте ще раз."))
        let parts = jwt.split(separator: ".").map(String.init)
        guard parts.count == 3, let head = data(parts[0]).flatMap({ jsonObject(String(decoding: $0, as: UTF8.self)) }), head["alg"] as? String == "RS256",
              let claims = data(parts[1]).flatMap({ jsonObject(String(decoding: $0, as: UTF8.self)) }), let signature = data(parts[2]),
              let jwk = keys.first(where: { $0["kid"] as? String == head["kid"] as? String && $0["kty"] as? String == "RSA" }),
              let n = (jwk["n"] as? String).flatMap(data), let e = (jwk["e"] as? String).flatMap(data) else { throw bad }
        func der(_ tag: UInt8, _ body: Data) -> Data {
            var len = Data()
            if body.count < 128 { len.append(UInt8(body.count)) } else {
                var bytes = Data(), c = body.count
                while c > 0 { bytes.insert(UInt8(c & 0xff), at: 0); c >>= 8 }
                len.append(0x80 | UInt8(bytes.count)); len.append(bytes)
            }
            return Data([tag]) + len + body
        }
        func integer(_ d: Data) -> Data { der(2, (d.first ?? 0) >= 0x80 ? Data([0]) + d : d) }
        guard let key = SecKeyCreateWithData(der(0x30, integer(n) + integer(e)) as CFData,
                                             [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary, nil),
              SecKeyVerifySignature(key, .rsaSignatureMessagePKCS1v15SHA256, Data("\(parts[0]).\(parts[1])".utf8) as CFData, signature as CFData, nil) else { throw bad }
        let audience = claims["aud"] as? [String] ?? (claims["aud"] as? String).map { [$0] } ?? []
        guard claims["iss"] as? String == issuer, audience.contains(client), claims["nonce"] as? String == nonce,
              let exp = claims["exp"] as? Double, exp > now.timeIntervalSince1970 else { throw bad }
        return claims
    }

    static func data(_ s: String) -> Data? {
        var t = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while t.count % 4 != 0 { t += "=" }
        return Data(base64Encoded: t)
    }
    static func base64url(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    private static func random(_ n: Int) -> String {
        var b = [UInt8](repeating: 0, count: n)
        precondition(SecRandomCopyBytes(kSecRandomDefault, n, &b) == errSecSuccess)
        return base64url(Data(b))
    }
}

/// Waits on 127.0.0.1 for the browser to come back with the result of the sign-in.
enum Callback {
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var c: CheckedContinuation<[String: String], Error>?
        init(_ c: CheckedContinuation<[String: String], Error>) { self.c = c }
        func finish(_ r: Swift.Result<[String: String], Error>) { lock.lock(); let c = c; self.c = nil; lock.unlock(); c?.resume(with: r) }
    }

    static func wait(port: UInt16, path: String, state: String, minutes: Double = 5, ready: @escaping @Sendable () -> Void) async throws -> [String: String] {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        params.allowLocalEndpointReuse = true
        let listener = try NWListener(using: params)
        defer { listener.cancel() }
        let queue = DispatchQueue(label: "sign-in")
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                let once = Once(c)
                listener.stateUpdateHandler = { s in
                    switch s {
                    case .ready: ready()
                    case .failed: once.finish(.failure(ModelError.message(L("Another program is using port \(port). Close it and try again.", "Порт \(port) зайнятий іншою програмою. Закрийте її та спробуйте ще раз."))))
                    case .cancelled: once.finish(.failure(CancellationError()))
                    default: break
                    }
                }
                listener.newConnectionHandler = { conn in
                    conn.start(queue: queue)
                    conn.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { d, _, _, _ in
                        let target = String(decoding: d ?? Data(), as: UTF8.self).split(separator: " ").dropFirst().first.map(String.init) ?? ""
                        var url = URLComponents(string: "http://127.0.0.1" + target)
                        // "+" stands for a space here; "%2B" is a real plus and must stay one.
                        let query = url?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%20")
                        url?.percentEncodedQuery = query
                        var q: [String: String] = [:]
                        for i in url?.queryItems ?? [] { q[i.name] = i.value }
                        // Any other visit, or one without our own state value, is not the sign-in.
                        let ours = url?.path == path && q["state"] == state
                        let text = ours ? L("You can close this page and go back to the app.", "Можете закрити цю сторінку й повернутися до програми.") : L("Nothing here.", "Тут нічого немає.")
                        let html = "<!doctype html><meta charset=utf-8><title>Sign-in</title><body style='font:17px -apple-system;margin:20vh auto;text-align:center'>\(text)"
                        let answer = "HTTP/1.1 \(ours ? "200 OK" : "404 Not Found")\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(html.utf8.count)\r\nConnection: close\r\n\r\n\(html)"
                        conn.send(content: Data(answer.utf8), completion: .contentProcessed { _ in
                            conn.cancel()
                            if ours { once.finish(.success(q)) }
                        })
                    }
                }
                listener.start(queue: queue)
                queue.asyncAfter(deadline: .now() + minutes * 60) { once.finish(.failure(ModelError.message(L("Sign-in took too long. Try again.", "Вхід тривав надто довго. Спробуйте ще раз.")))) }
            }
        } onCancel: { listener.cancel() }
    }
}
