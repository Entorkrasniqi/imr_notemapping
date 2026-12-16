import XCTest
@testable import NoteMap

@MainActor
final class FilesModelTests: XCTestCase {
    private var directory: URL!
    private var sources: URL!
    private var library: LibraryStore!
    private var boardID: String!
    private var model: FilesModel!

    override func setUp() async throws {
        directory = makeTemporaryDirectory("FilesModelTests")
        sources = directory.appendingPathComponent("sources", isDirectory: true)
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        library = try LibraryStore(directory: directory.appendingPathComponent("library", isDirectory: true))
        boardID = try await library.createBoard(name: "Board").id
        model = FilesModel(boardID: boardID, library: library)
        await model.load()
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func source(_ name: String, _ data: Data) throws -> URL {
        try TestFiles.write(data, named: name, in: sources)
    }

    private func addSamples() async throws {
        await model.add([
            try source("Zebra.txt", Data("zebra".utf8)),
            try source("apple notes.md", Data("# apple".utf8)),
            try source("Mango.pdf", TestFiles.pdf(pages: ["mango"])),
        ])
    }

    // MARK: Adding

    func testAddsSupportedFilesAndSelectsTheLastOne() async throws {
        let pdf = try source("Paper One.pdf", TestFiles.pdf(pages: ["hello"]))
        let png = try source("diagram.png", TestFiles.png())
        await model.add([pdf, png])

        XCTAssertEqual(model.files.count, 2)
        XCTAssertNil(model.notice)
        XCTAssertEqual(Set(model.files.map(\.name)), ["Paper One", "diagram"])
        XCTAssertEqual(model.selectedFile?.name, "diagram")
        for file in model.files {
            let stored = try XCTUnwrap(model.fileURL(file))
            XCTAssertTrue(FileManager.default.fileExists(atPath: stored.path))
        }
        XCTAssertEqual(model.format(of: model.files.first { $0.name == "Paper One" }!), .pdf)
        XCTAssertEqual(model.files.first { $0.name == "diagram" }?.mimeType, "image/png")
    }

    func testTheOriginalIsLeftAloneAndTheStoredCopyIsIndependent() async throws {
        let original = try source("keep.txt", Data("original".utf8))
        await model.add([original])
        let stored = try XCTUnwrap(model.fileURL(try XCTUnwrap(model.files.first)))
        XCTAssertNotEqual(stored, original)
        try FileManager.default.removeItem(at: original)
        XCTAssertEqual(try String(contentsOf: stored), "original", "the library keeps its own copy")
    }

    func testRejectedFilesAreReportedAndNothingIsStored() async throws {
        await model.add([
            try source("logo.svg", Data("<svg xmlns='http://www.w3.org/2000/svg'/>".utf8)),
            try source("empty.pdf", Data()),
            try source("good.txt", Data("fine".utf8)),
        ])
        XCTAssertEqual(model.files.map(\.name), ["good"])
        let notice = try XCTUnwrap(model.notice)
        XCTAssertTrue(notice.contains("2 more") || notice.contains("1 more"), notice)

        await model.add([try source("only.svg", Data("<svg/>".utf8))])
        XCTAssertEqual(model.files.count, 1)
        XCTAssertTrue(try XCTUnwrap(model.notice).contains("only.svg"))
    }

    func testAddingNothingChangesNothing() async throws {
        await model.add([])
        XCTAssertTrue(model.files.isEmpty)
        XCTAssertFalse(model.isAdding)
    }

    func testAMissingFileIsAProblemNotACrash() async throws {
        await model.add([sources.appendingPathComponent("ghost.pdf")])
        XCTAssertTrue(model.files.isEmpty)
        XCTAssertNotNil(model.notice)
    }

    // MARK: Links

    func testAddsLinksAndRefusesBadOnes() async throws {
        let added = await model.addLink("example.com/reading-list")
        XCTAssertTrue(added)
        XCTAssertEqual(model.files.first?.kind, .link)
        XCTAssertEqual(model.files.first?.url, "https://example.com/reading-list")
        XCTAssertEqual(model.files.first?.name, "example.com")
        XCTAssertNil(model.format(of: model.files[0]), "links have no reader")

        for bad in ["", "javascript:alert(1)", "not a link", "file:///etc/passwd", "https://u:p@example.com"] {
            let accepted = await model.addLink(bad)
            XCTAssertFalse(accepted, bad)
            XCTAssertNotNil(model.notice)
        }
        XCTAssertEqual(model.files.count, 1)
    }

    // MARK: Searching and sorting

    func testSortByTitleUsesNaturalOrderAndTogglesDirection() async throws {
        await model.add([
            try source("Chapter 10.txt", Data("x".utf8)),
            try source("Chapter 2.txt", Data("x".utf8)),
            try source("chapter 1.txt", Data("x".utf8)),
        ])
        model.toggleSort(.title)
        XCTAssertEqual(model.visibleFiles.map(\.name), ["chapter 1", "Chapter 2", "Chapter 10"])
        model.toggleSort(.title)
        XCTAssertEqual(model.visibleFiles.map(\.name), ["Chapter 10", "Chapter 2", "chapter 1"])
    }

    func testDefaultOrderIsNewestFirst() async throws {
        for name in ["first", "second", "third"] {
            await model.add([try source("\(name).txt", Data(name.utf8))])
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(model.visibleFiles.map(\.name), ["third", "second", "first"])
        model.toggleSort(.added)
        XCTAssertEqual(model.visibleFiles.map(\.name), ["first", "second", "third"])
    }

    func testSearchMatchesNamesAndLinkAddressesIgnoringCaseAndAccents() async throws {
        await model.add([try source("Résumé draft.txt", Data("x".utf8)), try source("budget.txt", Data("x".utf8))])
        _ = await model.addLink("https://papers.example.org/attention")

        model.searchText = "RESUME"
        XCTAssertEqual(model.visibleFiles.map(\.name), ["Résumé draft"])
        model.searchText = "papers.example"
        XCTAssertEqual(model.visibleFiles.first?.kind, .link, "a link is found by its address, not only its title")
        model.searchText = "   "
        XCTAssertEqual(model.visibleFiles.count, 3, "blank search shows everything")
        model.searchText = "zzz"
        XCTAssertTrue(model.visibleFiles.isEmpty)
    }

    // MARK: Tabs and selection

    func testOpeningFilesMakesTabsAndClosingFallsToANeighbour() async throws {
        try await addSamples()
        let byName = { (name: String) in self.model.files.first { $0.name == name }! }
        let (a, b, c) = (byName("Zebra"), byName("apple notes"), byName("Mango"))

        model.open(a); model.open(b); model.open(c)
        XCTAssertEqual(model.openIDs, [a.id, b.id, c.id])
        XCTAssertEqual(model.activeID, c.id)
        XCTAssertTrue(model.isReaderOpen)

        model.open(a)
        XCTAssertEqual(model.openIDs.count, 3, "reopening switches to the tab instead of adding another")
        XCTAssertEqual(model.activeID, a.id)

        model.activate(b.id)
        model.closeTab(b.id)
        XCTAssertEqual(model.openIDs, [a.id, c.id])
        XCTAssertEqual(model.activeID, c.id, "the tab that took its place comes forward")

        model.closeTab(c.id)
        XCTAssertEqual(model.activeID, a.id)
        model.closeTab("not-a-tab")
        XCTAssertEqual(model.activeID, a.id)
        model.closeTab(a.id)
        XCTAssertFalse(model.isReaderOpen)
        XCTAssertNil(model.activeID)
    }

    func testClosingAnInactiveTabKeepsTheActiveOne() async throws {
        try await addSamples()
        let files = model.files
        files.forEach { model.open($0) }
        let active = try XCTUnwrap(model.activeID)
        let other = try XCTUnwrap(model.openIDs.first { $0 != active })
        model.closeTab(other)
        XCTAssertEqual(model.activeID, active)
        model.activate("unknown")
        XCTAssertEqual(model.activeID, active)
        model.closeReader()
        XCTAssertTrue(model.openIDs.isEmpty)
        XCTAssertNil(model.activeID)
    }

    func testArrowKeySelectionStaysInBounds() async throws {
        try await addSamples()
        model.selectedID = nil
        model.moveSelection(by: 1)
        XCTAssertEqual(model.selectedID, model.visibleFiles.first?.id)
        model.selectedID = nil
        model.moveSelection(by: -1)
        XCTAssertEqual(model.selectedID, model.visibleFiles.last?.id)
        for _ in 0..<10 { model.moveSelection(by: 1) }
        XCTAssertEqual(model.selectedID, model.visibleFiles.last?.id)
        for _ in 0..<10 { model.moveSelection(by: -1) }
        XCTAssertEqual(model.selectedID, model.visibleFiles.first?.id)

        model.searchText = "zzz"
        let before = model.selectedID
        model.moveSelection(by: 1)
        XCTAssertEqual(model.selectedID, before, "nothing to move to")
    }

    // MARK: Renaming and removing

    func testRenameTrimsPersistsAndIgnoresEmpty() async throws {
        await model.add([try source("old.txt", Data("x".utf8))])
        let file = try XCTUnwrap(model.files.first)

        await model.rename(file, to: "  New Name  ")
        XCTAssertEqual(model.files.first?.name, "New Name")
        await model.rename(model.files[0], to: "   ")
        XCTAssertEqual(model.files.first?.name, "New Name")
        await model.rename(model.files[0], to: String(repeating: "x", count: 500))
        XCTAssertEqual(model.files.first?.name.count, 200)

        let reloaded = FilesModel(boardID: boardID, library: library)
        await reloaded.load()
        XCTAssertEqual(reloaded.files.first?.name.count, 200, "the new name is saved, not just shown")
    }

    func testRemoveDeletesTheRecordAndTheFileAndClosesItsTab() async throws {
        try await addSamples()
        let doomed = try XCTUnwrap(model.files.first { $0.name == "Zebra" })
        let kept = try XCTUnwrap(model.files.first { $0.name == "Mango" })
        let doomedURL = try XCTUnwrap(model.fileURL(doomed))
        model.open(doomed)
        model.open(kept)
        model.selectedID = doomed.id

        await model.remove(doomed)

        XCTAssertFalse(model.files.contains { $0.id == doomed.id })
        XCTAssertFalse(FileManager.default.fileExists(atPath: doomedURL.path))
        XCTAssertEqual(model.openIDs, [kept.id])
        XCTAssertNil(model.selectedID)
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(model.fileURL(kept)).path), "other files are untouched")

        let reloaded = FilesModel(boardID: boardID, library: library)
        await reloaded.load()
        XCTAssertEqual(reloaded.files.count, 2)
    }

