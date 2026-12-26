import AppKit
import MagicCore
import SwiftUI
import UniformTypeIdentifiers

/// The short introduction: four moving pictures with a line of text. Shown once by itself, later
/// from the menu of the star and from Settings.
@MainActor
enum WelcomeWindow {
    private static var window: NSWindow?
    private static var closing: NSObjectProtocol?

    /// True the first time only.
    static func due(_ d: UserDefaults = .standard) -> Bool {
        guard !d.bool(forKey: "introduced") else { return false }
        d.set(true, forKey: "introduced")
        return true
    }

    static func show(_ page: WelcomeView.Page = .task, still: Double? = nil, quietly: Bool = false) {
        close()
        let host = NSHostingController(rootView: WelcomeView(page: page, frozen: still))
        host.safeAreaRegions = []
        let w = NSWindow(contentViewController: host)
        w.title = App.name
        w.styleMask = [.titled, .closable, .fullSizeContentView]
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.isMovableByWindowBackground = true
        w.isReleasedWhenClosed = false
        w.setContentSize(WelcomeView.size)
        w.center()
        // Closed means gone: the pictures must not go on moving unseen.
        closing = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in MainActor.assumeIsolated { forget() } }
        window = w
        if quietly { w.orderBack(nil); return }
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
        w.orderFrontRegardless()
    }
    static func close() { window?.close() }
    private static func forget() {
        if let closing { NotificationCenter.default.removeObserver(closing) }
        closing = nil; window?.contentViewController = nil; window = nil
    }
}

struct WelcomeView: View {
    static let size = CGSize(width: 720, height: 512)

    enum Page: Int, CaseIterable { case task, call, safety, model }

