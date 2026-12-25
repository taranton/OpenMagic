import SwiftUI
import AppKit
import MagicCore
import QuickLookThumbnailing

// MARK: - The panel: a floating glass widget
//
// Borderless, non-activating panel (takes the keyboard without bringing the app forward), Liquid Glass on macOS 26+, a regular material before that. An animated
// spectrum glow runs around the edge while the assistant works.

private final class MagicWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { Controller.shared.closePanel() }
}

@MainActor
final class MagicPanel {
    private var panel: NSPanel?
    private var observers: [NSObjectProtocol] = []
    /// The panel keeps its top edge where it was put while it grows or shrinks.
    private var anchorTop: CGFloat?
    private var anchorRight: CGFloat?

    func show(controller: Controller) {
        if panel == nil {
            let p = MagicWindow(
                contentRect: NSRect(x: 0, y: 0, width: Style.width, height: 200),
                styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                backing: .buffered, defer: false)
            p.title = App.name
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.level = .floating
            p.isReleasedWhenClosed = false
            p.becomesKeyOnlyIfNeeded = false
            p.hidesOnDeactivate = false
            p.isMovableByWindowBackground = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            let host = NSHostingController(rootView: MagicPanelView(controller: controller, library: controller.library))
            host.sizingOptions = [.preferredContentSize]
            p.contentViewController = host
            // Clip everything to the rounded shape: nothing may paint the square corners, and the
            // window shadow (taken from the window's alpha) then follows the rounded glass.
            host.view.wantsLayer = true
            host.view.layer?.backgroundColor = .clear
            host.view.layer?.cornerRadius = Style.corner
            host.view.layer?.cornerCurve = .continuous
            host.view.layer?.masksToBounds = true
            let nc = NotificationCenter.default
            observers.append(nc.addObserver(forName: NSWindow.didResizeNotification, object: p, queue: .main) { [weak self, weak p] _ in
                MainActor.assumeIsolated {
                    guard let self, let p else { return }
                    // The size is known only after SwiftUI lays out: keep the top-right corner.
                    let top = self.anchorTop ?? p.frame.maxY, right = self.anchorRight ?? p.frame.maxX
                    if abs(p.frame.maxY - top) > 0.5 || abs(p.frame.maxX - right) > 0.5 {
                        p.setFrameOrigin(NSPoint(x: right - p.frame.width, y: max(self.minY(p), top - p.frame.height)))
                    }
                    p.invalidateShadow()
                }
            })
            observers.append(nc.addObserver(forName: NSWindow.didMoveNotification, object: p, queue: .main) { [weak self, weak p] _ in
                MainActor.assumeIsolated {
                    guard let self, let p else { return }
                    // The user dragged it: keep the new place (ignore our own corrections).
                    guard NSEvent.pressedMouseButtons != 0 else { return }
                    self.anchorTop = p.frame.maxY
                    self.anchorRight = p.frame.maxX
                }
            })
            panel = p
            position(p)
        } else if panel?.isVisible == false {
            position(panel!)
        }
        panel?.orderFrontRegardless()
        panel?.makeKey()
    }

    /// Bring a hidden panel back (a question, a confirmation, the result).
    func reveal(focus: Bool) {
        guard let p = panel else { return }
        if !p.isVisible { position(p) }
        p.orderFrontRegardless()
        if focus { p.makeKey() }
    }

    func hide() { panel?.orderOut(nil) }

    /// Always the same place: the top-right corner of the screen the pointer is on, about 2 cm
    /// below the top edge and 1 cm from the right edge (clear of window title bars and of the
    /// scroll bars of full-screen apps).
    private func position(_ p: NSPanel) {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main else { return }
        let mm = Self.pointsPerMillimetre(screen)
        let full = screen.frame, vis = screen.visibleFrame
        let top = min(full.maxY - 20 * mm, vis.maxY - 6)
        let right = min(full.maxX - 10 * mm, vis.maxX - 6)
        anchorTop = top
        anchorRight = right
        p.setFrameOrigin(NSPoint(x: right - p.frame.width, y: max(vis.minY + 6, top - p.frame.height)))
    }

    private func minY(_ p: NSPanel) -> CGFloat { (p.screen ?? NSScreen.main)?.visibleFrame.minY ?? 0 }

