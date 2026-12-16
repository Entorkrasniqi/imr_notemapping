import XCTest
@testable import NoteMap

final class LibraryStoreTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("LibraryStoreTests-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeStore() throws -> LibraryStore { try LibraryStore(directory: directory) }

    private func note(_ id: String, x: Double = 0, content: JSONValue? = nil) -> NoteNode {
        NoteNode(id: id, position: CGPoint(x: x, y: 20), width: 240, height: 56, content: content)
    }

    private func doc(_ text: String) -> JSONValue {
        .node("doc", content: [.node("paragraph", content: [.object(["type": .string("text"), "text": .string(text)])])])
    }

    // MARK: Boards

    func testCreateListRenameDelete() async throws {
        let store = try makeStore()
        let first = try await store.createBoard(name: "First", createdAt: Date(timeIntervalSince1970: 1_000))
        _ = try await store.createBoard(name: "Second", createdAt: Date(timeIntervalSince1970: 2_000))

        var boards = try await store.listBoards()
        XCTAssertEqual(boards.map(\.name), ["Second", "First"], "most recently changed first")
        XCTAssertEqual(boards.map(\.noteCount), [0, 0])

        try await store.renameBoard(id: first.id, name: "Renamed")
        boards = try await store.listBoards()
        XCTAssertEqual(boards.first?.name, "Renamed", "renaming counts as a change, so it moves to the top")

        try await store.deleteBoard(id: first.id)
        boards = try await store.listBoards()
        XCTAssertEqual(boards.map(\.name), ["Second"])
    }

    // MARK: Canvas

    func testNotesAndArrowsRoundTrip() async throws {
        let store = try makeStore()
        let board = try await store.createBoard(name: "B")
        let content = doc("héllo “wörld” 🎉")
        try await store.apply(
            BoardChanges(
                nodes: [note("a", x: 1.5, content: content), note("b", x: -300)],
                edges: [BoardEdge(id: "e", source: "a", target: "b", sourceHandle: "right-0.5", targetHandle: nil)]
            ),
            boardID: board.id
        )

        let loaded = try await store.loadBoardContents(boardID: board.id)
        let a = try XCTUnwrap(loaded.nodes.first { $0.id == "a" })
        XCTAssertEqual(a.content, content)
        XCTAssertEqual(a.position, CGPoint(x: 1.5, y: 20))
        XCTAssertEqual(a.width, 240)
        XCTAssertNil(try XCTUnwrap(loaded.nodes.first { $0.id == "b" }).content, "an empty note stays nil")
        XCTAssertEqual(loaded.edges, [BoardEdge(id: "e", source: "a", target: "b", sourceHandle: "right-0.5", targetHandle: nil)])
        let boards = try await store.listBoards()
        XCTAssertEqual(boards.first?.noteCount, 2)
    }

    func testUpsertUpdatesInPlace() async throws {
        let store = try makeStore()
        let board = try await store.createBoard(name: "B")
        try await store.apply(BoardChanges(nodes: [note("a", content: doc("one"))]), boardID: board.id)
        try await store.apply(BoardChanges(nodes: [note("a", x: 99, content: doc("two"))]), boardID: board.id)

        let loaded = try await store.loadBoardContents(boardID: board.id)
        XCTAssertEqual(loaded.nodes.count, 1)
        XCTAssertEqual(loaded.nodes[0].content, doc("two"))
        XCTAssertEqual(loaded.nodes[0].position.x, 99)
    }

    func testDeletingANoteRemovesItsArrows() async throws {
        let store = try makeStore()
        let board = try await store.createBoard(name: "B")
        try await store.apply(
            BoardChanges(nodes: [note("a"), note("b")], edges: [BoardEdge(id: "e", source: "a", target: "b", sourceHandle: nil, targetHandle: nil)]),
            boardID: board.id
        )
        try await store.apply(BoardChanges(nodeIDsToDelete: ["a"]), boardID: board.id)

        let loaded = try await store.loadBoardContents(boardID: board.id)
        XCTAssertEqual(loaded.nodes.map(\.id), ["b"])
        XCTAssertTrue(loaded.edges.isEmpty)
    }

    /// A save is all or nothing: an arrow pointing at a note that doesn't
    /// exist must not leave the rest of the save half-written.
    func testFailedSaveWritesNothing() async throws {
        let store = try makeStore()
        let board = try await store.createBoard(name: "B")
        let changes = BoardChanges(
            nodes: [note("a")],
            edges: [BoardEdge(id: "e", source: "a", target: "missing", sourceHandle: nil, targetHandle: nil)]
        )
        do {
            try await store.apply(changes, boardID: board.id)
            XCTFail("expected the dangling arrow to be rejected")
        } catch {}

        let loaded = try await store.loadBoardContents(boardID: board.id)
        XCTAssertTrue(loaded.nodes.isEmpty, "the note from the same save must have been rolled back")
        XCTAssertTrue(loaded.edges.isEmpty)
    }

    func testSavingTouchesTheBoardButImportingDoesNot() async throws {
        let store = try makeStore()
        let old = Date(timeIntervalSince1970: 1_000)
        let imported = try await store.importBoard(id: "b", name: "Old", createdAt: old, updatedAt: old, nodes: [note("n")], edges: [])
        XCTAssertTrue(imported)
        var boards = try await store.listBoards()
        XCTAssertEqual(boards[0].updatedAt, old, "an import keeps the original change date")

        try await store.apply(BoardChanges(nodes: [note("n", x: 5)]), boardID: "b")
        boards = try await store.listBoards()
        XCTAssertGreaterThan(boards[0].updatedAt, old)
    }

    func testMissingBoardIsReportedAsNotFound() async throws {
        let store = try makeStore()
        do {
            _ = try await store.loadBoardContents(boardID: "nope")
            XCTFail("expected BoardNotFoundError")
        } catch is BoardNotFoundError {}
    }

    func testLargeNoteContentSurvives() async throws {
        let store = try makeStore()
        let board = try await store.createBoard(name: "B")
        // A pasted screenshot is a multi-megabyte base64 string in the note.
        let image = JSONValue.node("image", attrs: ["src": .string("data:image/png;base64," + String(repeating: "QUJD", count: 1_500_000))])
        let content = JSONValue.node("doc", content: [image])
        try await store.apply(BoardChanges(nodes: [note("a", content: content)]), boardID: board.id)
        let loaded = try await store.loadBoardContents(boardID: board.id)
        XCTAssertEqual(loaded.nodes.first?.content, content)
    }

    // MARK: Importing

    func testImportBoardIsIdempotent() async throws {
        let store = try makeStore()
        let date = Date(timeIntervalSince1970: 5_000)
        let first = try await store.importBoard(id: "b", name: "Mine", createdAt: date, updatedAt: date, nodes: [note("n", content: doc("x"))], edges: [])
        XCTAssertTrue(first)

        // The user edits the imported board…
        try await store.apply(BoardChanges(nodes: [note("n", content: doc("edited"))]), boardID: "b")
        // …then runs the import again. Their edit must survive.
        let second = try await store.importBoard(id: "b", name: "Mine", createdAt: date, updatedAt: date, nodes: [note("n", content: doc("x"))], edges: [])
        XCTAssertFalse(second)
        let loaded = try await store.loadBoardContents(boardID: "b")
        XCTAssertEqual(loaded.nodes.first?.content, doc("edited"))
    }

    func testImportBoardRollsBackWhenAnArrowIsBroken() async throws {
        let store = try makeStore()
        let date = Date()
        do {
            _ = try await store.importBoard(
                id: "b", name: "Bad", createdAt: date, updatedAt: date, nodes: [note("n")],
                edges: [BoardEdge(id: "e", source: "n", target: "ghost", sourceHandle: nil, targetHandle: nil)]
            )
            XCTFail("expected failure")
        } catch {}
        let hasBoard = try await store.hasBoard(id: "b")
        XCTAssertFalse(hasBoard, "a half-imported board must not be left behind (it would make a re-run skip it)")
    }

    // MARK: Files

    func testFilesAreStoredOnDiskAndListed() async throws {
        let store = try makeStore()
        let board = try await store.createBoard(name: "B")
        let bytes = Data("%PDF-1.4 fake".utf8)
        let file = try await store.addFile(boardID: board.id, name: "Paper.pdf", mimeType: "application/pdf", fileExtension: "pdf", contents: bytes)
        let link = try await store.addLink(boardID: board.id, name: "Docs", url: "https://example.com/docs")

        let listed = try await store.listFiles(boardID: board.id)
        XCTAssertEqual(Set(listed.map(\.id)), [file.id, link.id])
        XCTAssertEqual(listed.first { $0.id == file.id }?.sizeBytes, bytes.count)
        XCTAssertEqual(listed.first { $0.id == link.id }?.url, "https://example.com/docs")

        let url = try XCTUnwrap(try store.storedFileURL(file))
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        XCTAssertNil(try store.storedFileURL(link))
        XCTAssertTrue(url.lastPathComponent.hasSuffix(".pdf"))

        try await store.deleteFile(file)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        let remaining = try await store.listFiles(boardID: board.id)
        XCTAssertEqual(remaining.map(\.id), [link.id])
    }

    func testDeletingABoardRemovesItsFilesFromDisk() async throws {
        let store = try makeStore()
        let board = try await store.createBoard(name: "B")
        let file = try await store.addFile(boardID: board.id, name: "a.png", mimeType: "image/png", fileExtension: "png", contents: Data([1, 2, 3]))
        let url = try XCTUnwrap(try store.storedFileURL(file))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))

        try await store.deleteBoard(id: board.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))
    }

    func testFileExtensionAndIdsCannotEscapeTheFilesFolder() async throws {
        let store = try makeStore()
        let board = try await store.createBoard(name: "B")
        let file = try await store.addFile(boardID: board.id, name: "x", mimeType: "text/plain", fileExtension: "../../etc/passwd", contents: Data("hi".utf8))
        let url = try XCTUnwrap(try store.storedFileURL(file))
        XCTAssertTrue(url.path.hasPrefix(store.filesDirectory.path), "stored under Files/ no matter what the extension said")

        do {
            _ = try await store.addFile(boardID: board.id, id: "../escape", name: "x", mimeType: "text/plain", fileExtension: "txt", contents: Data())
            XCTFail("an id with a slash must be refused")
        } catch is LibraryError {}
        do {
            _ = try await store.addFile(boardID: "../other", name: "x", mimeType: "text/plain", fileExtension: "txt", contents: Data())
            XCTFail("a board id with a slash must be refused")
        } catch is LibraryError {}
    }

    // MARK: Reopening, upgrading, backups

    func testDataSurvivesReopeningTheLibrary() async throws {
        do {
            let store = try makeStore()
            let board = try await store.createBoard(name: "Persistent", id: "keep-me")
            try await store.apply(BoardChanges(nodes: [note("n", content: doc("saved"))]), boardID: board.id)
        }
        let reopened = try makeStore()
        let loaded = try await reopened.loadBoardContents(boardID: "keep-me")
        XCTAssertEqual(loaded.nodes.first?.content, doc("saved"))
    }

    func testRefusesALibraryFromANewerVersion() throws {
        _ = try makeStore()
        let db = try SQLiteDatabase(path: directory.appendingPathComponent("library.sqlite").path)
        try db.setUserVersion(999)
        XCTAssertThrowsError(try makeStore()) { error in
            guard case LibraryError.newerSchema(let found, _) = error else { return XCTFail("wrong error: \(error)") }
            XCTAssertEqual(found, 999)
        }
    }

    func testBackupIsOncePerDayAndOpensAsALibrary() async throws {
        let store = try makeStore()
        let board = try await store.createBoard(name: "Backed up", id: "b")
        try await store.apply(BoardChanges(nodes: [note("n", content: doc("precious"))]), boardID: board.id)

        let day = Date(timeIntervalSince1970: 1_800_000_000)
        let first = try await store.backUpIfNeeded(now: day)
        let again = try await store.backUpIfNeeded(now: day)
        XCTAssertNotNil(first)
        XCTAssertNil(again, "a second backup the same day is skipped")

        // The copy is a complete, working library on its own.
        let restoreDir = directory.appendingPathComponent("restore")
        try FileManager.default.createDirectory(at: restoreDir, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: try XCTUnwrap(first), to: restoreDir.appendingPathComponent("library.sqlite"))
        let restored = try LibraryStore(directory: restoreDir)
        let loaded = try await restored.loadBoardContents(boardID: "b")
        XCTAssertEqual(loaded.nodes.first?.content, doc("precious"))
    }

    func testOldBackupsArePruned() async throws {
        let store = try makeStore()
        for offset in 0..<5 {
            _ = try await store.backUpIfNeeded(now: Date(timeIntervalSince1970: 1_800_000_000 + Double(offset) * 86_400), keep: 3)
        }
        let backups = try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("Backups").path)
        XCTAssertEqual(backups.count, 3)
    }
}