    @State var page: Page
    /// A fixed moment instead of the movement, for pictures.
    var frozen: Double?
    @State private var start = Date()
    @ObservedObject private var s = Settings.shared
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        VStack(spacing: 0) {
            stage
                .frame(width: Self.size.width, height: 336)
                .background(LinearGradient(colors: [Style.spectrum[0].opacity(0.20), Style.spectrum[1].opacity(0.16), Style.spectrum[2].opacity(0.14)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .clipped()
                .accessibilityHidden(true)
            VStack(spacing: 8) {
                Text(title).font(.system(size: 24, weight: .bold))
                Text(text).font(.system(size: 13.5)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 560)
            }
            .padding(.top, 24)
            Spacer(minLength: 0)
            footer
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background(Color(nsColor: .windowBackgroundColor))
        .ignoresSafeArea()
    }

    private var title: String {
        switch page {
        case .task: L("Say what to do with your files", "Скажіть, що зробити з файлами")
        case .call: L("Three ways to call it", "Три способи викликати")
        case .safety: L("Nothing changes without your yes", "Нічого не зміниться без вашої згоди")
        case .model: s.missing == nil ? L("All set", "Усе готово") : L("Last step: connect a model", "Останній крок: під’єднайте модель")
        }
    }
    private var text: String {
        switch page {
        case .task: L("Shrink a video, merge PDFs, convert photos, rename a whole folder. Write it in your own words, and the result appears next to the originals.",
                      "Стиснути відео, об’єднати PDF, перетворити фото, перейменувати цілу папку. Напишіть своїми словами, і результат з’явиться поруч з оригіналами.")
        case .call: L("Select files in Finder first. \(App.name) has no window of its own: it lives in the menu bar and comes when you call.",
                      "Спершу виберіть файли у Finder. Окремого вікна в \(App.name) немає: він живе у смузі меню й приходить, коли ви кличете.")
        case .safety: L("It asks before it deletes, replaces or moves something, and names the files. The earlier version goes to the Trash; when that is not possible, the question says so.",
                        "Перш ніж щось видалити, замінити чи перемістити, він запитає й назве файли. Попередня версія потрапить у Смітник, а якщо це неможливо, він попередить.")
        case .model: s.missing == nil
            ? L("A model is connected. Select some files in Finder and try it. You will find this introduction in the menu of the star.",
                "Модель під’єднано. Виберіть файли у Finder і спробуйте. Це знайомство завжди є в меню зірки.")
            : L("\(App.name) needs an AI model to do the thinking. Choose the one that suits you: it takes a minute.",
                "\(App.name) потрібна модель ШІ, яка думатиме. Виберіть, що вам підходить: це займе хвилину.")
        }
    }

    // MARK: Footer

    private var footer: some View {
        ZStack {
            HStack(spacing: 8) {
                ForEach(Page.allCases, id: \.self) { p in
                    Button { go(p) } label: {
                        Capsule().fill(p == page ? AnyShapeStyle(Style.gradient) : AnyShapeStyle(Color.primary.opacity(0.18)))
                            .frame(width: p == page ? 22 : 8, height: 8).contentShape(Rectangle().inset(by: -6))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L("Step \(p.rawValue + 1) of 4", "Крок \(p.rawValue + 1) з 4"))
                    .accessibilityAddTraits(p == page ? .isSelected : [])
                }
            }
            HStack {
                if page != .task { Button(L("Back", "Назад")) { go(Page(rawValue: page.rawValue - 1)!) } }
                else { Button(L("Skip", "Пропустити")) { finish() }.buttonStyle(.plain).foregroundStyle(.secondary) }
                Spacer()
                if page == .model, s.missing != nil { Button(L("Later", "Пізніше")) { WelcomeWindow.close() } }
                Button(next, action: forward).buttonStyle(.borderedProminent).tint(Style.spectrum[1]).keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
        }
        .padding(.horizontal, 24).padding(.bottom, 22)
    }
    private var next: String {
        page != .model ? L("Next", "Далі") : s.missing == nil ? L("Start", "Почати") : L("Choose a model", "Вибрати модель")
    }
    private func forward() { if let n = Page(rawValue: page.rawValue + 1) { go(n) } else { finish() } }
    private func go(_ p: Page) { withAnimation(.easeInOut(duration: 0.25)) { page = p }; start = Date() }
    private func finish() {
        let missing = s.missing != nil
        WelcomeWindow.close()
        if missing { SettingsWindow.show(.model) }
    }

    // MARK: Pictures

    /// Every picture is drawn from the time alone, so it can stand still at any moment.
    @ViewBuilder private var stage: some View {
        if let f = frozen { picture(f) }
        else if calm { picture(stillMoment) }
        else {
            TimelineView(.animation(minimumInterval: 1 / 60)) { tl in
                picture(max(0, tl.date.timeIntervalSince(start)))
            }
        }
    }
    private var stillMoment: Double { switch page { case .task: 8; case .call: 2.5; case .safety: 1.2; case .model: 1 } }

    @ViewBuilder private func picture(_ t: Double) -> some View {
        let ph = Phrases(s.languageCode)
        switch page {
        case .task: TaskPicture(t: t.truncatingRemainder(dividingBy: 10.5), ph: ph)
        case .call: CallPicture(time: t, shortcut: s.shortcut?.label)
        case .safety: SafetyPicture(t: t.truncatingRemainder(dividingBy: 8), ph: ph)
        case .model: ModelPicture(t: t)
        }
    }
}

// MARK: - Movement

/// 0 before `a`, 1 after `b`, smoothly in between.
private func ease(_ t: Double, _ a: Double, _ b: Double) -> Double {
    let x = min(1, max(0, (t - a) / (b - a)))
    return x * x * (3 - 2 * x)
}
private func mix(_ a: CGPoint, _ b: CGPoint, _ p: Double) -> CGPoint { CGPoint(x: a.x + (b.x - a.x) * p, y: a.y + (b.y - a.y) * p) }

private struct Pointer: View {
    let at: CGPoint
    /// How long ago it clicked; nothing is shown before and long after.
    var click: Double = -1
    var body: some View {
        ZStack {
            if click >= 0, click < 0.5 {
                Circle().stroke(Style.spectrum[1], lineWidth: 2).frame(width: 12 + 40 * click, height: 12 + 40 * click).opacity(1 - click * 2).position(at)
            }
            Image(nsImage: NSCursor.arrow.image).shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                .scaleEffect(click >= 0 && click < 0.15 ? 0.85 : 1, anchor: .topLeading)
                .position(x: at.x + 6, y: at.y + 8)
        }
    }
}

private struct FileIcon: View {
    let type: UTType, name: String
    var size: CGFloat = 52
    var selected = false
    var body: some View {
        VStack(spacing: 4) {
            Image(nsImage: NSWorkspace.shared.icon(for: type)).resizable().frame(width: size, height: size)
                .padding(3).background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(selected ? 0.12 : 0)))
            Text(verbatim: name).font(.system(size: 10.5)).lineLimit(1)
                .foregroundStyle(selected ? Color.white : .primary)
                .padding(.horizontal, 5).padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 4).fill(selected ? Color.accentColor : .clear))
        }
    }
}

