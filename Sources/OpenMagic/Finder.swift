import AppKit
import MagicCore

/// The files selected in Finder, asked from Finder itself. macOS shows its own question the
/// first time ("… wants access to control Finder").
enum FinderSelection {
    enum Answer { case files([URL]), notAllowed }

    @MainActor static func read() -> Answer {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").isEmpty else { return .files([]) }
        let script = NSAppleScript(source: """
        with timeout of 5 seconds
            tell application id "com.apple.finder" to return (selection as alias list)
        end timeout
        """)
        var error: NSDictionary?
        guard let r = script?.executeAndReturnError(&error) else {
            return (error?[NSAppleScript.errorNumber] as? Int) == -1743 ? .notAllowed : .files([])
        }
        guard r.numberOfItems > 0 else { return .files([]) }
        return .files((1...r.numberOfItems).compactMap { r.atIndex($0)?.coerce(toDescriptorType: typeFileURL).flatMap { URL(dataRepresentation: $0.data, relativeTo: nil) } }
            .map { URL(fileURLWithPath: $0.path) })
    }
}

/// Finder → right-click → Services → the app (Info.plist, NSServices).
final class ServicesProvider: NSObject {
    @MainActor @objc func openPanel(_ board: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else { error.pointee = L("No files in the selection.", "Не вибрано жодного файлу.") as NSString; return }
        let source = Focus.lastOther
        Controller.shared.open(files: urls)
        Task { @MainActor in
            // A Services call brings the app forward, sometimes only after this returns. Give the
            // front back to Finder: the panel stays on top and keeps the keyboard without it.
            for _ in 0..<15 {
                try? await Task.sleep(for: .milliseconds(100))
                if NSApp.isActive {
                    if let source, !source.isTerminated { source.activate() } else { NSApp.deactivate() }
                    Controller.shared.refocusPanel()
                    break
                }
            }
        }
    }
}

/// The last other app that was in front.
@MainActor
enum Focus {
    private(set) static var lastOther: NSRunningApplication?
    private static var observer: NSObjectProtocol?
    static func start() {
        let mine = ProcessInfo.processInfo.processIdentifier
        lastOther = NSWorkspace.shared.frontmostApplication.flatMap { $0.processIdentifier == mine ? nil : $0 }
        observer = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { n in
            guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, app.processIdentifier != mine else { return }
            MainActor.assumeIsolated { lastOther = app }
        }
    }
}
