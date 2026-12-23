import AppKit
import MagicCore
import Security
import ServiceManagement
import SwiftUI

/// Keys and sign-ins live in the Keychain under the app's own name.
struct KeyStore: Sendable {
    var get: @Sendable (String) -> Data?
    var set: @Sendable (Data?, String) -> Void
    static let keychain = KeyStore(get: { Keychain.get($0) }, set: { Keychain.set($0, for: $1) })
}

enum Keychain {
    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: App.id, kSecAttrAccount as String: account]
    }
    static func set(_ value: Data?, for account: String) {
        SecItemDelete(query(account) as CFDictionary)
        guard let value, !value.isEmpty else { return }
        var q = query(account)
        q[kSecValueData as String] = value
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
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
    /// "" = the Mac's language.
    @Published var language: String { didSet { d.set(language, forKey: "language") } }
    @Published var shortcut: Shortcut? { didSet { d.set((try? JSONEncoder().encode(shortcut)) ?? Data(), forKey: "shortcut"); HotKey.shared.register(shortcut) } }
    @Published private var models: [String: String] { didSet { d.set(models, forKey: "models") } }
    /// What the check found: "yes" or "no" per provider, address and model.
    @Published private var toolSupport: [String: String] { didSet { d.set(toolSupport, forKey: "toolSupport") } }
    /// Which key fields are filled, without reading the keys themselves.
    @Published private(set) var savedKeys: Set<String> { didSet { d.set(Array(savedKeys), forKey: "savedKeys") } }
    @Published var signedIn = false

    let chatGPT: ChatGPTSignIn

    init(defaults d: UserDefaults = .standard, keys: KeyStore = .keychain) {
        self.d = d; self.keys = keys
        provider = Provider(rawValue: d.string(forKey: "provider") ?? "") ?? .compatible
        address = d.string(forKey: "address") ?? "http://localhost:11434/v1"
        thinking = d.bool(forKey: "thinking")
        language = d.string(forKey: "language") ?? ""
        models = d.dictionary(forKey: "models") as? [String: String] ?? [:]
        toolSupport = d.dictionary(forKey: "toolSupport") as? [String: String] ?? [:]
        savedKeys = Set(d.stringArray(forKey: "savedKeys") ?? [])
        if let data = d.data(forKey: "shortcut") { shortcut = try? JSONDecoder().decode(Shortcut?.self, from: data) } else { shortcut = .standard }
        let host = d.string(forKey: "installationID") ?? UUID().uuidString.lowercased()
        d.set(host, forKey: "installationID")
        // The Keychain is touched only when a sign-in was made before.
        let flag = "chatgptSignedIn"
        nonisolated(unsafe) let store = d
        chatGPT = ChatGPTSignIn(appName: App.name, hostID: host, store: .init(
            load: { store.bool(forKey: flag) ? keys.get("chatgpt") : nil },
            save: { store.set($0 != nil, forKey: flag); keys.set($0, "chatgpt") }))
        signedIn = d.bool(forKey: flag)
    }

    var languageCode: String { language.isEmpty ? Phrases.systemLanguage : language }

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
    private var keyAccount: String { "key." + slot }
    var hasKey: Bool { savedKeys.contains(keyAccount) }
    func saveKey(_ key: String) {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        keys.set(k.isEmpty ? nil : Data(k.utf8), keyAccount)
        if k.isEmpty { savedKeys.remove(keyAccount) } else { savedKeys.insert(keyAccount) }
    }

    var connection: Connection {
        let account = keyAccount, has = hasKey, keys = keys, signIn = chatGPT, isPlan = provider == .chatgpt
        return Connection(provider: provider, address: address, model: model, thinking: thinking) {
            if isPlan { return try await signIn.accessToken() }
            return has ? String(decoding: keys.get(account) ?? Data(), as: UTF8.self) : ""
        }
    }

    /// What is missing before a task can run.
    var missing: String? {
        switch provider {
        case .compatible where Connection.normalized(address).isEmpty: return "Choose where your AI model runs: on this Mac (Ollama, LM Studio), on your own server, or at a provider."
        case .openai where !hasKey, .anthropic where !hasKey, .gemini where !hasKey: return "Add your \(provider.title) key in Settings."
        case .chatgpt where !signedIn: return "Sign in with ChatGPT in Settings."
        default: return model.isEmpty ? "Choose a model in Settings." : nil
        }
    }
}