private struct Card: ViewModifier {
    var corner: CGFloat = 18
    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: corner, style: .continuous).fill(Color(nsColor: .windowBackgroundColor)).shadow(color: .black.opacity(0.22), radius: 16, y: 8))
            .overlay(RoundedRectangle(cornerRadius: corner, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
    }
}

// MARK: - 1. A task from the words to the result

private struct TaskPicture: View {
    let t: Double
    let ph: Phrases

    var body: some View {
        let words = L("Compress this video to under 100 MB", "Стисни це відео до 100 МБ")
        let typed = String(words.prefix(Int(Double(words.count) * min(1, max(0, (t - 0.9) / 2.2)))))
        let sent = ease(t, 3.5, 3.8), working = ease(t, 3.8, 4.1) * (1 - ease(t, 6.3, 6.6))
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                MagicGlyph(size: 28)
                Text(App.name).font(.system(size: 14, weight: .semibold, design: .rounded))
                Spacer()
            }
            HStack(spacing: 6) {
                Image(nsImage: NSWorkspace.shared.icon(for: .quickTimeMovie)).resizable().frame(width: 18, height: 18)
                Text(verbatim: L("Holiday film.mov", "Відпустка.mov")).font(.system(size: 11.5, weight: .medium))
            }
            .padding(.leading, 5).padding(.trailing, 10).padding(.vertical, 4)
            .background(Capsule().fill(Color.primary.opacity(0.07)))
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Spacer()
                    Text(words).font(.system(size: 12.5)).padding(.horizontal, 12).padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Style.spectrum[1].opacity(0.2)))
                }
                .opacity(sent).offset(y: 26 * (1 - sent))
                line(ph[.look], ease(t, 4.2, 4.5), done: t > 5)
                line(ph[.video], ease(t, 5, 5.3), done: t > 6.3)
                HStack(spacing: 9) {
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white).frame(width: 22, height: 22).background(Circle().fill(Color.green.gradient))
                    Text(verbatim: L("Holiday film (under 100 MB).mp4", "Відпустка (до 100 МБ).mp4")).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(verbatim: L("184 → 99 MB", "184 → 99 МБ")).font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize()
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color.green.opacity(0.12)))
                .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Color.green.opacity(0.35), lineWidth: 1))
                .opacity(ease(t, 6.5, 6.9)).scaleEffect(0.94 + 0.06 * ease(t, 6.5, 6.9))
            }
            .frame(height: 128, alignment: .top)
            HStack {
                Group {
                    if sent < 0.5, !typed.isEmpty { Text(typed) + Text(verbatim: "|").foregroundColor(Style.spectrum[1]) }
                    else { Text(sent < 0.5 ? L("What should I do with this?", "Що з цим зробити?") : L("Reply or ask for more…", "Відповісти або попросити ще…")).foregroundStyle(.tertiary) }
                }
                .font(.system(size: 13)).lineLimit(1)
                Spacer()
                Image(systemName: "arrow.up").font(.system(size: 11, weight: .bold)).foregroundStyle(.white).frame(width: 26, height: 26)
                    .background(Circle().fill(sent < 0.5 && !typed.isEmpty ? AnyShapeStyle(Style.gradient) : AnyShapeStyle(Color.primary.opacity(0.18))))
                    .scaleEffect(1 - 0.18 * (ease(t, 3.3, 3.42) - ease(t, 3.42, 3.6)))
            }
            .padding(.leading, 13).padding(.trailing, 7).frame(height: 40)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.primary.opacity(0.06)))
        }
        .padding(14)
        .frame(width: 420)
        .modifier(Card(corner: 22))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(AngularGradient(colors: Style.spectrum, center: .center, angle: .degrees(t * 90)), lineWidth: 2.5).opacity(working))
        .opacity(ease(t, 0, 0.4) * (1 - ease(t, 10.1, 10.5)))
        .offset(y: 8 + 14 * (1 - ease(t, 0, 0.5)))
    }

    private func line(_ s: String, _ shown: Double, done: Bool) -> some View {
        HStack(spacing: 7) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle.dotted").font(.system(size: 11)).foregroundStyle(done ? Color.green : .secondary).frame(width: 14)
            Text(s).font(.system(size: 12)).foregroundStyle(.secondary)
        }
        .opacity(shown)
    }
}

