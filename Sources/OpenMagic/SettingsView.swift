import AppKit
import MagicCore
import ServiceManagement
import SwiftUI

@MainActor
enum SettingsWindow {
    private static var window: NSWindow?
    private static let page = PageChoice()
    static func show(_ p: SettingsView.Page? = nil, quietly: Bool = false) {
        if let p { page.page = p }
        if window == nil {
            let host = NSHostingController(rootView: SettingsView(choice: page))
            host.safeAreaRegions = []      // the content reaches under the title bar
            let w = NSWindow(contentViewController: host)
            w.title = "\(App.name) Settings"
            w.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            w.setContentSize(NSSize(width: SettingsView.size.width, height: SettingsView.size.height))
            w.center()
            window = w
        }
        if quietly { window?.orderBack(nil); return }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
    }
}

@MainActor final class PageChoice: ObservableObject { @Published var page: SettingsView.Page = .model }

struct SettingsView: View {
    static let size = CGSize(width: 760, height: 580)

    enum Page: String, CaseIterable, Identifiable {
        case model, general, safety
        var id: String { rawValue }
        var title: String { switch self { case .model: "AI model"; case .general: "General"; case .safety: "Safety" } }
        var icon: String { switch self { case .model: "sparkles"; case .general: "gearshape.fill"; case .safety: "lock.shield.fill" } }
        var color: Color { switch self { case .model: Style.spectrum[1]; case .general: .gray; case .safety: .green } }
    }

    @ObservedObject var choice: PageChoice
    @ObservedObject private var s = Settings.shared
    @State private var key = ""
    @State private var list: [ModelInfo] = []
    @State private var check: Check = .idle
    @State private var signingIn: Task<Void, Never>?
    @State private var signInError: String?
    @State private var atLogin = SMAppService.mainApp.status == .enabled
    @State private var loginProblem: String?