// MARK: - Window

@MainActor
enum SettingsWindow {
    private static var window: NSWindow?
    static func show() {
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
            w.title = "\(App.name) Settings"
            w.styleMask = [.titled, .closable, .miniaturizable]
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
    }
}

struct SettingsView: View {
    @ObservedObject private var s = Settings.shared
    @State private var key = ""
    @State private var list: [ModelInfo] = []
    @State private var check: Check = .idle
    @State private var signingIn: Task<Void, Never>?
    @State private var signInError: String?
    @State private var atLogin = SMAppService.mainApp.status == .enabled

    enum Check: Equatable { case idle, running(String), ok(String), failed(String) }

    var body: some View {
        Form {
            Section {
                Picker("Connection", selection: $s.provider) {
                    ForEach(Provider.allCases) { Text($0.title).tag($0) }
                }
                connection
                modelRow
                checkRow
            } header: { Text("AI model") } footer: { privacy }

            Section {
                LabeledContent("Shortcut") { ShortcutField(shortcut: $s.shortcut) }
                if HotKey.shared.failed { note("Another app already uses this shortcut. Choose a different one.", .orange) }
                Toggle("Open at login", isOn: $atLogin)
                    .onChange(of: atLogin) { _, on in
                        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
                        catch { atLogin = SMAppService.mainApp.status == .enabled }
                    }
                Picker("Language of questions", selection: $s.language) {
                    Text("Same as this Mac").tag("")
                    ForEach(Phrases.languages, id: \.code) { Text($0.name).tag($0.code) }
                }
            } header: { Text("General") } footer: {
                note("The shortcut takes the files selected in Finder; macOS asks once whether \(App.name) may read the selection. You can also right-click files: Services → \(App.name).")
            }

            Section("Safety") {
                VStack(alignment: .leading, spacing: 8) {
                    point("lock.fill", "Files you already have are locked. The assistant can only add new ones next to them.")
                    point("hand.raised.fill", "To delete, replace, move or change something, it asks you first, and only for the files it names.")
                    point("trash.fill", "The earlier version goes to the Trash.")
                    point("network.slash", "Its commands have no internet and cannot reach your other apps, unless you say yes.")
                    note("Installing software or changing Mac settings runs without these limits after your yes. Keep backups of important files.")
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 540, height: 690)
        .onChange(of: s.provider) { _, _ in key = ""; list = []; check = .idle }
        .onChange(of: s.address) { _, _ in list = []; check = .idle }
    }

    // MARK: Model

    @ViewBuilder private var connection: some View {
        switch s.provider {
        case .compatible:
            HStack {
                TextField("Address", text: $s.address, prompt: Text("http://localhost:11434/v1"))
                    .autocorrectionDisabled()
                Menu("Common") {
                    Button("Ollama") { s.address = "http://localhost:11434/v1" }
                    Button("LM Studio") { s.address = "http://localhost:1234/v1" }
                    Button("llama.cpp server") { s.address = "http://localhost:8080/v1" }
                }
                .fixedSize()
            }
            keyRow(optional: true)
            if Connection.sendsKeyInClear(s.address), s.hasKey {
                note("This address is not encrypted: others on the same network could read the key and your requests.", .orange)
            }
            Toggle("Let the model think first (better on hard tasks, much slower)", isOn: $s.thinking)
        case .openai, .anthropic, .gemini:
            keyRow(optional: false)
        case .chatgpt:
            LabeledContent("ChatGPT") {
                if s.signedIn {
                    HStack {
                        Text("Using ChatGPT plan").foregroundStyle(.secondary)
                        Link("Manage usage", destination: URL(string: "https://chatgpt.com/settings/usage")!)
                        Button("Sign out") { Task { await s.chatGPT.signOut(); s.signedIn = false; list = [] } }
                    }
                } else if let t = signingIn {
                    HStack { ProgressView().controlSize(.small); Text("Finish in your browser…").foregroundStyle(.secondary); Button("Cancel") { t.cancel() } }
                } else {
                    Button("Continue with ChatGPT") { signIn() }
                }
            }
            if let e = signInError { note(e, .orange) }
        }
    }

    private func keyRow(optional: Bool) -> some View {
        LabeledContent(optional ? "Key (if the server needs one)" : "Key") {
            HStack {
                if s.hasKey {
                    Text("••••••••").foregroundStyle(.secondary)
                    Button("Remove") { s.saveKey(""); check = .idle }
                } else {
                    SecureField("", text: $key, prompt: Text("Paste your key")).labelsHidden().onSubmit(saveKey)
                    Button("Save", action: saveKey).disabled(key.isEmpty)
                }
            }
        }
    }

    private func saveKey() { s.saveKey(key); key = ""; check = .idle; loadModels() }

    private var modelRow: some View {
        LabeledContent("Model") {
            HStack {
                TextField("", text: Binding(get: { s.model }, set: { s.model = $0; check = .idle }), prompt: Text("Name of the model")).labelsHidden()
                if !list.isEmpty {
                    Menu("Choose") { ForEach(list) { m in Button(m.name) { s.model = m.id; check = .idle } } }.fixedSize()
                } else {
                    Button("Show models", action: loadModels)
                }
            }
        }
    }

    @ViewBuilder private var checkRow: some View {
        HStack {
            Button("Check connection", action: runCheck).disabled(s.model.isEmpty)
            switch check {
            case .idle: EmptyView()
            case .running(let t): ProgressView().controlSize(.small); Text(t).foregroundStyle(.secondary)
            case .ok(let t): Label(t, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            case .failed(let t): Label(t, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
        if s.tools == .no {
            Label("This model cannot use tools, so it can talk about your files but not work on them. Choose another one, for example a recent Qwen or Gemma.", systemImage: "wrench.and.screwdriver")
                .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var privacy: some View {
        note(s.connection.isLocal ? "The model runs on this Mac. Nothing leaves it."
             : "Your request, file names and whatever the assistant reads to do the task go to \(s.provider == .compatible ? "this server" : s.provider.title). Files themselves are not uploaded.")
    }

    private func loadModels() {
        let c = s.connection
        check = .running("Asking for the list…")
        Task {
            do {
                list = try await Models.list(c)
                if s.model.isEmpty, list.count == 1 { s.model = list[0].id }
                check = list.isEmpty ? .failed("The server has no models yet.") : .ok("\(list.count) model\(list.count == 1 ? "" : "s") available")
            } catch { check = .failed(error.localizedDescription) }
        }
    }

    private func runCheck() {
        let c = s.connection
        check = .running("Trying the model…")
        Task {
            do {
                let t = try await Models.checkTools(c)
                s.tools = t
                check = t == .yes ? .ok("Works, and can use tools") : .failed("Answers, but cannot use tools")
            } catch { check = .failed(error.localizedDescription) }
        }
    }

    private func signIn() {
        signInError = nil
        signingIn = Task {
            do {
                try await s.chatGPT.signIn { u in DispatchQueue.main.async { NSWorkspace.shared.open(u) } }
                s.signedIn = true
                loadModels()
            } catch is CancellationError {} catch { signInError = error.localizedDescription }
            signingIn = nil
            SettingsWindow.show()
        }
    }

    private func note(_ t: String, _ c: Color = .secondary) -> some View {
        Text(t).font(.callout).foregroundStyle(c).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
    }
    private func point(_ icon: String, _ t: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon).foregroundStyle(.secondary).frame(width: 18)
            Text(t).fixedSize(horizontal: false, vertical: true)
        }
    }
}