// MARK: - 2. Three ways to call

private struct CallPicture: View {
    let time: Double
    let shortcut: String?
    private enum Way { case menu, keys, star }

    var body: some View {
        // Someone who switched the shortcut off is not told to press it.
        let ways: [Way] = shortcut == nil ? [.menu, .star] : [.menu, .keys, .star]
        let whole = time.truncatingRemainder(dividingBy: 4.6 * Double(ways.count))
        let now = ways[min(ways.count - 1, Int(whole / 4.6))], t = whole.truncatingRemainder(dividingBy: 4.6)
        let called = now == .menu ? 3.0 : now == .keys ? 1.7 : 1.6
        VStack(spacing: 14) {
            ZStack(alignment: .topLeading) {
                LinearGradient(colors: [Style.spectrum[0].opacity(0.55), Style.spectrum[1].opacity(0.5), Style.spectrum[2].opacity(0.45)], startPoint: .topLeading, endPoint: .bottomTrailing)
                finder.position(x: 172, y: 142)
                menuBar(on: now == .star && t > 1.5 && t < 4.3)
                if now == .menu { menu(t) }
                if now == .keys { keys(t).position(x: 172, y: 222) }
                panel.opacity(ease(t, called, called + 0.25) * (1 - ease(t, 4.3, 4.6)))
                    .scaleEffect(0.9 + 0.1 * ease(t, called, called + 0.3), anchor: .topTrailing).position(x: 478, y: 88)
                if now == .menu {
                    Pointer(at: mix(mix(mix(CGPoint(x: 330, y: 235), CGPoint(x: 176, y: 132), ease(t, 0.2, 0.9)), CGPoint(x: 230, y: 187), ease(t, 1.4, 1.8)), CGPoint(x: 432, y: 192), ease(t, 2.0, 2.4)),
                            click: t > 2.7 ? t - 2.7 : t - 1.1)
                } else if now == .star {
                    Pointer(at: mix(CGPoint(x: 330, y: 235), CGPoint(x: 527, y: 13), ease(t, 0.2, 1.1)), click: t - 1.4)
                }
            }
            .frame(width: 600, height: 252)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .shadow(color: .black.opacity(0.22), radius: 14, y: 7)
            HStack(spacing: 8) {
                pill("contextualmenu.and.cursorarrow", L("Right-click → Services", "Права кнопка → Служби"), now == .menu)
                if let shortcut { pill("keyboard", shortcut, now == .keys) }
                pill("menubar.rectangle", L("The star in the menu bar", "Зірка у смузі меню"), now == .star)
            }
        }
        .padding(.top, 12)
    }

    private func pill(_ icon: String, _ s: String, _ on: Bool) -> some View {
        Label(s, systemImage: icon).font(.system(size: 12, weight: .semibold))
            .foregroundStyle(on ? Color.white : .secondary)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(Capsule().fill(on ? AnyShapeStyle(Style.gradient) : AnyShapeStyle(Color.primary.opacity(0.08))))
    }

