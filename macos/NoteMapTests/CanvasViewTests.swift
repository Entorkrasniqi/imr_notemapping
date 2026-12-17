import XCTest
import SwiftUI
@testable import NoteMap

/// Drives the canvas with the mouse events AppKit would send it.
@MainActor
final class CanvasViewTests: XCTestCase {
    private var store: BoardStore!
    private var canvas: CanvasView!
    private var window: NSWindow!
    private var noteID: String!

    override func setUp() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("CanvasViewTests-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let library = try LibraryStore(directory: directory)
        store = BoardStore(board: try await library.createBoard(name: "Test"), library: library)
        await store.load()
        noteID = store.addNote(centeredAt: CGPoint(x: 250, y: 200))
        store.updateContent(noteID, NoteContent.document(title: "A note to delete", body: .node("doc", content: [])))
        store.editingNoteID = nil
        store.select(nodeIDs: [])

        canvas = CanvasView(store: store)
        canvas.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        window = NSWindow(contentRect: canvas.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = canvas
    }

    private func mouse(_ type: NSEvent.EventType, atNote point: CGPoint) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: canvas.convert(canvas.viewport.toView(point), to: nil),
                           modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                           eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    private func click(at point: CGPoint) {
        canvas.mouseDown(with: mouse(.leftMouseDown, atNote: point))
        canvas.mouseUp(with: mouse(.leftMouseUp, atNote: point))
    }

    private var frame: CGRect { store.node(noteID)!.frame }
    private var cross: CGPoint { CGPoint(x: frame.maxX - 16, y: frame.minY + 16) }

    private func picture() -> NSBitmapImageRep {
        let rep = canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds)!
        canvas.cacheDisplay(in: canvas.bounds, to: rep)
        return rep
    }

    /// How many pixels differ where the ✕ goes.
    private func changesAtCross(_ before: NSBitmapImageRep, _ after: NSBitmapImageRep) -> Int {
        let scale = CGFloat(before.pixelsWide) / canvas.bounds.width
        let center = canvas.viewport.toView(cross)
        var changed = 0
        for x in Int((center.x - 8) * scale)..<Int((center.x + 8) * scale) {
            for y in Int((center.y - 8) * scale)..<Int((center.y + 8) * scale)
            where before.colorAt(x: x, y: y) != after.colorAt(x: x, y: y) {
                changed += 1
            }
        }
        return changed
    }

    /// ⌘↩ as the window receives it.
    @discardableResult
    private func commandReturn(repeating: Bool = false, in target: NSWindow? = nil) -> Bool {
        let target = target ?? window!
        return target.performKeyEquivalent(with: NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: target.windowNumber,
            context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: repeating, keyCode: 36)!)
    }

    func testCommandReturnMakesANoteAndLeavesTheOpenOneAlone() {
        XCTAssertTrue(commandReturn())
        XCTAssertEqual(store.nodes.count, 2)
        XCTAssertEqual(store.editingNoteID, store.nodes.last?.id, "the new note opens")

        XCTAssertFalse(commandReturn(), "with a note open the keys belong to the editor")
        XCTAssertEqual(store.nodes.count, 2)

        store.editingNoteID = nil
        XCTAssertTrue(commandReturn(repeating: true))
        XCTAssertEqual(store.nodes.count, 2, "holding the keys adds nothing")
    }

    func testNewNotesDoNotHideEachOther() {
        for _ in 0..<3 {
            commandReturn()
            store.editingNoteID = nil
        }
        let positions = store.nodes.dropFirst().map(\.position)
        XCTAssertEqual(positions.count, 3)
        XCTAssertEqual(positions[1].x - positions[0].x, 24, accuracy: 0.001)
        XCTAssertEqual(positions[2].y - positions[1].y, 24, accuracy: 0.001)
    }

    /// The whole rhythm in the real board view: new note, save, new note.
    func testCommandReturnOpensSavesAndOpensAgainOnTheBoard() async {
        let view = BoardView(store: store).environmentObject(AppModel()).environmentObject(ThemeStore())
        let presented = Snapshot.present(view, size: CGSize(width: 1100, height: 700), visible: true)
        defer { presented.close() }
        await Snapshot.wait(upTo: 3) { self.store.status == .ready && self.store.canvas != nil }
        await Snapshot.wait(upTo: 0.5)
        let start = store.nodes.count

        commandReturn(in: presented.window)
        await Snapshot.wait(upTo: 1) { false }
        XCTAssertEqual(store.nodes.count, start + 1)
        XCTAssertNotNil(store.editingNoteID)

        commandReturn(in: presented.window)
        await Snapshot.wait(upTo: 1) { self.store.editingNoteID == nil }
        XCTAssertNil(store.editingNoteID, "the second press saves and closes")
        XCTAssertEqual(store.nodes.count, start + 1)

        // The canvas takes the keyboard back once the editor has gone.
        await Snapshot.wait(upTo: 3) { presented.window.firstResponder === self.store.canvas }
        XCTAssertTrue(presented.window.firstResponder === store.canvas)

        commandReturn(in: presented.window)
        await Snapshot.wait(upTo: 1) { self.store.editingNoteID != nil }
        XCTAssertEqual(store.nodes.count, start + 2)
    }

    func testHoveringANoteShowsItsDeleteButton() {
        let resting = picture()
        canvas.mouseMoved(with: mouse(.mouseMoved, atNote: CGPoint(x: frame.midX, y: frame.midY)))
        let hovered = picture()
        Snapshot.save(hovered, name: "canvas-hover")
        XCTAssertGreaterThan(changesAtCross(resting, hovered), 10, "the ✕ appears")

        canvas.mouseMoved(with: mouse(.mouseMoved, atNote: CGPoint(x: frame.maxX + 100, y: frame.maxY + 100)))
        XCTAssertEqual(changesAtCross(resting, picture()), 0, "and goes again")
    }

    func testClickingTheHoveredButtonDeletesAndUndoBringsTheNoteBack() {
        let content = store.node(noteID)!.content
        canvas.mouseMoved(with: mouse(.mouseMoved, atNote: CGPoint(x: frame.midX, y: frame.midY)))
        let target = cross
        canvas.mouseMoved(with: mouse(.mouseMoved, atNote: target))
        click(at: target)
        XCTAssertNil(store.node(noteID))
        XCTAssertNil(store.editingNoteID, "deleting doesn't open the note")

        store.undo()
        XCTAssertEqual(store.node(noteID)?.content, content)
    }

    func testAButtonThatIsNotShownDoesNotDelete() {
        click(at: cross)
        XCTAssertNotNil(store.node(noteID))
    }
}
