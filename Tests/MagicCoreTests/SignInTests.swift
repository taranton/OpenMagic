import Foundation
import Security
import Testing
@testable import MagicCore

/// The parts of "Continue with ChatGPT" that can be tested without an account.
@Suite struct SignIn {
    /// A signing key made for the test, with its public half as the provider would publish it.
    static let pair: (key: SecKey, jwk: [String: Any]) = {
        let key = SecKeyCreateRandomKey([kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048] as CFDictionary, nil)!
        let der = SecKeyCopyExternalRepresentation(SecKeyCopyPublicKey(key)!, nil)! as Data
        // SEQUENCE { INTEGER n, INTEGER e }: 2048 bits have a fixed layout.
        let n = der.dropFirst(9).prefix(256), e = der.suffix(3)
        return (key, ["kid": "k1", "kty": "RSA", "n": ChatGPTSignIn.base64url(Data(n)), "e": ChatGPTSignIn.base64url(Data(e))])
    }()

    static func token(_ change: (inout [String: Any]) -> Void = { _ in }, alg: String = "RS256") -> String {
        var claims: [String: Any] = ["iss": "https://auth.openai.com", "aud": "app1", "nonce": "n1", "exp": 2_000_000_000, "email": "a@example.com"]
        change(&claims)
        let body = ChatGPTSignIn.base64url(Data(jsonString(["alg": alg, "kid": "k1"]).utf8)) + "." + ChatGPTSignIn.base64url(Data(jsonString(claims).utf8))
        let sig = SecKeyCreateSignature(pair.key, .rsaSignatureMessagePKCS1v15SHA256, Data(body.utf8) as CFData, nil)! as Data
        return body + "." + ChatGPTSignIn.base64url(sig)
    }
    static func check(_ t: String) throws -> [String: Any] {
        try ChatGPTSignIn.check(t, keys: [pair.jwk], client: "app1", nonce: "n1", now: Date(timeIntervalSince1970: 1_800_000_000))
    }

    @Test func identityIsVerified() throws {
        #expect(try Self.check(Self.token())["email"] as? String == "a@example.com")
        #expect(try Self.check(Self.token { $0["aud"] = ["x", "app1"] })["email"] != nil)
        let bad: [String] = [
            Self.token { $0["aud"] = "other" }, Self.token { $0["iss"] = "https://evil.example" }, Self.token { $0["nonce"] = "n2" },
            Self.token { $0["exp"] = 1_700_000_000 }, Self.token(alg: "none"), "a.b.c", "",
        ]
        for t in bad { #expect(throws: ModelError.self) { try Self.check(t) } }
        // Content changed after signing.
        var parts = Self.token().split(separator: ".").map(String.init)
        parts[1] = Self.token { $0["email"] = "b@example.com" }.split(separator: ".").map(String.init)[1]
        #expect(throws: ModelError.self) { try Self.check(parts.joined(separator: ".")) }
    }

    /// Other visits to the waiting page are ignored; only the one with our own state counts.
    /// The two minutes are for a busy Mac; it ends with the right visit.
    @Test func callbackTakesOnlyItsOwnVisit() async throws {
        let port: UInt16 = 14_557
        let got = try await Callback.wait(port: port, path: "/auth/callback", state: "s1", minutes: 2) {
            Task {
                let base = "http://127.0.0.1:\(port)"
                for p in ["/favicon.ico", "/auth/callback?code=evil&state=wrong", "/auth/callback?code=evil", "/auth/callback?code=c%2B1&state=s1"] {
                    _ = try? await URLSession.shared.data(from: URL(string: base + p)!)
                }
            }
        }
        #expect(got["code"] == "c+1" && got["state"] == "s1")
    }

    @Test func callbackCanBeCancelled() async {
        let t = Task { try await Callback.wait(port: 14_558, path: "/x", state: "s") {} }
        try? await Task.sleep(for: .milliseconds(200))
        t.cancel()
        await #expect(throws: (any Error).self) { _ = try await t.value }
    }

    @Test func withoutSignInThereIsNoToken() async {
        let s = ChatGPTSignIn(appName: "T", hostID: "h", store: .init(load: { nil }, save: { _ in }))
        #expect(await !s.isSignedIn)
        await #expect(throws: ModelError.self) { _ = try await s.accessToken() }
    }
}