    private var finder: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ForEach([Color.red, .yellow, .green], id: \.self) { Circle().fill($0).frame(width: 9, height: 9) }
                Text(L("Photos", "Фото")).font(.system(size: 11.5, weight: .semibold)).padding(.leading, 6)
                Spacer()
            }
            .padding(.horizontal, 10).frame(height: 28).background(Color.primary.opacity(0.05))
            HStack(alignment: .top, spacing: 14) {
                FileIcon(type: .jpeg, name: "sea.jpg", selected: true)
                FileIcon(type: .jpeg, name: "sunset.jpg", selected: true)
                FileIcon(type: .pdf, name: "ticket.pdf")
            }
            .padding(.top, 18)
            Spacer(minLength: 0)
        }
        .frame(width: 280, height: 178)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .shadow(color: .black.opacity(0.25), radius: 10, y: 5)
    }

    private func menuBar(on: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "apple.logo")
            Text(verbatim: "Finder").fontWeight(.semibold)
            Spacer()
            Image(nsImage: Star.menuBarIcon("")).resizable().frame(width: 15, height: 15).padding(.horizontal, 6).frame(height: 20)
                .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(on ? 0.25 : 0)))
            Image(systemName: "wifi")
            Image(systemName: "battery.75percent")
        }
        .font(.system(size: 11.5)).padding(.horizontal, 12).frame(width: 600, height: 25)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.5))
    }

    private func menu(_ t: Double) -> some View {
        let gone = 1 - ease(t, 2.85, 3)
        return ZStack(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach([70.0, 96, 58], id: \.self) { w in Capsule().fill(Color.primary.opacity(0.16)).frame(width: w, height: 6).frame(height: 18).padding(.leading, 10) }
                row(L("Services", "Служби"), arrow: true, on: t > 1.75)
            }
            .padding(5).frame(width: 158).modifier(Card(corner: 8)).opacity(ease(t, 1.15, 1.3) * gone).position(x: 257, y: 169)
            row(App.name, arrow: false, on: t > 2.25)
                .padding(5).frame(width: 136).modifier(Card(corner: 8)).opacity(ease(t, 1.9, 2.05) * gone).position(x: 402, y: 194)
        }
    }
    private func row(_ s: String, arrow: Bool, on: Bool) -> some View {
        HStack { Text(s).font(.system(size: 12)); Spacer(); if arrow { Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)) } }
            .foregroundStyle(on ? Color.white : .primary)
            .padding(.horizontal, 10).frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 5).fill(on ? Color.accentColor : .clear))
    }

    private func keys(_ t: Double) -> some View {
        let label = shortcut ?? "", mods = label.prefix { "⌃⌥⇧⌘".contains($0) }
        let caps = mods.map(String.init) + [String(label.dropFirst(mods.count))]
        return HStack(spacing: 8) {
            ForEach(Array(caps.enumerated()), id: \.offset) { i, c in
                let down = ease(t, 0.8 + 0.2 * Double(i), 0.95 + 0.2 * Double(i)) * (1 - ease(t, 1.9, 2.1))
                Text(verbatim: c).font(.system(size: 19, weight: .semibold, design: .rounded)).foregroundStyle(down > 0.5 ? Color.white : .primary)
                    .padding(.horizontal, 12).frame(minWidth: 44, minHeight: 42)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(down > 0.5 ? AnyShapeStyle(Style.gradient) : AnyShapeStyle(Color(nsColor: .windowBackgroundColor)))
                        .shadow(color: .black.opacity(0.35), radius: 2, y: 3 * (1 - down)))
                    .offset(y: 3 * down)
            }
        }
        .opacity(ease(t, 0.1, 0.4) * (1 - ease(t, 4.3, 4.6)))
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) { MagicGlyph(size: 20); Text(App.name).font(.system(size: 12, weight: .semibold, design: .rounded)) }
            HStack(spacing: 5) { ForEach(["sea.jpg", "sunset.jpg"], id: \.self) { Text(verbatim: $0).font(.system(size: 9.5, weight: .medium)).padding(.horizontal, 7).padding(.vertical, 3).background(Capsule().fill(Color.primary.opacity(0.08))) } }
            Text(L("What should I do with these 2?", "Що з ними зробити?")).font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(1)
                .padding(.horizontal, 9).frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.06)))
        }
        .padding(11).frame(width: 218).modifier(Card(corner: 14))
    }
}

// MARK: - 3. The question

private struct SafetyPicture: View {
    let t: Double
    let ph: Phrases