    private static func pointsPerMillimetre(_ screen: NSScreen) -> CGFloat {
        if let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID {
            let mmWide = CGDisplayScreenSize(id).width
            if mmWide > 10 { return screen.frame.width / mmWide }
        }
        return 3.8   // a typical laptop screen
    }
}

// MARK: - Style

enum Style {
    static let width: CGFloat = 468
    static let corner: CGFloat = 26
    /// The spectrum used for the glyph, the send button and the glow.
    static let spectrum: [Color] = [
        Color(red: 0.24, green: 0.48, blue: 1.00), Color(red: 0.69, green: 0.36, blue: 1.00),
        Color(red: 1.00, green: 0.37, blue: 0.66), Color(red: 1.00, green: 0.62, blue: 0.26),
        Color(red: 0.24, green: 0.48, blue: 1.00),
    ]
    static var gradient: LinearGradient {
        LinearGradient(colors: Array(spectrum.dropLast()), startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

private struct GlassBackground: ViewModifier {
    func body(content: Content) -> some View {
        if App.solidPanel {
            content.background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: Style.corner, style: .continuous))
        } else if #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: .rect(cornerRadius: Style.corner))
        } else {
            content
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Style.corner, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Style.corner, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
        }
    }
}

/// The glow around the panel while the assistant works.
private struct WorkingGlow: View {
    var body: some View {
        TimelineView(.animation) { tl in
            let angle = Angle.degrees(tl.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 4) / 4 * 360)
            let gradient = AngularGradient(colors: Style.spectrum, center: .center, angle: angle)
            ZStack {
                RoundedRectangle(cornerRadius: Style.corner, style: .continuous)
                    .strokeBorder(gradient, lineWidth: 6)
                    .blur(radius: 8)
                    .opacity(0.55)
                RoundedRectangle(cornerRadius: Style.corner, style: .continuous)
                    .strokeBorder(gradient, lineWidth: 1.5)
                    .opacity(0.9)
            }
        }
        .allowsHitTesting(false)
    }
}

/// The round spectrum glyph with sparkles (the feature's face).
struct MagicGlyph: View {
    var size: CGFloat = 30
    var body: some View {
        ZStack {
            Circle().fill(Style.gradient)
            Circle().fill(.white.opacity(0.12)).padding(size * 0.08).blur(radius: 2)
            Path(Star.sign(in: size, small: true).cgPath)
                .fill(.white)
                .scaleEffect(x: 1, y: -1)       // AppKit counts from the bottom
                .shadow(color: .black.opacity(0.15), radius: 1, y: 0.5)
        }
        .frame(width: size, height: size)
    }
}

/// A quiet round button (header).
private struct CircleButtonStyle: ButtonStyle {
    var size: CGFloat = 28
    var active = false
    var tint: Color? = nil
    func makeBody(configuration: Configuration) -> some View {
        Hovering { hover in
            configuration.label
                .font(.system(size: size * 0.43, weight: .semibold))
                .foregroundStyle(tint.map { _ in AnyShapeStyle(.white) } ?? AnyShapeStyle(active ? .primary : .secondary))
                .frame(width: size, height: size)
                .background(Circle().fill(tint.map { AnyShapeStyle($0) }
                    ?? AnyShapeStyle(Color.primary.opacity(active ? 0.16 : (hover ? 0.12 : 0.07)))))
                .scaleEffect(configuration.isPressed ? 0.92 : 1)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
        }
    }
}

/// A capsule button: quiet or filled.
private struct CapsuleButtonStyle: ButtonStyle {
    var fill: AnyShapeStyle? = nil
    var foreground: Color = .primary
    func makeBody(configuration: Configuration) -> some View {
        Hovering { hover in
            configuration.label
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(fill == nil ? AnyShapeStyle(foreground) : AnyShapeStyle(.white))
                .padding(.horizontal, 14).padding(.vertical, 7)
                .background(Capsule().fill(fill ?? AnyShapeStyle(Color.primary.opacity(hover ? 0.13 : 0.08))))
                .brightness(fill != nil && hover ? 0.05 : 0)
                .scaleEffect(configuration.isPressed ? 0.96 : 1)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
        }
    }
}

