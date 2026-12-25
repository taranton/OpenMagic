import AppKit
import MagicCore
import Security
import SwiftUI

/// Keys and sign-ins live in the Keychain under the app's own name.
struct KeyStore: Sendable {
    var get: @Sendable (String) -> Data?
    var set: @Sendable (Data?, String) -> Bool
    static let keychain = KeyStore(get: { Keychain.get($0) }, set: { Keychain.set($0, for: $1) })
}

enum Keychain {
    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: App.id, kSecAttrAccount as String: account]
    }
    static func set(_ value: Data?, for account: String) -> Bool {
        let gone = SecItemDelete(query(account) as CFDictionary)
        guard let value, !value.isEmpty else { return gone == errSecSuccess || gone == errSecItemNotFound }
        var q = query(account)
        q[kSecValueData as String] = value
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }
    static func get(_ account: String) -> Data? {
        var q = query(account)
        q[kSecReturnData as String] = true
        var out: AnyObject?
        return SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess ? out as? Data : nil
    }
}

@MainActor
final class Settings: ObservableObject {
    static let shared = Settings()
    private let d: UserDefaults
    private let keys: KeyStore

    @Published var provider: Provider { didSet { d.set(provider.rawValue, forKey: "provider") } }
    @Published var address: String { didSet { d.set(address, forKey: "address") } }
    @Published var thinking: Bool { didSet { d.set(thinking, forKey: "thinking") } }
    /// "" = Ukrainian on a Ukrainian Mac, English on any other.
    @Published var language: String { didSet { d.set(language, forKey: "language"); if d === UserDefaults.standard { AppLanguage.use(languageCode) }; languageChanged() } }
    var languageChanged: () -> Void = {}
    @Published var shortcut: Shortcut? { didSet { d.set((try? JSONEncoder().encode(shortcut)) ?? Data(), forKey: "shortcut"); HotKey.shared.register(shortcut) } }
    @Published private var models: [String: String] { didSet { d.set(models, forKey: "models") } }
    /// What the check found: "yes" or "no" per provider, address and model.
    @Published private var toolSupport: [String: String] { didSet { d.set(toolSupport, forKey: "toolSupport") } }
    /// Which key fields are filled, without reading the keys themselves.
    @Published private(set) var savedKeys: Set<String> { didSet { d.set(Array(savedKeys), forKey: "savedKeys") } }
    /// Names of the additional headers per address; their values are in the Keychain only.
    @Published private var headerNameLists: [String: [String]] { didSet { d.set(headerNameLists, forKey: "headerNames") } }
    @Published var signedIn = false

    let chatGPT: ChatGPTSignIn

    init(defaults d: UserDefaults = .standard, keys: KeyStore = .keychain) {
        self.d = d; self.keys = keys
        provider = Provider(rawValue: d.string(forKey: "provider") ?? "") ?? .compatible
        address = d.string(forKey: "address") ?? "http://localhost:11434/v1"
        thinking = d.bool(forKey: "thinking")
        language = d.string(forKey: "language").flatMap { ["en", "uk"].contains($0) ? $0 : nil } ?? ""
        models = d.dictionary(forKey: "models") as? [String: String] ?? [:]
        toolSupport = d.dictionary(forKey: "toolSupport") as? [String: String] ?? [:]
        savedKeys = Set(d.stringArray(forKey: "savedKeys") ?? [])
        headerNameLists = d.dictionary(forKey: "headerNames") as? [String: [String]] ?? [:]
        if let data = d.data(forKey: "shortcut") { shortcut = try? JSONDecoder().decode(Shortcut?.self, from: data) } else { shortcut = .standard }
        let host = d.string(forKey: "installationID") ?? UUID().uuidString.lowercased()
        d.set(host, forKey: "installationID")
        // The Keychain is touched only when a sign-in was made before.
        let flag = "chatgptSignedIn"
        nonisolated(unsafe) let store = d
        chatGPT = ChatGPTSignIn(appName: App.name, hostID: host, store: .init(
            load: { store.bool(forKey: flag) ? keys.get("chatgpt") : nil },
            save: { store.set($0 != nil, forKey: flag); _ = keys.set($0, "chatgpt") }))
        signedIn = d.bool(forKey: flag)
        if d === UserDefaults.standard { AppLanguage.use(languageCode) }
    }

