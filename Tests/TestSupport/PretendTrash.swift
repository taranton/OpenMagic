import Foundation

/// A stand-in for the Trash, beside the "app" folder the copy came from. One for all tests: they may run in
/// one process, and there the last one put in place serves everybody.
public func pretendTrash(_ u: URL) throws {
    var app = u
    while app.lastPathComponent != "app" {
        guard app.path != "/" else { throw CocoaError(.fileNoSuchFile) }
        app.deleteLastPathComponent()
    }
    let trash = app.deletingLastPathComponent().appendingPathComponent("trash")
    // Like the real one: a second file of the same name gets another name.
    var place = trash.appendingPathComponent(u.lastPathComponent), n = 2
    while (try? FileManager.default.attributesOfItem(atPath: place.path)) != nil { place = trash.appendingPathComponent("\(n) \(u.lastPathComponent)"); n += 1 }
    do { try FileManager.default.moveItem(at: u, to: place) } catch { print("TRASH \(u.path) => \(error)"); throw error }
}