    enum Check: Equatable { case idle, running(String), ok(String), failed(String) }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch choice.page {
                    case .model: modelPage
                    case .general: generalPage
                    case .safety: safetyPage
                    }
                }
                .padding(.horizontal, 26).padding(.top, 34).padding(.bottom, 26)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .ignoresSafeArea()
        .onChange(of: s.provider) { _, _ in key = ""; list = []; check = .idle; signInError = nil }
        .onChange(of: s.address) { _, _ in key = ""; list = []; check = .idle }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 3) {
            VStack(spacing: 8) {
                MagicGlyph(size: 58).shadow(color: Style.spectrum[1].opacity(0.35), radius: 10, y: 4)
                Text(App.name).font(.system(size: 15, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 48).padding(.bottom, 20)
            ForEach(Page.allCases) { p in
                Button { choice.page = p } label: {
                    HStack(spacing: 9) {
                        badge(p.icon, p.color, 22)
                        Text(p.title).font(.system(size: 13, weight: choice.page == p ? .semibold : .regular))
                        Spacer(minLength: 0)
                        if p == .model, s.missing != nil { Circle().fill(.orange).frame(width: 7, height: 7).accessibilityLabel("Needs setting up") }
                    }
                    .padding(.horizontal, 8).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(choice.page == p ? 0.09 : 0)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(choice.page == p ? .isSelected : [])
            }
            Spacer()
            Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–")")
                .font(.system(size: 11)).foregroundStyle(.tertiary).frame(maxWidth: .infinity)
        }
        .padding(12)
        .frame(width: 186)
        .frame(maxHeight: .infinity)
        .background(SidebarMaterial())
    }

    // MARK: AI model

    @ViewBuilder private var modelPage: some View {
        heading("AI model", "Choose who does the thinking. You can change it at any time.")
        HStack(spacing: 8) { ForEach([Provider.compatible, .chatgpt, .openai, .anthropic, .gemini]) { tile($0) } }
        card {
            connection
            line
            modelRow
            if s.provider == .compatible {
                line
                row("Think before acting", "Better on hard tasks, much slower") { Toggle("", isOn: $s.thinking).labelsHidden().toggleStyle(.switch).controlSize(.small) }
            }
        }
        statusCard
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: s.connection.isLocal ? "lock.fill" : "cloud.fill").font(.system(size: 11)).foregroundStyle(s.connection.isLocal ? Color.green : .secondary)
            small(s.connection.isLocal ? "The model runs on this Mac. Nothing leaves it."
                  : "Your request, file names and whatever the assistant reads to do the task go to \(s.provider == .compatible ? "this server" : s.provider == .chatgpt ? "OpenAI" : s.provider.title). It does not upload the files themselves.")
        }
        .padding(.horizontal, 4)
    }

    private func tile(_ p: Provider) -> some View {
        let on = s.provider == p
        let (icon, name): (String, String) = switch p {
        case .compatible: ("desktopcomputer", "Local or own")
        case .chatgpt: ("person.crop.circle.badge.checkmark", "ChatGPT plan")
        case .openai: ("key.fill", "OpenAI")
        case .anthropic: ("key.fill", "Anthropic")
        case .gemini: ("key.fill", "Gemini")
        }
        return Button { s.provider = p } label: {
            VStack(spacing: 7) {
                Image(systemName: icon).font(.system(size: 18, weight: .medium)).frame(height: 22)
                    .foregroundStyle(on ? AnyShapeStyle(Style.gradient) : AnyShapeStyle(.secondary))
                Text(name).font(.system(size: 11.5, weight: on ? .semibold : .regular)).lineLimit(1).minimumScaleFactor(0.85)
            }
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity).frame(height: 68)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Self.cardFill))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(on ? AnyShapeStyle(Style.gradient) : AnyShapeStyle(Color.primary.opacity(0.08)), lineWidth: on ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    @ViewBuilder private var connection: some View {
        switch s.provider {
        case .compatible:
            row("Address") {
                field { TextField("", text: $s.address, prompt: Text("http://localhost:11434/v1")).autocorrectionDisabled() }
                Menu {
                    Button("Ollama") { s.address = "http://localhost:11434/v1" }
                    Button("LM Studio") { s.address = "http://localhost:1234/v1" }
                    Button("llama.cpp server") { s.address = "http://localhost:8080/v1" }
                    Divider()
                    Button("OpenRouter") { s.address = "https://openrouter.ai/api/v1" }
                    Button("Groq") { s.address = "https://api.groq.com/openai/v1" }
                    Button("Mistral") { s.address = "https://api.mistral.ai/v1" }
                    Button("DeepSeek") { s.address = "https://api.deepseek.com/v1" }
                } label: { Text("Presets") }.frame(width: Self.side)
            }
            line
            keyRow("If the server needs it")
            if Connection.sendsKeyInClear(s.address), s.hasKey {
                warning("This address is not encrypted: others on the same network could read the key and your requests.")
            }
        case .openai: keyRow("platform.openai.com")
        case .anthropic: keyRow("platform.claude.com")
        case .gemini: keyRow("aistudio.google.com")
        case .chatgpt:
            row("Account", s.signedIn ? "Using ChatGPT plan" : "Uses your ChatGPT plan, no key needed") {
                if s.signedIn {
                    Link("Manage usage", destination: URL(string: "https://chatgpt.com/settings/usage")!).font(.system(size: 12))
                    Button("Sign out") { Task { await s.chatGPT.signOut(); s.signedIn = false; list = []; check = .idle } }
                } else if let t = signingIn {
                    ProgressView().controlSize(.small)
                    small("Finish in your browser…")
                    Button("Cancel") { t.cancel() }
                } else {
                    Button("Continue with ChatGPT") { signIn() }.buttonStyle(.borderedProminent)
                }
            }
            if let e = signInError { warning(e) }
        }
    }

    private func keyRow(_ hint: String) -> some View {
        row("Key", hint) {
            if s.hasKey {
                Label("Saved in Keychain", systemImage: "checkmark.circle.fill").font(.system(size: 12)).foregroundStyle(.green)
                Button("Remove") { if s.saveKey("") { check = .idle } else { check = .failed("The key could not be removed from the Keychain.") } }
            } else {
                field { SecureField("", text: $key, prompt: Text("Paste your key")).onSubmit(saveKey) }
                Button(action: saveKey) { Text("Save").frame(maxWidth: .infinity) }.frame(width: Self.side).disabled(key.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private func saveKey() {
        guard s.saveKey(key) else { check = .failed("The key could not be saved in the Keychain."); return }
        key = ""; loadModels()
    }

    @State private var choosing = false
    private var modelRow: some View {
        row("Model") {
            field { TextField("", text: Binding(get: { s.model }, set: { s.model = $0; check = .idle }), prompt: Text("Name of the model")).autocorrectionDisabled() }
            if list.count > 20 {
                Button { choosing = true } label: { Text("Choose…").frame(maxWidth: .infinity) }.frame(width: Self.side)
                    .popover(isPresented: $choosing, arrowEdge: .trailing) { ModelPicker(list: list) { s.model = $0; check = .idle; choosing = false } }
            } else if !list.isEmpty {
                Menu("Choose") { ForEach(list) { m in Button(m.name) { s.model = m.id; check = .idle } } }.frame(width: Self.side)
            } else {
                Button(action: loadModels) { Text("Show models").frame(maxWidth: .infinity) }.frame(width: Self.side)
            }
        }
    }

    /// One place that says whether the app is ready, with the button that finds out.
    private var statusCard: some View {
        let (icon, color, title, text): (String, Color, String, String) = switch check {
        case .running(let t): ("ellipsis", .gray, t, "")
        case .failed(let t): ("exclamationmark", .orange, "Something is not right", t)
        case .ok(let t) where s.tools == .yes: ("checkmark", .green, "Ready", t)
        case .ok(let t): ("checkmark", .gray, t, s.model.isEmpty ? "Now choose a model." : "Now check the connection.")
        case .idle:
            if let m = s.missing { ("arrow.up", .orange, "One more step", m.replacingOccurrences(of: " in Settings", with: "")) }
            else if s.tools == .no { ("wrench.and.screwdriver.fill", .orange, "This model cannot use tools", "It can talk about your files but not work on them. Choose another one, for example a recent Qwen or Gemma.") }
            else if s.tools == .yes { ("checkmark", .green, "Ready", "This model was checked and can use tools.") }
            else { ("questionmark", .gray, "Not checked yet", "Try the model once to see that it answers and can use tools.") }
        }
        return HStack(spacing: 12) {
            ZStack {
                Circle().fill(color.gradient).frame(width: 30, height: 30)
                if case .running = check { ProgressView().controlSize(.small).tint(.white) }
                else { Image(systemName: icon).font(.system(size: 13, weight: .bold)).foregroundStyle(.white) }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                if !text.isEmpty { small(text).textSelection(.enabled) }
            }
            Spacer(minLength: 8)
            Button("Check connection", action: runCheck).disabled(s.missing != nil || isRunning)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(color.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(color.opacity(0.25), lineWidth: 1))
    }
    private var isRunning: Bool { if case .running = check { true } else { false } }

    /// An answer that comes after the connection was changed is dropped.
    private func loadModels() {
        let c = s.connection, provider = s.provider, address = s.address
        check = .running("Asking for the list…")
        Task {
            let r: Result<[ModelInfo], Error>
            do { r = .success(try await Models.list(c)) } catch { r = .failure(error) }
            guard s.provider == provider, s.address == address else { return }
            switch r {
            case .success(let l):
                list = l
                if s.model.isEmpty, l.count == 1 { s.model = l[0].id }
                check = l.isEmpty ? .failed("The server has no models yet.") : .ok("\(l.count) model\(l.count == 1 ? "" : "s") available")
            case .failure(let e): check = .failed(e.localizedDescription)
            }
        }
    }

    private func runCheck() {
        let c = s.connection, what = s.current
        check = .running("Trying the model…")
        Task {
            let r: Result<Models.ToolSupport, Error>
            do { r = .success(try await Models.checkTools(c)) } catch { r = .failure(error) }
            guard s.current == what else { return }
            switch r {
            case .success(let t): s.tools = t; check = .idle      // the card then shows what was found
            case .failure(let e): check = .failed(e.localizedDescription)
            }
        }
    }

    private func signIn() {
        signInError = nil
        signingIn = Task {
            do {
                try await s.chatGPT.signIn { u in DispatchQueue.main.async { NSWorkspace.shared.open(u) } }
                s.signedIn = true
                if s.provider == .chatgpt { loadModels() }
            } catch is CancellationError {} catch { signInError = error.localizedDescription }
            signingIn = nil
            SettingsWindow.show()
        }
    }

    // MARK: General

    @ViewBuilder private var generalPage: some View {
        heading("General", "How to call \(App.name), and how it talks to you.")
        card {
            row("Shortcut", "Takes the files selected in Finder") { ShortcutField(shortcut: $s.shortcut) }
            if HotKey.shared.failed { warning("Another app already uses this shortcut. Choose a different one.") }
            line
            row("Language of questions", "When the app needs your yes or no") {
                Picker("", selection: $s.language) {
                    Text("Same as this Mac").tag("")
                    Divider()
                    ForEach(Phrases.languages, id: \.code) { Text($0.name).tag($0.code) }
                }
                .labelsHidden().fixedSize()
            }
            line
            row("Open at login", "Waits quietly in the menu bar") {
                Toggle("", isOn: Binding(get: { atLogin }, set: setLogin)).labelsHidden().toggleStyle(.switch).controlSize(.small)
            }
            if let p = loginProblem { warning(p) }
        }
        Text("Three ways to start").font(.system(size: 13, weight: .semibold)).padding(.top, 4).padding(.leading, 4)
        card {
            point("contextualmenu.and.cursorarrow", .blue, "Right-click files in Finder", "Services → \(App.name)")
            line
            point("keyboard", Style.spectrum[1], "Press the shortcut", "With files selected. macOS asks once whether \(App.name) may see the selection in Finder.")
            line
            point("menubar.rectangle", .pink, "Click the star in the menu bar", "It takes the selected files too. Right-click it for settings.")
        }
    }

    private func setLogin(_ on: Bool) {
        loginProblem = nil
        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
        catch { loginProblem = "macOS did not accept this: \(error.localizedDescription)" }
        atLogin = SMAppService.mainApp.status == .enabled
        if on, SMAppService.mainApp.status == .requiresApproval { loginProblem = "Allow \(App.name) in System Settings → General → Login Items." }
    }

    // MARK: Safety

    @ViewBuilder private var safetyPage: some View {
        heading("Safety", "These limits do not depend on the model behaving well.")
        card {
            point("lock.fill", .blue, "Your files are locked", "The assistant can only add new files next to the ones you picked.")
            line
            point("hand.raised.fill", .orange, "It asks first", "To delete, replace, move or change something it needs your yes, and only for the files it names.")
            line
            point("trash.fill", .gray, "The earlier version is kept", "After a yes, what was there before goes to the Trash. The question says so when that is not possible.")
            line
            point("network.slash", .green, "No way out", "Commands have no internet and cannot reach your other apps unless you allow it. Passwords, keys and mail stay closed.")
        }
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            small("Installing software and changing Mac settings run without these limits after your yes. Keep backups of important files.")
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.orange.opacity(0.10)))
    }

    // MARK: Pieces

    /// The buttons beside the fields share one width, so the fields line up.
    private static let side: CGFloat = 104

    private static let cardFill = Color(nsColor: .init(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .white.withAlphaComponent(0.06) : .white })

    private func heading(_ t: String, _ sub: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(t).font(.system(size: 22, weight: .bold))
            Text(sub).font(.system(size: 13)).foregroundStyle(.secondary)
        }
        .padding(.leading, 4)
    }

    private func card<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 11, content: content)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Self.cardFill))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
    }
    private var line: some View { Divider().opacity(0.6) }

    private func row<C: View>(_ title: String, _ sub: String = "", @ViewBuilder _ control: () -> C) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13))
                if !sub.isEmpty { Text(sub).font(.system(size: 11)).foregroundStyle(.secondary) }
            }
            .fixedSize()
            Spacer(minLength: 12)
            HStack(spacing: 8, content: control)
        }
        .frame(minHeight: 28)
        .accessibilityElement(children: .contain)
    }

    private func field<C: View>(@ViewBuilder _ f: () -> C) -> some View {
        f().textFieldStyle(.plain).labelsHidden().font(.system(size: 12.5))
            .padding(.horizontal, 9).frame(height: 27)
            .frame(width: 245)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
    }

    private func badge(_ icon: String, _ c: Color, _ size: CGFloat) -> some View {
        Image(systemName: icon).font(.system(size: size * 0.5, weight: .semibold)).foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.27, style: .continuous).fill(c.gradient))
    }
    private func point(_ icon: String, _ c: Color, _ t: String, _ sub: String) -> some View {
        HStack(spacing: 12) {
            badge(icon, c, 30)
            VStack(alignment: .leading, spacing: 2) { Text(t).font(.system(size: 13, weight: .medium)); small(sub) }
        }
    }
    private func small(_ t: String) -> some View {
        Text(t).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
    private func warning(_ t: String) -> some View {
        Label { Text(t).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "exclamationmark.triangle.fill") }
            .font(.system(size: 12)).foregroundStyle(.orange)
    }
}

private struct SidebarMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView { let v = NSVisualEffectView(); v.material = .sidebar; v.blendingMode = .behindWindow; return v }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

/// Services such as OpenRouter offer hundreds of models: too many for a menu.
struct ModelPicker: View {
    let list: [ModelInfo]
    let pick: (String) -> Void
    @State private var search = ""
    @FocusState private var typing: Bool

    static func matches(_ list: [ModelInfo], _ search: String) -> [ModelInfo] {
        let words = search.lowercased().split(separator: " ")
        return list.filter { m in words.allSatisfy { m.id.lowercased().contains($0) || m.name.lowercased().contains($0) } }
    }

    var body: some View {
        let found = Self.matches(list, search)
        VStack(spacing: 0) {
            TextField("", text: $search, prompt: Text("Search \(list.count) models")).textFieldStyle(.roundedBorder).focused($typing)
                .onSubmit { if let m = found.first { pick(m.id) } }.padding(10)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(found) { m in
                        Button { pick(m.id) } label: {
                            Text(m.name).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 5).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    if found.isEmpty { Text("No model with this name").font(.system(size: 12)).foregroundStyle(.secondary).padding(12) }
                }
            }
        }
        .frame(width: 320, height: 340)
        .onAppear { typing = true }
    }
}