    func testFilesBelongToTheirOwnBoard() async throws {
        await model.add([try source("mine.txt", Data("x".utf8))])
        let other = try await library.createBoard(name: "Other")
        let otherModel = FilesModel(boardID: other.id, library: library)
        await otherModel.load()
        XCTAssertTrue(otherModel.files.isEmpty)
    }

    func testReloadDropsTabsForFilesThatNoLongerExist() async throws {
        try await addSamples()
        let file = try XCTUnwrap(model.files.first)
        model.open(file)
        try await library.deleteFile(file)
        await model.load()
        XCTAssertFalse(model.isReaderOpen)
        XCTAssertNil(model.activeID)
    }
}

final class LibraryFileCopyTests: XCTestCase {
    func testAddFileCopyingStreamsFromDiskAndRecordsTheSize() async throws {
        let directory = makeTemporaryDirectory("LibraryFileCopyTests")
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = try LibraryStore(directory: directory.appendingPathComponent("library"))
        let board = try await library.createBoard(name: "B")
        let source = try TestFiles.write(Data(repeating: 7, count: 12_345), named: "big.bin", in: directory)

        let file = try await library.addFile(boardID: board.id, name: "Big", mimeType: "text/plain", fileExtension: "txt", copying: source)

        XCTAssertEqual(file.sizeBytes, 12_345)
        let stored = try XCTUnwrap(try library.storedFileURL(file))
        XCTAssertEqual(try Data(contentsOf: stored).count, 12_345)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path), "copied, not moved")
        let listed = try await library.listFiles(boardID: board.id)
        XCTAssertEqual(listed.map(\.id), [file.id])
    }

    func testAFailedCopyLeavesNoRecord() async throws {
        let directory = makeTemporaryDirectory("LibraryFileCopyTests")
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = try LibraryStore(directory: directory.appendingPathComponent("library"))
        let board = try await library.createBoard(name: "B")

        do {
            _ = try await library.addFile(boardID: board.id, name: "Ghost", mimeType: "text/plain", fileExtension: "txt",
                                          copying: directory.appendingPathComponent("does-not-exist.txt"))
            XCTFail("expected a failure")
        } catch {}
        let listed = try await library.listFiles(boardID: board.id)
        XCTAssertTrue(listed.isEmpty)

        // …and a board that doesn't exist can't receive a file, nor leave one behind.
        let source = try TestFiles.write(Data("x".utf8), named: "x.txt", in: directory)
        do {
            _ = try await library.addFile(boardID: "no-such-board", name: "X", mimeType: "text/plain", fileExtension: "txt", copying: source)
            XCTFail("expected a failure")
        } catch {}
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("library/Files/no-such-board").path)) ?? []
        XCTAssertTrue(leftovers.isEmpty, "the copied bytes are cleaned up when the record can't be saved: \(leftovers)")
    }
}