    var body: some View {
        let name = L("Old draft.txt", "Стара чернетка.txt")
        let yes = ease(t, 2.6, 2.9), fall = ease(t, 3, 3.8)
        ZStack(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: yes > 0.5 ? "checkmark" : "hand.raised.fill").font(.system(size: 11, weight: .bold)).foregroundStyle(.white).frame(width: 24, height: 24).background(Circle().fill(yes > 0.5 ? Color.green : .orange))
                    Text(ph[yes > 0.5 ? .allowed : .title]).font(.system(size: 14.5, weight: .semibold))
                }
                Text(verbatim: L("Delete “\(name)”.", "Видалити “\(name)”.")).font(.system(size: 13.5, weight: .medium))
                Text(ph[.trash]).font(.system(size: 12.5)).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                HStack(spacing: 8) {
                    Spacer()
                    button(ph[.no], AnyShapeStyle(Color.primary.opacity(0.1)), .primary)
                    button(ph[.yes], AnyShapeStyle(Color.orange), .white).scaleEffect(1 - 0.08 * (ease(t, 2.4, 2.5) - ease(t, 2.5, 2.7)))
                }
                .opacity(1 - yes)
            }
            .padding(16)
            .frame(width: 360, height: 168)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill((yes > 0.5 ? Color.green : .orange).opacity(0.10)))
            .modifier(Card())
            .opacity(ease(t, 0.1, 0.5) * (1 - ease(t, 7.6, 8)))
            .position(x: 250, y: 176)
            Group {
                Image(nsImage: NSImage(named: fall > 0.95 ? NSImage.trashFullName : NSImage.trashEmptyName) ?? NSImage()).resizable().scaledToFit().frame(width: 84, height: 84).position(x: 566, y: 244)
                FileIcon(type: .plainText, name: name, size: 62)
                    .scaleEffect(1 - 0.65 * fall).opacity(1 - ease(t, 3.6, 3.8)).position(mix(CGPoint(x: 566, y: 112), CGPoint(x: 566, y: 214), fall * fall))
            }
            .opacity(ease(t, 0, 0.4) * (1 - ease(t, 7.6, 8)))
            Pointer(at: mix(CGPoint(x: 460, y: 290), CGPoint(x: 366, y: 232), ease(t, 1.4, 2.2)), click: t - 2.45).opacity(ease(t, 0.8, 1.1) * (1 - ease(t, 3.2, 3.5)))
        }
    }
    private func button(_ s: String, _ fill: AnyShapeStyle, _ c: Color) -> some View {
        Text(s).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(c).padding(.horizontal, 14).padding(.vertical, 7).background(Capsule().fill(fill))
    }
}

// MARK: - 4. Who does the thinking

private struct ModelPicture: View {
    let t: Double

    var body: some View {
        let star = CGPoint(x: 360, y: 96)
        ZStack(alignment: .topLeading) {
            ForEach(0..<3) { i in
                let to = CGPoint(x: 140 + 220 * Double(i), y: 206), bend = CGPoint(x: to.x, y: 120)
                Path { p in p.move(to: star); p.addQuadCurve(to: to, control: bend) }
                    .trim(from: 0, to: ease(t, 0.2 + 0.2 * Double(i), 0.9 + 0.2 * Double(i)))
                    .stroke(Style.spectrum[i].opacity(0.55), style: .init(lineWidth: 2.5, lineCap: .round))
                // Thoughts on their way back and forth, once the line is there.
                if t > 1.3 + 0.2 * Double(i) {
                    let p = (t * 0.45 + Double(i) / 3).truncatingRemainder(dividingBy: 1)
                    Circle().fill(Style.spectrum[i]).frame(width: 8, height: 8).position(mix(mix(star, bend, p), mix(bend, to, p), p)).opacity(min(1, 5 * p, 5 * (1 - p)))
                }
            }
            MagicGlyph(size: 88 + 3 * sin(t * 2)).shadow(color: Style.spectrum[1].opacity(0.45), radius: 16, y: 6).position(star)
            node(0, "desktopcomputer", L("On this Mac", "На цьому Mac"), L("Ollama or LM Studio: free, nothing leaves the Mac", "Ollama або LM Studio: безплатно, нічого не виходить за межі Mac"))
            node(1, "person.crop.circle.badge.checkmark", L("ChatGPT plan", "План ChatGPT"), L("Sign in with your account, no key needed", "Увійдіть у свій обліковий запис, без ключа"))
            node(2, "key.fill", L("Your own key", "Власний ключ"), L("OpenAI, Anthropic, OpenRouter, or a free one from Google Gemini", "OpenAI, Anthropic, OpenRouter або безкоштовний від Google Gemini"))
        }
    }
    private func node(_ i: Int, _ icon: String, _ title: String, _ sub: String) -> some View {
        let shown = ease(t, 0.7 + 0.2 * Double(i), 1.1 + 0.2 * Double(i))
        return VStack(spacing: 5) {
            Image(systemName: icon).font(.system(size: 19, weight: .medium)).foregroundStyle(Style.gradient).frame(height: 24)
            Text(title).font(.system(size: 13, weight: .semibold))
            Text(sub).font(.system(size: 11)).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12).frame(width: 200, height: 108)
        .modifier(Card(corner: 16))
        .opacity(shown).offset(y: 10 * (1 - shown))
        .position(x: 140 + 220 * Double(i), y: 260)
    }
}