    var languageCode: String { language.isEmpty ? AppLanguage.system : language }

    // MARK: Model

    /// The local entry keeps its model per address, so switching servers brings the right one back.
    private var slot: String { provider == .compatible ? "compatible|" + Connection.normalized(address) : provider.rawValue }
    var model: String {
        get { models[slot] ?? "" }
        set { models[slot] = newValue }
    }
    var tools: Models.ToolSupport? {
        get { toolSupport[slot + "|" + model].flatMap(Models.ToolSupport.init) }
        set { toolSupport[slot + "|" + model] = newValue?.rawValue }
    }
    /// Names the connection and model a check was started for, so a late answer is not
    /// written down for another one.
    var current: String { slot + "|" + model }
    private var keyAccount: String { "key." + slot }
    var hasKey: Bool { savedKeys.contains(keyAccount) }
    @discardableResult
    func saveKey(_ key: String) -> Bool {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard keys.set(k.isEmpty ? nil : Data(k.utf8), keyAccount) else { return false }
        if k.isEmpty { savedKeys.remove(keyAccount) } else { savedKeys.insert(keyAccount) }
        return true
    }

    // MARK: Additional headers

    /// Kept per address like the key, so another server never gets them.
    private var headerAccount: String { "headers." + slot }
    var headerNames: [String] { headerNameLists[slot] ?? [] }

    nonisolated private static func headers(_ keys: KeyStore, _ account: String) throws -> [ExtraHeader] {
        guard let d = keys.get(account), let all = try? JSONDecoder().decode([ExtraHeader].self, from: d) else {
            throw ModelError.message(L("The additional headers could not be read from the Keychain.", "Не вдалося прочитати додаткові заголовки з В’язки."))
        }
        return all
    }
    private func keepHeaders(_ all: [ExtraHeader]) throws {
        guard keys.set(all.isEmpty ? nil : try JSONEncoder().encode(all), headerAccount) else {
            throw ModelError.message(L("The Keychain did not accept the change.", "В’язка не прийняла зміну."))
        }
        headerNameLists[slot] = all.isEmpty ? nil : all.map(\.name)
    }
    /// One with the same name takes the place of the earlier one.
    func addHeaders(_ new: [ExtraHeader]) throws {
        if let p = new.lazy.compactMap(\.problem).first { throw ModelError.message(p) }
        var all = headerNames.isEmpty ? [] : try Self.headers(keys, headerAccount)
        for h in new {
            if let i = all.firstIndex(where: { $0.name.lowercased() == h.name.lowercased() }) { all[i] = h } else { all.append(h) }
        }
        try keepHeaders(all)
    }
    func removeHeader(_ name: String) throws {
        try keepHeaders(headerNames.count < 2 ? [] : try Self.headers(keys, headerAccount).filter { $0.name != name })
    }

    var connection: Connection {
        let headerAccount = headerAccount, hasHeaders = provider == .compatible && !headerNames.isEmpty
        let account = keyAccount, has = hasKey, keys = keys, signIn = chatGPT, isPlan = provider == .chatgpt
        return Connection(provider: provider, address: address, model: model, thinking: thinking, headers: { hasHeaders ? try Self.headers(keys, headerAccount) : [] }) {
            if isPlan { return try await signIn.accessToken() }
            return has ? String(decoding: keys.get(account) ?? Data(), as: UTF8.self) : ""
        }
    }

    /// What is missing before a task can run.
    var missing: String? {
        switch provider {
        case .compatible where Connection.normalized(address).isEmpty: return L("Choose where your AI model runs: on this Mac (Ollama, LM Studio), on your own server, or at a provider.", "Виберіть, де працює ваша модель ШІ: на цьому Mac (Ollama, LM Studio), на власному сервері чи в онлайн-сервісі.")
        case .openai where !hasKey, .anthropic where !hasKey, .gemini where !hasKey: return L("Add your \(provider.title) key in Settings.", "Додайте ключ \(provider.title) у налаштуваннях.")
        case .chatgpt where !signedIn: return L("Sign in with ChatGPT in Settings.", "Увійдіть через ChatGPT у налаштуваннях.")
        default: return model.isEmpty ? L("Choose a model in Settings.", "Виберіть модель у налаштуваннях.") : nil
        }
    }
}
