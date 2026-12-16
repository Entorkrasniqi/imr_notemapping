import Foundation
import CoreGraphics

/// A note on the canvas.
///
/// `content` is a Tiptap document (`nil` meaning "nothing typed yet"). The
/// editor and `TiptapConverter` read and write that format, and it is what
/// the library stores, so notes imported from the old web app open as they
/// were. `contentRevision` is local-only bookkeeping: bumped on every
/// content change so the canvas can cache a note's rendered tile without
/// hashing a document that may hold megabytes of base64 image data.
struct NoteNode: Identifiable {
    let id: String
    var position: CGPoint
    var width: CGFloat
    var height: CGFloat
    var content: JSONValue?
    var contentRevision = 0

    var frame: CGRect {
        CGRect(x: position.x, y: position.y, width: width, height: height)
    }
}

/// A connection between two notes. `sourceHandle`/`targetHandle` are handle
/// ids (`"top-left"`, `"right-0.5"`, …, the ids React Flow used on the web
/// app, which existing arrows were saved with) — see `NoteHandles`.
struct BoardEdge: Identifiable, Equatable {
    let id: String
    var source: String
    var target: String
    var sourceHandle: String?
    var targetHandle: String?
}

/// Board sizing constants (originally those of the web canvas, so imported
/// boards look the same).
enum NoteMetrics {
    /// Size of a freshly created note.
    static let newNoteWidth: CGFloat = 240
    static let newNoteHeight: CGFloat = 56
    /// The smallest a note can be resized to.
    static let minWidth: CGFloat = 220
    static let minHeight: CGFloat = 56
    /// Zoom limits of the canvas.
    static let minZoom: CGFloat = 0.1
    static let maxZoom: CGFloat = 2
}

/// A fresh lowercase UUID string, the id format boards, notes, arrows and
/// files have always used (imported rows keep theirs).
func newRowID() -> String {
    UUID().uuidString.lowercased()
}