private struct Hovering<Content: View>: View {
    @State private var hover = false
    let content: (Bool) -> Content
    init(@ViewBuilder _ content: @escaping (Bool) -> Content) { self.content = content }
    var body: some View { content(hover).onHover { hover = $0 } }
}

/// Lets the user drag the borderless panel by its header.
private struct DragArea: NSViewRepresentable {
    final class V: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    }
    func makeNSView(context: Context) -> NSView { V() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

/// A Quick Look thumbnail of a file (photo, video frame, document page), the file icon until ready.
private struct FileThumb: View {
    let url: URL
    var size: CGFloat = 18
    @State private var image: NSImage?
    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable()
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
        .task(id: url) {
            let scale = NSScreen.main?.backingScaleFactor ?? 2
            let req = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: size * 2, height: size * 2),
                                                   scale: scale, representationTypes: .thumbnail)
            if let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: req) {
                image = rep.nsImage
            }
        }
    }
}

// MARK: - Panel view

struct MagicPanelView: View {
    @ObservedObject var controller: Controller
    @ObservedObject var library: Library
    @FocusState private var inputFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if controller.showingHistory {
                historyList
            } else {
                if let n = controller.notice { noticeCard(n) }
                if !controller.files.isEmpty { fileStrip }
                if !controller.entries.isEmpty || controller.phase == .running { conversation }
                if let c = controller.confirmation { confirmCard(c) }
                if controller.phase != .running && controller.confirmation == nil {
                    composer
                    if controller.entries.isEmpty { savedPrompts }
                }
                footer
            }
        }
        .padding(16)
        .frame(width: Style.width)
        .modifier(GlassBackground())
        .overlay {
            if controller.phase == .running && controller.confirmation == nil { WorkingGlow().transition(.opacity) }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: controller.phase)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: controller.showingHistory)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: controller.confirmation?.id)
        .onAppear { inputFocused = true }
        .onExitCommand { controller.closePanel() }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            MagicGlyph(size: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(App.name).font(.system(size: 15, weight: .semibold, design: .rounded))
                if !controller.modelLabel.isEmpty {
                    HStack(spacing: 4) {
                        Image(systemName: controller.cloud ? "cloud" : "cpu")
                        Text(controller.modelLabel).lineLimit(1)
                    }
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .help(controller.cloud
                          ? L("This model runs on another computer: your request, file names and what the assistant reads go there.", "Ця модель працює на іншому комп’ютері: туди надсилаються ваш запит, назви файлів і те, що читає асистент.")
                          : L("This model runs on this Mac: nothing leaves it.", "Ця модель працює на цьому Mac: нічого не виходить за його межі."))
                }
            }
            Spacer(minLength: 8)
            Button { controller.showingHistory.toggle() } label: { Image(systemName: "clock.arrow.circlepath") }
                .buttonStyle(CircleButtonStyle(active: controller.showingHistory))
                .help(L("History", "Історія"))
            Button { SettingsWindow.show() } label: { Image(systemName: "gearshape") }
                .buttonStyle(CircleButtonStyle())
                .help(L("Settings", "Налаштування"))
            Button { controller.closePanel() } label: { Image(systemName: "xmark") }
                .buttonStyle(CircleButtonStyle())
                .help(L("Close (Esc)", "Закрити (Esc)"))
        }
        .background(DragArea())
    }

    // MARK: Notice

    /// What has to be set up before a task can run.
    private func noticeCard(_ n: Controller.Notice) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: n.icon).font(.system(size: 13, weight: .semibold)).foregroundStyle(.orange).frame(width: 18)
            VStack(alignment: .leading, spacing: 8) {
                Text(n.text).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button(n.button) { controller.act(on: n) }.buttonStyle(CapsuleButtonStyle())
                    if n.canDismiss { Button(L("Not now", "Не зараз")) { controller.notice = nil }.buttonStyle(CapsuleButtonStyle(foreground: .secondary)) }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.orange.opacity(0.10)))
    }

    // MARK: Files

    private var fileStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(controller.files.prefix(30), id: \.self) { url in
                    HStack(spacing: 6) {
                        FileThumb(url: url)
                        Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                            .frame(maxWidth: 170, alignment: .leading)
                        if controller.entries.isEmpty {
                            Button { controller.files.removeAll { $0 == url } } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }
                                .buttonStyle(.plain).foregroundStyle(.tertiary).help(L("Leave this one out", "Прибрати цей файл"))
                        }
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .padding(.leading, 4).padding(.trailing, 9).padding(.vertical, 4)
                    .background(Capsule().fill(Color.primary.opacity(0.07)))
                    .help(url.path)
                }
                if controller.files.count > 30 {
                    Text("+\(controller.files.count - 30)").font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
            }
        }
        .scrollClipDisabled()
    }

    // MARK: Conversation

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(groupedEntries, id: \.id) { group in
                        groupView(group).id(group.id)
                    }
                    if controller.phase == .running, !(groupedEntries.last.map { if case .work = $0 { return true } else { return false } } ?? false) {
                        workingRow.id("status")
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 2)
            }
            .frame(maxHeight: 380)
            .fixedSize(horizontal: false, vertical: true)
            .onChange(of: controller.entries.count) { _, _ in scrollToEnd(proxy) }
            .onChange(of: controller.phase) { _, _ in scrollToEnd(proxy) }
            .onChange(of: expanded) { _, _ in scrollToEnd(proxy) }
        }
    }

    private func scrollToEnd(_ proxy: ScrollViewProxy) {
        // Twice: once now and once after the layout settles, or the last reply stays below the fold.
        for delay in [0.05, 0.35] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
        }
    }

    private var workingRow: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(controller.status).font(.system(size: 12.5)).foregroundStyle(.secondary)
        }
        .padding(.leading, 2)
    }

    /// Steps and the user's yes/no between two messages form one work block: plain-language
    /// lines by default, the commands behind "Details".
    private enum EntryGroup {
        case single(Controller.Entry)
        case work(UUID, [Controller.Entry])
        var id: UUID {
            switch self {
            case .single(let e): return e.id
            case .work(let id, _): return id
            }
        }
    }

    @State private var expanded: Set<UUID> = []

    private var groupedEntries: [EntryGroup] {
        var out: [EntryGroup] = []
        for e in controller.entries {
            switch e {
            case .step, .decision:
                if case .work(let id, let es)? = out.last {
                    out[out.count - 1] = .work(id, es + [e])
                } else {
                    out.append(.work(e.id, [e]))
                }
            default:
                out.append(.single(e))
            }
        }
        return out
    }

    /// Plain lines of a work block: one per kind of activity in a row, the user's decisions.
    private struct PlainLine: Identifiable {
        let id: Int
        let text: String
        let ok: Bool
        let decision: Bool?
    }

    private func plainLines(_ es: [Controller.Entry]) -> [PlainLine] {
        let ph = controller.phrases
        var lines: [PlainLine] = []
        var last: Phrases.Key?
        for e in es {
            switch e {
            case .step(_, let t):
                let a = Activity.key(tool: t.tool, detail: t.detail)
                if a == last, let l = lines.last, l.decision == nil {
                    if !t.ok { lines[lines.count - 1] = PlainLine(id: l.id, text: l.text, ok: false, decision: nil) }
                    continue
                }
                last = a
                lines.append(PlainLine(id: lines.count, text: ph[a], ok: t.ok || t.summary.contains("declined"), decision: nil))
            case .decision(_, let yes):
                last = nil
                lines.append(PlainLine(id: lines.count, text: ph[yes ? .allowed : .declined], ok: true, decision: yes))
            default: break
            }
        }
        return lines
    }

    @ViewBuilder private func workBlock(_ id: UUID, _ es: [Controller.Entry]) -> some View {
        let isLast = groupedEntries.last?.id == id
        let running = isLast && controller.phase == .running
        let open = expanded.contains(id)
        let steps = es.filter { if case .step = $0 { return true } else { return false } }.count
        VStack(alignment: .leading, spacing: 6) {
            if open {
                ForEach(es, id: \.id) { e in
                    switch e {
                    case .step(_, let t): techRow(t)
                    case .decision(_, let yes):
                        Text((yes ? "✓ " : "✕ ") + controller.phrases[yes ? .allowed : .declined])
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    default: EmptyView()
                    }
                }
            } else {
                ForEach(plainLines(es)) { l in
                    HStack(spacing: 8) {
                        Image(systemName: l.decision == true ? "hand.thumbsup.fill"
                              : l.decision == false ? "hand.raised.fill"
                              : (l.ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill"))
                            .font(.system(size: 11))
                            .foregroundStyle(l.decision != nil ? AnyShapeStyle(.secondary)
                                             : (l.ok ? AnyShapeStyle(Color.green.opacity(0.75)) : AnyShapeStyle(Color.orange)))
                            .frame(width: 14)
                        Text(l.text).font(.system(size: 12.5)).foregroundStyle(.secondary)
                    }
                }
            }
            if running && controller.confirmation == nil { workingRow }
            Button {
                withAnimation(.easeOut(duration: 0.18)) {
                    if open { expanded.remove(id) } else { expanded.insert(id) }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.right").rotationEffect(.degrees(open ? 90 : 0))
                    Text(open ? controller.phrases[.hide] : "\(controller.phrases[.details]) · \(controller.phrases[.steps]): \(steps)")
                }
                .font(.system(size: 10.5, weight: .medium)).foregroundStyle(.tertiary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, 1)
        }
        .padding(.horizontal, 11).padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.045)))
    }

    private func techRow(_ t: Agent.Step) -> some View {
        HStack(spacing: 7) {
            Image(systemName: stepIcon(t))
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(t.ok ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.orange))
                .frame(width: 14)
            Text(stepTitle(t)).font(.system(size: 11, weight: .medium, design: .monospaced)).lineLimit(1)
            Text(stepSummary(t.summary)).font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(1)
            Spacer(minLength: 0)
        }
        .help(t.detail)
    }

    @ViewBuilder private func groupView(_ g: EntryGroup) -> some View {
        switch g {
        case .work(let id, let es):
            workBlock(id, es)
        case .single(let entry):
            switch entry {
            case .user(_, let text):
                HStack {
                    Spacer(minLength: 40)
                    Text(text)
                        .font(.system(size: 13))
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(LinearGradient(colors: [Style.spectrum[0].opacity(0.22), Style.spectrum[1].opacity(0.18)],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing)))
                        .textSelection(.enabled)
                }
            case .reply(_, let text):
                let question = text.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?")
                let tint: Color = question ? .blue : .green
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: question ? "questionmark" : "checkmark")
                        .font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(tint.gradient))
                    MarkdownText(raw: text)
                        .font(.system(size: 13))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                    Spacer(minLength: 0)
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(tint.opacity(0.11)))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(tint.opacity(0.38), lineWidth: 1))
            case .note(_, let text):
                Text(text).font(.system(size: 11)).foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .center)
            case .made(let id, let all):
                madeCard(id, all)
            case .step, .decision:
                EmptyView()
            }
        }
    }

    /// What came out: the files themselves, so nobody has to look for them.
    private func madeCard(_ id: UUID, _ all: [Agent.Made]) -> some View {
        let ph = controller.phrases
        func mb(_ n: Int64) -> String { n.formatted(.byteCount(style: .file).locale(Locale(identifier: L("en", "uk")))) }
        return VStack(alignment: .leading, spacing: 9) {
            ForEach(Array(all.prefix(4).enumerated()), id: \.offset) { _, m in
                HStack(spacing: 10) {
                    FileThumb(url: m.url, size: 38)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: m.url.lastPathComponent).font(.system(size: 12.5, weight: .medium)).lineLimit(1).truncationMode(.middle)
                        if m.size > 0 {
                            Text(verbatim: m.before.map { mb($0) + " → " + mb(m.size) } ?? mb(m.size))
                                .font(.system(size: 11.5)).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .help(m.url.path)
            }
            if all.count > 4 {
                Text(ph[.more].replacingOccurrences(of: "%d", with: String(all.count - 4))).font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            if all.contains(where: { $0.replaces != nil }) {
                Text(ph[.original]).font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                Button(ph[.show]) { NSWorkspace.shared.activateFileViewerSelecting(all.map(\.url)) }
                if let m = all.first(where: { $0.replaces != nil }) {
                    Button(ph[.replace] + "…") { controller.replaceOriginal(m, in: id) }.disabled(controller.phase != .finished)
                }
            }
            .controlSize(.small)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.primary.opacity(0.045)))
    }

    private func stepIcon(_ t: Agent.Step) -> String {
        switch t.tool {
        case "run_command": return "terminal"
        case "read_file": return "doc.text"
        case "write_file": return "square.and.pencil"
        case "list_folder": return "folder"
        case "open_skill": return "book"
        default: return "gearshape"
        }
    }

    private func stepSummary(_ s: String) -> String {
        guard AppLanguage.isUkrainian else { return s }
        let words = ["opened": "відкрито", "read": "прочитано", "saved": "збережено", "done": "виконано", "declined": "відхилено", "failed": "не вдалося", "not found": "не знайдено",
                     "not available": "недоступно", "not readable": "не читається", "not a folder": "це не папка", "not a text file": "це не текстовий файл",
                     "could not write": "не вдалося записати", "could not install": "не вдалося встановити", "no copy could be made": "не вдалося зробити копію"]
        if let w = words[s] { return w }
        let p = s.split(separator: " "), units = ["lines": "рядків", "line": "рядків", "pages": "сторінок", "items": "об’єктів"]
        if p.count == 2, Int(p[0]) != nil, let u = units[String(p[1])] { return "\(u): \(p[0])" }
        return s
    }

    private func stepTitle(_ t: Agent.Step) -> String {
        let name = (t.detail as NSString).lastPathComponent
        switch t.tool {
        case "run_command": return String(t.detail.prefix { $0 != "\n" }.prefix(60))
        case "read_file": return L("read ", "прочитано ") + name
        case "write_file": return L("wrote ", "записано ") + name
        case "list_folder": return L("looked into ", "переглянуто ") + name
        case "open_skill": return L("recipes: ", "рецепти: ") + t.detail
        case "keep_script": return L("for later: ", "на потім: ") + t.detail
        default: return t.tool
        }
    }

    // MARK: Confirmation

    @State private var showDetails = false
    @State private var armed = false

    /// The facts come from the app; the assistant's own words are shown under them and marked as
    /// such. Only these two buttons can answer.
    private func confirmCard(_ c: Controller.Confirmation) -> some View {
        let ph = controller.phrases
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "hand.raised.fill")
                    .font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(Color.orange))
                Text(ph[.title]).font(.system(size: 13.5, weight: .semibold))
            }
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(c.question.facts.enumerated()), id: \.offset) { _, f in
                    Text(verbatim: f).font(.system(size: 13, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                }
                if !c.question.undo.isEmpty {
                    Text(verbatim: c.question.undo).font(.system(size: 12.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .textSelection(.enabled)
            if let text = c.explanation {
                VStack(alignment: .leading, spacing: 2) {
                    Text(ph[.comment]).font(.system(size: 10.5, weight: .medium)).foregroundStyle(.tertiary)
                    Text(verbatim: text).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Button {
                withAnimation(.easeOut(duration: 0.18)) { showDetails.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.right").rotationEffect(.degrees(showDetails ? 90 : 0))
                    Text(ph[.details])
                }
                .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if showDetails {
                ScrollView {
                    Text(verbatim: c.question.details)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 180)
                .fixedSize(horizontal: false, vertical: true)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)))
            }
            HStack(spacing: 8) {
                Spacer()
                Button(ph[.no]) { c.resolve(false) }
                    .buttonStyle(CapsuleButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button(ph[.yes]) { c.resolve(true) }
                    .buttonStyle(CapsuleButtonStyle(fill: AnyShapeStyle(Color.orange)))
                    .disabled(!armed)
                    .opacity(armed ? 1 : 0.5)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.orange.opacity(0.11)))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.orange.opacity(0.35), lineWidth: 1))
        .task(id: c.id) {
            // The card can appear under the pointer in the middle of a click.
            showDetails = c.question.showsDetails; armed = false
            try? await Task.sleep(for: .seconds(0.8))
            armed = true
        }
    }

    // MARK: Composer

    private var trimmedInput: String { controller.input.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField(placeholder, text: $controller.input, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .lineLimit(1...8)
                .focused($inputFocused)
                .onSubmit { controller.send() }
                .padding(.horizontal, 14).padding(.top, 12)
            HStack(spacing: 8) {
                let saved = library.isSaved(controller.input)
                Button { library.toggleSaved(controller.input) } label: {
                    Image(systemName: saved ? "star.fill" : "star")
                }
                .buttonStyle(CircleButtonStyle(size: 26, active: saved))
                .foregroundStyle(saved ? Color.yellow : Color.secondary)
                .disabled(trimmedInput.isEmpty)
                .opacity(trimmedInput.isEmpty ? 0.4 : 1)
                .help(saved ? L("Remove from quick commands", "Вилучити зі швидких команд") : L("Save as a quick command", "Зберегти як швидку команду"))
                Spacer()
                Button { controller.send() } label: { Image(systemName: "arrow.up") }
                    .buttonStyle(SendButtonStyle(enabled: !trimmedInput.isEmpty))
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(trimmedInput.isEmpty)
                    .help(L("Send (Return)", "Надіслати (Return)"))
            }
            .padding(.horizontal, 8).padding(.bottom, 8)
        }
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.primary.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color.primary.opacity(inputFocused ? 0.16 : 0.08), lineWidth: 1))
    }

    private var placeholder: String {
        if !controller.entries.isEmpty { return L("Reply or ask for more…", "Відповісти або попросити ще…") }
        if controller.files.isEmpty { return L("What should I do?", "Що зробити?") }
        return controller.files.count == 1 ? L("What should I do with this?", "Що з цим зробити?") : L("What should I do with these \(controller.files.count)?", "Що зробити з цими файлами (\(controller.files.count))?")
    }

    private var savedPrompts: some View {
        Group {
            if library.prompts.isEmpty {
                Label(L("Star a command to keep it here for one click next time.", "Позначте команду зіркою, щоб наступного разу викликати її одним клацанням."), systemImage: "star")
                    .font(.system(size: 11)).foregroundStyle(.tertiary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(library.prompts) { p in
                            Button {
                                controller.input = p.text
                                inputFocused = true
                            } label: {
                                Text(p.text).lineLimit(1).truncationMode(.tail).frame(maxWidth: 240)
                            }
                            .buttonStyle(ChipStyle())
                            .help(p.text)
                            .contextMenu {
                                Button(L("Send now", "Надіслати зараз")) { controller.input = p.text; controller.send() }
                                Button(L("Move to front", "Перемістити на початок")) { library.movePromptToFront(p.id) }
                                Divider()
                                Button(L("Remove", "Вилучити"), role: .destructive) { library.deletePrompt(p.id) }
                            }
                        }
                    }
                }
                .scrollClipDisabled()
            }
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 8) {
            if controller.phase == .running {
                Text(L("You can close this. It comes back with a question or the result.", "Вікно можна закрити: воно повернеться із запитанням або результатом."))
                    .font(.system(size: 11)).foregroundStyle(.tertiary)
                Spacer()
                Button(L("Stop", "Зупинити")) { controller.stop() }
                    .buttonStyle(CapsuleButtonStyle(foreground: .red))
            } else {
                Label(controller.entries.isEmpty ? L("Your files stay as they are unless you say yes", "Без вашої згоди файли не зміняться")
                                                 : L("Answer, ask for more, or start over", "Відповідайте, просіть ще або почніть спочатку"),
                      systemImage: "lock.shield")
                    .font(.system(size: 11)).foregroundStyle(.tertiary)
                Spacer()
                if !controller.entries.isEmpty {
                    Button { controller.reset() } label: { Label(L("New task", "Нове завдання"), systemImage: "plus") }
                        .buttonStyle(CapsuleButtonStyle())
                }
            }
        }
    }

    // MARK: History

    private var historyList: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L("History", "Історія")).font(.system(size: 13, weight: .semibold))
                Text("\(library.history.count)").font(.system(size: 11)).foregroundStyle(.tertiary)
                Spacer()
                if !library.history.isEmpty {
                    Button(L("Clear", "Очистити")) { library.clearHistory() }
                        .buttonStyle(CapsuleButtonStyle(foreground: .secondary))
                }
            }
            if library.history.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "clock").font(.system(size: 22)).foregroundStyle(.tertiary)
                    Text(L("Your tasks show up here.", "Тут з’являться ваші завдання.")).font(.system(size: 12)).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 24)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(library.history) { item in
                            HistoryRow(item: item, saved: library.isSaved(item.commands.first ?? ""),
                                       use: { controller.reuse(item) },
                                       log: library.hasLog(item.id) ? { NSWorkspace.shared.open(library.log(item.id).url) } : nil,
                                       save: { library.toggleSaved(item.commands.first ?? "") },
                                       delete: { library.deleteHistory(item.id) })
                        }
                    }
                }
                .frame(maxHeight: 380)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct ChipStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Hovering { hover in
            configuration.label
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.primary.opacity(0.85))
                .padding(.horizontal, 11).padding(.vertical, 6)
                .background(Capsule().fill(Color.primary.opacity(hover ? 0.12 : 0.07)))
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.8))
                .scaleEffect(configuration.isPressed ? 0.96 : 1)
        }
    }
}

