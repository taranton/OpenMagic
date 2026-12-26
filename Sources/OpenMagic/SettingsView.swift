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
            w.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            w.setContentSize(NSSize(width: SettingsView.size.width, height: SettingsView.size.height))
            w.center()
            window = w
        }
        window?.title = L("\(App.name) Settings", "Налаштування \(App.name)")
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
        var title: String { switch self { case .model: L("AI model", "Модель ШІ"); case .general: L("General", "Загальні"); case .safety: L("Safety", "Безпека") } }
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
        .onChange(of: s.provider) { _, _ in key = ""; drafts = []; headerProblem = nil; list = []; check = .idle; signInError = nil }
        .onChange(of: s.language) { _, _ in check = .idle; loginProblem = nil }
        .onChange(of: s.address) { _, _ in key = ""; drafts = []; headerProblem = nil; list = []; check = .idle }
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
                        if p == .model, s.missing != nil { Circle().fill(.orange).frame(width: 7, height: 7).accessibilityLabel(L("Needs setting up", "Потрібно налаштувати")) }
                    }
                    .padding(.horizontal, 8).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(choice.page == p ? 0.09 : 0)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(choice.page == p ? .isSelected : [])
            }
            Spacer()
            Text(L("Version", "Версія") + " " + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–"))
                .font(.system(size: 11)).foregroundStyle(.tertiary).frame(maxWidth: .infinity)
        }
        .padding(12)
        .frame(width: 186)
        .frame(maxHeight: .infinity)
        .background(SidebarMaterial())
    }

    // MARK: AI model

    @ViewBuilder private var modelPage: some View {
        heading(L("AI model", "Модель ШІ"), L("Choose who does the thinking. You can change it at any time.", "Виберіть, хто думатиме. Змінити можна будь-коли."))
        HStack(spacing: 8) { ForEach([Provider.compatible, .chatgpt, .openai, .anthropic, .gemini]) { tile($0) } }
        card {
            connection
            line
            modelRow
            if s.provider == .compatible {
                line
                row(L("Think before acting", "Думати перед дією"), L("Better on hard tasks, much slower", "Краще для складних завдань, але значно повільніше")) { Toggle("", isOn: $s.thinking).labelsHidden().toggleStyle(.switch).controlSize(.small) }
            }
        }
        statusCard
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: s.connection.isLocal ? "lock.fill" : "cloud.fill").font(.system(size: 11)).foregroundStyle(s.connection.isLocal ? Color.green : .secondary)
            small(s.connection.isLocal ? L("The model runs on this Mac. Nothing leaves it.", "Модель працює на цьому Mac. Нічого не виходить за його межі.")
                  : L("Your request, file names and whatever the assistant reads to do the task go to \(receiver). It does not upload the files themselves.",
                      "Ваш запит, назви файлів і те, що асистент читає для завдання, надсилаються до \(receiver). Самі файли туди не передаються."))
        }
        .padding(.horizontal, 4)
    }

    private var receiver: String { s.provider == .compatible ? L("this server", "цього сервера") : s.provider == .chatgpt ? "OpenAI" : s.provider.title }

    private func tile(_ p: Provider) -> some View {
        let on = s.provider == p
        let (icon, name): (String, String) = switch p {
        case .compatible: ("desktopcomputer", L("Local or own", "Своя модель"))
        case .chatgpt: ("person.crop.circle.badge.checkmark", L("ChatGPT plan", "План ChatGPT"))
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
            row(L("Address", "Адреса")) {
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
                } label: { Text(L("Presets", "Вибрати")) }.frame(width: Self.side)
            }
            line
            keyRow(L("If the server needs it", "Якщо потрібен"))
            if Connection.sendsKeyInClear(s.address), s.hasKey {
                warning(L("This address is not encrypted: others on the same network could read the key and your requests.", "Ця адреса без шифрування: інші в тій самій мережі можуть прочитати ключ і ваші запити."))
            }
            line
            headerRows
        case .openai: keyRow("platform.openai.com")
        case .anthropic: keyRow("platform.claude.com")
        case .gemini:
            keyRow("aistudio.google.com")
            if !s.hasKey {
                line
                row(L("No key yet?", "Ще немає ключа?"), L("Free with a Google account, with a daily limit", "Безкоштовно з обліковим записом Google, з денним лімітом")) {
                    Link(L("Get a free key", "Отримати ключ"), destination: URL(string: "https://aistudio.google.com/apikey")!).font(.system(size: 12))
                }
            }
            small(L("With a free key, Google may use what is sent to improve its products, and people may read it. Don't use it for private documents.",
                    "З безкоштовним ключем Google може використовувати надіслане для поліпшення своїх продуктів, і це можуть читати люди. Не беріть його для приватних документів."))
                .frame(maxWidth: .infinity, alignment: .leading)
        case .chatgpt:
            row(L("Account", "Обліковий запис"), s.signedIn ? L("Using ChatGPT plan", "Використовується підписка ChatGPT") : L("Uses your ChatGPT plan, no key needed", "Ваша підписка ChatGPT, без ключа")) {
                if s.signedIn {
                    Link(L("Manage usage", "Використання"), destination: URL(string: "https://chatgpt.com/settings/usage")!).font(.system(size: 12))
                    Button(L("Sign out", "Вийти")) { Task { await s.chatGPT.signOut(); s.signedIn = false; list = []; check = .idle } }
                } else if let t = signingIn {
                    ProgressView().controlSize(.small)
                    small(L("Finish in your browser…", "Завершіть у браузері…"))
                    Button(L("Cancel", "Скасувати")) { t.cancel() }
                } else {
                    Button(L("Continue with ChatGPT", "Увійти через ChatGPT")) { signIn() }.buttonStyle(.borderedProminent)
                }
            }
            if let e = signInError { warning(e) }
        }
    }

    // MARK: Additional headers (folded: only a server behind a gate needs them)

    private struct Draft: Identifiable { let id = UUID(); var name = "", value = "" }
    /// Said right there: the status card may be out of sight below.
    @State private var headerProblem: String?
    @State private var showHeaders = false
    @State private var drafts: [Draft] = []

    @ViewBuilder private var headerRows: some View {
        Button { showHeaders.toggle(); if showHeaders, drafts.isEmpty, s.headerNames.isEmpty { drafts = [Draft()] } } label: {
            HStack(spacing: 7) {
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).rotationEffect(.degrees(showHeaders ? 90 : 0))
                Text(L("Additional headers", "Додаткові заголовки")).font(.system(size: 13))
                Spacer(minLength: 8)
                Text(s.headerNames.isEmpty ? L("For a server behind a gate", "Для сервера за захистом") : L("Saved: \(s.headerNames.count)", "Збережено: \(s.headerNames.count)"))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .frame(minHeight: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(showHeaders ? L("shown", "показано") : L("hidden", "сховано"))
        if !s.headerNames.isEmpty, !ExtraHeader.maySend(to: s.address) {
            warning(L("The additional headers are not sent: this address is not encrypted. Use one that begins with https.", "Додаткові заголовки не надсилаються: ця адреса без шифрування. Потрібна адреса, що починається з https."))
        }
        if showHeaders {
            ForEach(s.headerNames, id: \.self) { n in
                HStack(spacing: 8) {
                    Text(n).font(.system(size: 12.5)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 8)
                    Label(L("Saved in Keychain", "Збережено у В’язці"), systemImage: "checkmark.circle.fill").font(.system(size: 12)).foregroundStyle(.green)
                    Button(L("Remove", "Вилучити")) { change { try s.removeHeader(n) } }.accessibilityLabel(L("Remove \(n)", "Вилучити \(n)"))
                }
            }
            ForEach($drafts) { $h in
                HStack(spacing: 8) {
                    field(nil) { TextField("", text: $h.name, prompt: Text(L("Name", "Назва"))).autocorrectionDisabled() }
                    field(nil) { SecureField("", text: $h.value, prompt: Text(L("Value", "Значення"))).onSubmit(saveHeaders) }
                    Button { let id = h.id; drafts.removeAll { $0.id == id } } label: { Image(systemName: "minus.circle").foregroundStyle(.secondary) }
                        .buttonStyle(.plain).accessibilityLabel(L("Remove this line", "Вилучити цей рядок"))
                }
            }
            if let p = headerProblem { warning(p) }
            HStack(spacing: 8) {
                Menu(L("Add", "Додати")) {
                    Button(L("Cloudflare Access", "Cloudflare Access")) {
                        drafts.removeAll { $0.name.isEmpty && $0.value.isEmpty }
                        let have = Set((s.headerNames + drafts.map(\.name)).map { $0.lowercased() })
                        drafts += ExtraHeader.cloudflareAccess.filter { !have.contains($0.lowercased()) }.map { Draft(name: $0) }
                    }
                    Button(L("Other", "Інший")) { drafts.append(Draft()) }
                }
                .frame(width: 110)
                Spacer(minLength: 8)
                if !drafts.isEmpty {
                    Button(action: saveHeaders) { Text(L("Save", "Зберегти")).frame(maxWidth: .infinity) }.frame(width: Self.side)
                        .disabled(drafts.allSatisfy { $0.value.trimmingCharacters(in: .whitespaces).isEmpty })
                }
            }
        }
    }

    private func change(_ act: () throws -> Void) { do { try act(); check = .idle; headerProblem = nil } catch { headerProblem = error.localizedDescription } }
    private func saveHeaders() {
        change { try s.addHeaders(drafts.filter { !($0.name.isEmpty && $0.value.isEmpty) }.map { ExtraHeader(name: $0.name, value: $0.value) }); drafts = [] }
    }

    private func keyRow(_ hint: String) -> some View {
        row(L("Key", "Ключ"), hint) {
            if s.hasKey {
                Label(L("Saved in Keychain", "Збережено у В’язці"), systemImage: "checkmark.circle.fill").font(.system(size: 12)).foregroundStyle(.green)
                Button(L("Remove", "Вилучити")) { if s.saveKey("") { check = .idle } else { check = .failed(L("The key could not be removed from the Keychain.", "Не вдалося вилучити ключ із В’язки.")) } }
            } else {
                field { SecureField("", text: $key, prompt: Text(L("Paste your key", "Вставте ключ"))).onSubmit(saveKey) }
                Button(action: saveKey) { Text(L("Save", "Зберегти")).frame(maxWidth: .infinity) }.frame(width: Self.side).disabled(key.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private func saveKey() {
        guard s.saveKey(key) else { check = .failed(L("The key could not be saved in the Keychain.", "Не вдалося зберегти ключ у В’язці.")); return }
        key = ""; loadModels()
    }

    @State private var choosing = false
    private var modelRow: some View {
        row(L("Model", "Модель")) {
            field { TextField("", text: Binding(get: { s.model }, set: { s.model = $0; check = .idle }), prompt: Text(L("Name of the model", "Назва моделі"))).autocorrectionDisabled() }
            if list.count > 20 {
                Button { choosing = true } label: { Text(L("Choose…", "Вибрати…")).frame(maxWidth: .infinity) }.frame(width: Self.side)
                    .popover(isPresented: $choosing, arrowEdge: .trailing) { ModelPicker(list: list) { s.model = $0; check = .idle; choosing = false } }
            } else if !list.isEmpty {
                Menu(L("Choose", "Вибрати")) { ForEach(list) { m in Button(m.name) { s.model = m.id; check = .idle } } }.frame(width: Self.side)
            } else {
                Button(action: loadModels) { Text(L("Show models", "Показати")).frame(maxWidth: .infinity) }.frame(width: Self.side)
            }
        }
    }

    /// One place that says whether the app is ready, with the button that finds out.
    private var statusCard: some View {
        let (icon, color, title, text): (String, Color, String, String) = switch check {
        case .running(let t): ("ellipsis", .gray, t, "")
        case .failed(let t): ("exclamationmark", .orange, L("Something is not right", "Щось не так"), t)
        case .ok(let t) where s.tools == .yes: ("checkmark", .green, L("Ready", "Готово"), t)
        case .ok(let t): ("checkmark", .gray, t, s.model.isEmpty ? L("Now choose a model.", "Тепер виберіть модель.") : L("Now check the connection.", "Тепер перевірте з’єднання."))
        case .idle:
            if let m = s.missing { ("arrow.up", .orange, L("One more step", "Ще один крок"), m.replacingOccurrences(of: L(" in Settings", " у налаштуваннях"), with: "")) }
            else if s.tools == .no { ("wrench.and.screwdriver.fill", .orange, L("This model cannot use tools", "Ця модель не вміє користуватися інструментами"), L("It can talk about your files but not work on them. Choose another one, for example a recent Qwen or Gemma.", "Вона може говорити про ваші файли, але не працювати з ними. Виберіть іншу, наприклад нову Qwen або Gemma.")) }
            else if s.tools == .yes { ("checkmark", .green, L("Ready", "Готово"), L("This model was checked and can use tools.", "Модель перевірено: вона вміє користуватися інструментами.")) }
            else { ("questionmark", .gray, L("Not checked yet", "Ще не перевірено"), L("Try the model once to see that it answers and can use tools.", "Перевірте, чи модель відповідає й чи вміє користуватися інструментами.")) }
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
            Button(L("Check connection", "Перевірити"), action: runCheck).disabled(s.missing != nil || isRunning)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(color.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(color.opacity(0.25), lineWidth: 1))
    }
    private var isRunning: Bool { if case .running = check { true } else { false } }

    /// An answer that comes after the connection was changed is dropped.
    private func loadModels() {
        let c = s.connection, provider = s.provider, address = s.address
        check = .running(L("Asking for the list…", "Отримую список…"))
        Task {
            let r: Result<[ModelInfo], Error>
            do { r = .success(try await Models.list(c)) } catch { r = .failure(error) }
            guard s.provider == provider, s.address == address else { return }
            switch r {
            case .success(let l):
                list = l
                if s.model.isEmpty, let m = l.count == 1 ? l[0].id : provider == .gemini ? Models.newestFlash(l) : nil { s.model = m }
                check = l.isEmpty ? .failed(L("The server has no models yet.", "На сервері ще немає моделей.")) : .ok(L("\(l.count) model\(l.count == 1 ? "" : "s") available", "Доступно моделей: \(l.count)"))
            case .failure(let e): check = .failed(e.localizedDescription)
            }
        }
    }

    private func runCheck() {
        let c = s.connection, what = s.current
        check = .running(L("Trying the model…", "Перевіряю модель…"))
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
        heading(L("General", "Загальні"), L("How to call \(App.name), and how it talks to you.", "Як викликати \(App.name) і якою мовою він говорить."))
        card {
            row(L("Shortcut", "Клавіатурне скорочення"), L("Takes the files selected in Finder", "Бере файли, вибрані у Finder")) { ShortcutField(shortcut: $s.shortcut) }
            if HotKey.shared.failed { warning(L("Another app already uses this shortcut. Choose a different one.", "Це скорочення вже використовує інша програма. Виберіть інше.")) }
            line
            row(L("Language", "Мова"), L("Of the windows, questions and messages", "Вікон, запитань і повідомлень")) {
                Picker("", selection: $s.language) {
                    Text(L("Same as this Mac", "Як на цьому Mac")).tag("")
                    Divider()
                    Text(verbatim: "English").tag("en")
                    Text(verbatim: "Українська").tag("uk")
                }
                .labelsHidden().fixedSize()
            }
            line
            row(L("Open at login", "Запускати разом із Mac"), L("Waits quietly in the menu bar", "Тихо чекає у смузі меню")) {
                Toggle("", isOn: Binding(get: { atLogin }, set: setLogin)).labelsHidden().toggleStyle(.switch).controlSize(.small)
            }
            if let p = loginProblem { warning(p) }
        }
        HStack {
            Text(L("Three ways to start", "Три способи почати")).font(.system(size: 13, weight: .semibold))
            Spacer()
            Button(L("Show how it works", "Показати, як це працює")) { WelcomeWindow.show() }.buttonStyle(.link).font(.system(size: 12))
        }
        .padding(.top, 4).padding(.horizontal, 4)
        card {
            point("contextualmenu.and.cursorarrow", .blue, L("Right-click files in Finder", "Клацніть файли у Finder правою кнопкою"), L("Services → \(App.name)", "Служби → \(App.name)"))
            line
            point("keyboard", Style.spectrum[1], L("Press the shortcut", "Натисніть клавіатурне скорочення"), L("With files selected. macOS asks once whether \(App.name) may see the selection in Finder.", "Коли файли вибрано. macOS один раз запитає, чи можна \(App.name) бачити вибране у Finder."))
            line
            point("menubar.rectangle", .pink, L("Click the star in the menu bar", "Клацніть зірку у смузі меню"), L("It takes the selected files too. Right-click it for settings.", "Вона теж бере вибрані файли. Правою кнопкою відкриваються налаштування."))
        }
    }

    private func setLogin(_ on: Bool) {
        loginProblem = nil
        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
        catch { loginProblem = L("macOS did not accept this: \(error.localizedDescription)", "macOS не прийняла це: \(error.localizedDescription)") }
        atLogin = SMAppService.mainApp.status == .enabled
        if on, SMAppService.mainApp.status == .requiresApproval { loginProblem = L("Allow \(App.name) in System Settings → General → Login Items.", "Дозвольте \(App.name) у системних параметрах: Загальні → Автозапуск і розширення.") }
    }

    // MARK: Safety

    @ViewBuilder private var safetyPage: some View {
        heading(L("Safety", "Безпека"), L("These limits do not depend on the model behaving well.", "Ці обмеження діють, навіть якщо модель помиляється."))
        card {
            point("lock.fill", .blue, L("Your files are locked", "Ваші файли замкнені"), L("The assistant can only add new files next to the ones you picked.", "Асистент може лише додавати нові файли поруч із вибраними."))
            line
            point("hand.raised.fill", .orange, L("It asks first", "Спершу запитує"), L("To delete, replace, move or change something it needs your yes, and only for the files it names.", "Щоб щось видалити, замінити, перемістити або змінити, потрібна ваша згода, і лише для названих файлів."))
            line
            point("trash.fill", .gray, L("The earlier version is kept", "Попередня версія зберігається"), L("After a yes, what was there before goes to the Trash. The question says so when that is not possible.", "Після згоди те, що було раніше, потрапляє у Смітник. Якщо це неможливо, у запитанні так і буде сказано."))
            line
            point("network.slash", .green, L("No way out", "Без виходу назовні"), L("Commands have no internet and cannot reach your other apps unless you allow it. Passwords, keys and mail stay closed.", "Команди не мають інтернету й доступу до інших програм, доки ви не дозволите. Паролі, ключі та пошта закриті."))
        }
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            small(L("Installing software and changing Mac settings run without these limits after your yes. Keep backups of important files.", "Після вашої згоди встановлення програм і зміна параметрів Mac виконуються без цих обмежень. Майте копії важливих файлів."))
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

    private func field<C: View>(_ width: CGFloat? = 245, @ViewBuilder _ f: () -> C) -> some View {
        f().textFieldStyle(.plain).labelsHidden().font(.system(size: 12.5))
            .padding(.horizontal, 9).frame(height: 27)
            .frame(width: width)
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
            TextField("", text: $search, prompt: Text(L("Search \(list.count) models", "Пошук серед моделей: \(list.count)"))).textFieldStyle(.roundedBorder).focused($typing)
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
                    if found.isEmpty { Text(L("No model with this name", "Немає моделі з такою назвою")).font(.system(size: 12)).foregroundStyle(.secondary).padding(12) }
                }
            }
        }
        .frame(width: 320, height: 340)
        .onAppear { typing = true }
    }
}