private struct SendButtonStyle: ButtonStyle {
    var enabled: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 30, height: 30)
            .background(Circle().fill(enabled ? AnyShapeStyle(Style.gradient) : AnyShapeStyle(Color.primary.opacity(0.18))))
            .shadow(color: enabled ? Style.spectrum[1].opacity(0.35) : .clear, radius: 5, y: 2)
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

private struct HistoryRow: View {
    let item: HistoryItem
    let saved: Bool
    let use: () -> Void
    let log: (() -> Void)?
    let save: () -> Void
    let delete: () -> Void
    @State private var hover = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ZStack {
                if let first = item.files.first {
                    FileThumb(url: URL(fileURLWithPath: first), size: 30)
                } else {
                    MagicGlyph(size: 30).opacity(0.85)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(item.commands.first ?? "").font(.system(size: 12.5, weight: .medium)).lineLimit(2)
                if !item.reply.isEmpty {
                    Text(plainReply).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(2)
                }
                HStack(spacing: 5) {
                    Image(systemName: item.ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .foregroundStyle(item.ok ? Color.green.opacity(0.8) : Color.orange)
                    // Given as a format, the date would come out in the language of the Mac, not of the app.
                    Text(item.date.formatted(.relative(presentation: .named).locale(Locale(identifier: L("en", "uk")))))
                    if !item.files.isEmpty {
                        Text("·")
                        Text(filesLabel).lineLimit(1).truncationMode(.middle)
                    }
                    if item.commands.count > 1 {
                        Text(L("· \(item.commands.count) messages", "· повідомлень: \(item.commands.count)"))
                    }
                    if let log {
                        Text("·")
                        Button(action: log) { Text(L("commands", "команди")).underline() }
                            .buttonStyle(.plain)
                            .fixedSize()
                            .help(L("Show every command that was run", "Показати всі виконані команди"))
                    }
                }
                .font(.system(size: 10.5)).foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
            VStack(spacing: 4) {
                Button(action: save) { Image(systemName: saved ? "star.fill" : "star") }
                    .buttonStyle(CircleButtonStyle(size: 24, active: saved))
                    .foregroundStyle(saved ? Color.yellow : Color.secondary)
                    .help(saved ? L("Remove from quick commands", "Вилучити зі швидких команд") : L("Save as a quick command", "Зберегти як швидку команду"))
                Button(action: use) { Image(systemName: "arrow.uturn.left") }
                    .buttonStyle(CircleButtonStyle(size: 24))
                    .help(L("Use this command again", "Використати команду знову"))
            }
            .opacity(hover || saved ? 1 : 0)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(hover ? 0.08 : 0.045)))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture(perform: use)
        .help(item.reply)
        .contextMenu {
            Button(L("Use again", "Використати знову"), action: use)
            Button(saved ? L("Remove from quick commands", "Вилучити зі швидких команд") : L("Save as a quick command", "Зберегти як швидку команду"), action: save)
            if let log { Button(L("Show the commands that were run", "Показати виконані команди"), action: log) }
            if let f = item.files.first {
                Button(L("Show in Finder", "Показати у Finder")) {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: f)])
                }
            }
            Divider()
            Button(L("Delete", "Видалити"), role: .destructive, action: delete)
        }
    }

    private var plainReply: String {
        item.reply.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: "\n", with: " ")
    }

    private var filesLabel: String {
        let names = item.files.map { ($0 as NSString).lastPathComponent }
        guard let first = names.first else { return "" }
        return names.count > 1 ? "\(first) +\(names.count - 1)" : first
    }
}
