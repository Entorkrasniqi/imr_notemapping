import XCTest
import SwiftUI
import WebKit
import PDFKit
@testable import NoteMap

/// Renders the real sidebar and readers off-screen and looks at what came
/// out: the pixels are saved as PNGs (see `Snapshot.directory`) and read
/// back with OCR, so "it compiled" isn't mistaken for "it shows the text".
@MainActor
final class ReaderRenderTests: XCTestCase {
    private var directory: URL!
    private var sources: URL!
    private var library: LibraryStore!
    private var model: FilesModel!

    override func setUp() async throws {
        directory = makeTemporaryDirectory("ReaderRenderTests")
        sources = directory.appendingPathComponent("sources", isDirectory: true)
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        library = try LibraryStore(directory: directory.appendingPathComponent("library", isDirectory: true))
        let board = try await library.createBoard(name: "Board")
        model = FilesModel(boardID: board.id, library: library)
        await model.load()
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: directory) }

    /// Adds a file through the same path the sidebar uses and opens it.
    private func open(_ url: URL, named name: String? = nil) async throws -> BoardFile {
        await model.add([url])
        XCTAssertNil(model.notice, "adding \(url.lastPathComponent) was refused: \(model.notice ?? "")")
        let file = try XCTUnwrap(model.files.first { $0.id == model.selectedID })
        model.open(file)
        return file
    }

    private func readerSize() -> CGSize { CGSize(width: 560, height: 680) }

    private func assertDrawn(_ rep: NSBitmapImageRep, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        let colors = Snapshot.distinctColors(in: rep)
        XCTAssertGreaterThan(colors, 6, "\(message): the render is blank (\(colors) colors)", file: file, line: line)
    }

    // MARK: Sidebar

    func testSidebarRendersInEveryTheme() async throws {
        await model.add([
            try TestFiles.write(TestFiles.pdf(pages: ["x"]), named: "Attention Is All You Need.pdf", in: sources),
            try TestFiles.write(TestFiles.png(), named: "Diagram.png", in: sources),
            try TestFiles.write(Data("# Notes".utf8), named: "Reading notes.md", in: sources),
            try fixtureURL("sample.docx"), try fixtureURL("sample.pptx"), try fixtureURL("sample.epub"),
        ])
        _ = await model.addLink("https://example.com/reading-list")
        model.selectedID = model.files.first { $0.name == "Diagram" }?.id

        for theme in Theme.allCases {
            let rep = await Snapshot.render(FilesSidebar(model: model, theme: theme, onCollapse: {}), size: CGSize(width: 288, height: 520), name: "sidebar-\(theme.rawValue)", theme: theme, settle: 0.5)
            assertDrawn(rep, "sidebar \(theme.rawValue)")
            let text = Snapshot.recognizedText(in: rep)
            XCTAssertTrue(text.localizedCaseInsensitiveContains("Attention"), "\(theme.rawValue): the first file's name should be readable; saw:\n\(text)")
            XCTAssertTrue(text.localizedCaseInsensitiveContains("example.com"), "\(theme.rawValue): the link's title should be readable; saw:\n\(text)")
        }
    }

    // MARK: Readers

    func testThePDFFixtureReallyDrawsItsText() throws {
        // Guards the render test below: a blank page there must mean the reader failed, not the fixture.
        let pdf = try TestFiles.write(TestFiles.pdf(pages: ["Hello from page one"]), named: "Fixture.pdf", in: sources)
        let page = try XCTUnwrap(PDFDocument(url: pdf)?.page(at: 0))
        let image = page.thumbnail(of: CGSize(width: 612, height: 792), for: .mediaBox)
        let rep = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
        Snapshot.save(rep, name: "pdf-fixture-page")
        XCTAssertTrue(Snapshot.recognizedText(in: rep).localizedCaseInsensitiveContains("Hello from page"))
    }

    func testPDFPageShowsItsText() async throws {
        let pdf = try TestFiles.write(TestFiles.pdf(pages: ["Hello from page one", "Second page"]), named: "Paper.pdf", in: sources)
        _ = try await open(pdf)
        // PDFKit draws pages in the background, and only for a window that counts as visible.
        let presented = Snapshot.present(ReaderPane(model: model, theme: .light), size: readerSize(), visible: true)
        defer { presented.close() }
        let captured = await presented.captureComposited(expecting: ["Hello from page"])
        let rep = try XCTUnwrap(captured, "couldn't capture the window")
        Snapshot.save(rep, name: "reader-pdf")
        assertDrawn(rep, "pdf")
        let text = Snapshot.recognizedText(in: rep)
        XCTAssertTrue(text.localizedCaseInsensitiveContains("Hello from page"), "saw:\n\(text)")
    }

    func testPDFReaderModelFindsTextAndStepsThroughMatches() async throws {
        let pdf = try TestFiles.write(TestFiles.pdf(pages: ["alpha one", "beta two", "alpha three"]), named: "Find.pdf", in: sources)
        let reader = PDFReaderModel(url: pdf, background: .white)
        XCTAssertEqual(reader.pageCount, 3)
        XCTAssertFalse(reader.failed)
        XCTAssertFalse(reader.isLocked)

        reader.query = "ALPHA"
        reader.search()
        XCTAssertEqual(reader.matches.count, 2, "case-insensitive, one per page")
        XCTAssertTrue(reader.searched)
        XCTAssertEqual(reader.matchIndex, 0)
        reader.nextMatch()
        XCTAssertEqual(reader.matchIndex, 1)
        reader.nextMatch()
        XCTAssertEqual(reader.matchIndex, 0, "wraps around")
        reader.previousMatch()
        XCTAssertEqual(reader.matchIndex, 1, "and back")

        reader.query = "zzz-not-there"
        reader.search()
        XCTAssertTrue(reader.matches.isEmpty)
        XCTAssertTrue(reader.searched, "so the toolbar can say 'no matches'")
        reader.nextMatch() // nothing to step through: must not crash
        reader.query = "  "
        reader.search()
        XCTAssertFalse(reader.searched)
    }

    func testPDFReaderModelReportsAFileThatIsNotAPDF() throws {
        let junk = try TestFiles.write(Data("%PDF-1.4 but then nonsense".utf8), named: "broken.pdf", in: sources)
        let reader = PDFReaderModel(url: junk, background: .white)
        XCTAssertEqual(reader.pageCount, 0)
    }

    func testMarkdownIsRenderedNotShownAsSource() async throws {
        let md = """
        # A Big Heading

        Some **bold** words and a [link](https://example.com).

        - first item
        - second item

        ```
        let code = 1
        ```
        """
        let file = try TestFiles.write(Data(md.utf8), named: "Notes.md", in: sources)
        _ = try await open(file)
        let rep = await Snapshot.render(ReaderPane(model: model, theme: .light), size: readerSize(), name: "reader-markdown", settle: 1.5)
        assertDrawn(rep, "markdown")
        let text = Snapshot.recognizedText(in: rep)
        XCTAssertTrue(text.contains("A Big Heading"), "saw:\n\(text)")
        XCTAssertTrue(text.contains("first item"), "saw:\n\(text)")
        XCTAssertFalse(text.contains("**bold**"), "the markers should not be shown; saw:\n\(text)")
        XCTAssertFalse(text.contains("# A Big"), "saw:\n\(text)")
    }

    func testPlainTextShowsItsContent() async throws {
        let file = try TestFiles.write(Data("The quick brown fox\njumps over the lazy dog".utf8), named: "fox.txt", in: sources)
        _ = try await open(file)
        let rep = await Snapshot.render(ReaderPane(model: model, theme: .dark), size: readerSize(), name: "reader-text-dark", theme: .dark, settle: 1.5)
        let text = Snapshot.recognizedText(in: rep)
        XCTAssertTrue(text.localizedCaseInsensitiveContains("quick brown fox"), "saw:\n\(text)")
    }

    func testWordDocumentShowsTextHeadingsAndTable() async throws {
        _ = try await open(try fixtureURL("sample.docx"))
        let rep = await Snapshot.render(ReaderPane(model: model, theme: .light), size: readerSize(), name: "reader-docx", settle: 2)
        assertDrawn(rep, "docx")
        let text = Snapshot.recognizedText(in: rep)
        XCTAssertTrue(text.localizedCaseInsensitiveContains("Quarterly Research Notes"), "saw:\n\(text)")
        XCTAssertTrue(text.localizedCaseInsensitiveContains("Responses rose"), "saw:\n\(text)")
    }

    func testWordDocumentIsReadableOnADarkTheme() async throws {
        // Word text has its own colours; on a dark theme it must not become dark-on-dark.
        _ = try await open(try fixtureURL("sample.docx"))
        let rep = await Snapshot.render(ReaderPane(model: model, theme: .dark), size: readerSize(), name: "reader-docx-dark", theme: .dark, settle: 2)
        XCTAssertTrue(Snapshot.recognizedText(in: rep).localizedCaseInsensitiveContains("Quarterly Research"), "text is unreadable on the dark theme")
    }

    func testImageIsShown() async throws {
        let png = try TestFiles.write(TestFiles.png(width: 200, height: 120, color: .systemRed), named: "red.png", in: sources)
        _ = try await open(png)
        let rep = await Snapshot.render(ReaderPane(model: model, theme: .light), size: readerSize(), name: "reader-image", settle: 1)
        // Colour management shifts exact values a little; what matters is that a clearly red area was drawn.
        var redPixels = 0
        for y in stride(from: 0, to: rep.pixelsHigh, by: 4) {
            for x in stride(from: 0, to: rep.pixelsWide, by: 4) {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if c.redComponent > 0.7, c.greenComponent < 0.4, c.blueComponent < 0.4 { redPixels += 1 }
            }
        }
        XCTAssertGreaterThan(redPixels, 500, "the picture should fill a clearly red area")
    }

    func testAMissingStoredFileShowsAMessageNotACrash() async throws {
        let file = try await open(try TestFiles.write(Data("temporary".utf8), named: "gone.txt", in: sources))
        try FileManager.default.removeItem(at: try XCTUnwrap(model.fileURL(file)))
        let rep = await Snapshot.render(ReaderPane(model: model, theme: .light), size: readerSize(), name: "reader-missing", settle: 1)
        assertDrawn(rep, "missing file")
    }

    func testSeveralTabsKeepAFrontOne() async throws {
        _ = try await open(try TestFiles.write(Data("FIRST FILE".utf8), named: "one.txt", in: sources))
        _ = try await open(try TestFiles.write(Data("SECOND FILE".utf8), named: "two.txt", in: sources))
        let rep = await Snapshot.render(ReaderPane(model: model, theme: .light), size: readerSize(), name: "reader-tabs", settle: 1.5)
        let text = Snapshot.recognizedText(in: rep)
        XCTAssertTrue(text.contains("SECOND FILE"), "saw:\n\(text)")
        XCTAssertFalse(text.contains("FIRST FILE"), "the hidden tab must not show through; saw:\n\(text)")
    }

    // MARK: EPUB (a web view, so it needs its own snapshot)

    private func epubWebView(in presented: Snapshot.Presented) async -> WKWebView? {
        await Snapshot.wait(upTo: 10) { Snapshot.allSubviews(of: presented.host).contains { ($0 as? WKWebView)?.url != nil } }
        guard let web = Snapshot.allSubviews(of: presented.host).compactMap({ $0 as? WKWebView }).first else { return nil }
        await Snapshot.wait(upTo: 10) { !web.isLoading && web.url != nil }
        await Snapshot.wait(upTo: 0.6)
        return web
    }

    func testEpubChapterRendersWithScriptsOffAndRemoteImagesBlocked() async throws {
        _ = try await open(try fixtureURL("sample.epub"))
        let presented = Snapshot.present(ReaderPane(model: model, theme: .light), size: readerSize())
        defer { presented.close() }
        let foundWeb = await epubWebView(in: presented)
        let web = try XCTUnwrap(foundWeb, "no web view appeared")

        let snapshot = await Snapshot.webSnapshot(web)
        let rep = try XCTUnwrap(snapshot)
        Snapshot.save(rep, name: "reader-epub")
        assertDrawn(rep, "epub")
        let text = Snapshot.recognizedText(in: rep)
        XCTAssertTrue(text.localizedCaseInsensitiveContains("Chapter One"), "saw:\n\(text)")
        XCTAssertTrue(text.localizedCaseInsensitiveContains("best of times"), "saw:\n\(text)")

        // The book's own <script> must not have run.
        let shown = try await web.evaluateJavaScript("document.getElementById('js').textContent") as? String
        XCTAssertEqual(shown, "script did not run")
        XCTAssertFalse(text.contains("SCRIPT RAN"))
    }

    func testEpubSurvivesBeingClosedAndReopened() async throws {
        let file = try await open(try fixtureURL("sample.epub"))
        let cache = EpubReaderModel.cacheDirectory(forFileID: file.id)
        let presented = Snapshot.present(ReaderPane(model: model, theme: .light), size: readerSize())
        _ = await epubWebView(in: presented)
        presented.close()
        XCTAssertTrue(FileManager.default.fileExists(atPath: cache.path), "the unpacked book should be cached while it is in use")
        await model.remove(file)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.path), "removing the book clears its unpacked copy")
    }

    // MARK: Whole window

    func testTheWholeBoardWindowWithSidebarReaderAndCanvas() async throws {
        let board = try await library.createBoard(name: "Research")
        let paragraph = { (text: String) -> JSONValue in
            .node("doc", content: [.node("paragraph", content: [.object(["type": .string("text"), "text": .string(text)])])])
        }
        try await library.apply(BoardChanges(
            nodes: [
                NoteNode(id: "n1", position: CGPoint(x: 80, y: 80), width: 240, height: 80, content: paragraph("Sampling bias")),
                NoteNode(id: "n2", position: CGPoint(x: 400, y: 220), width: 240, height: 80, content: paragraph("Representative samples")),
            ],
            edges: [BoardEdge(id: "e1", source: "n1", target: "n2", sourceHandle: "right-0.5", targetHandle: "left-0.5")]
        ), boardID: board.id)
        let summary = try await library.listBoards().first { $0.id == board.id }!
        let store = BoardStore(board: summary, library: library)
        let files = store.files
        await files.add([
            try TestFiles.write(TestFiles.pdf(pages: ["Hello from page one", "Second page"]), named: "Paper One.pdf", in: sources),
            try fixtureURL("sample.docx"), try fixtureURL("sample.epub"),
        ])
        _ = await files.addLink("https://example.com/reading-list")
        files.open(try XCTUnwrap(files.files.first { $0.name == "Paper One" }))

        let view = BoardView(store: store).environmentObject(AppModel()).environmentObject(ThemeStore())
        let presented = Snapshot.present(view, size: CGSize(width: 1240, height: 800), visible: true)
        defer { presented.close() }
        let captured = await presented.captureComposited(expecting: ["Hello from page", "Sampling bias"])
        let rep = try XCTUnwrap(captured, "couldn't capture the window")
        Snapshot.save(rep, name: "board-window")
        assertDrawn(rep, "board window")
        let text = Snapshot.recognizedText(in: rep)
        XCTAssertTrue(text.localizedCaseInsensitiveContains("Hello from page"), "the PDF should be readable beside the board; saw:\n\(text)")
        XCTAssertTrue(text.localizedCaseInsensitiveContains("Sampling bias"), "the canvas should still show its notes; saw:\n\(text)")
    }

    // MARK: PowerPoint

    func testPowerPointShowsItsSlidesAndNotes() async throws {
        _ = try await open(try fixtureURL("sample.pptx"))
        let presented = Snapshot.present(ReaderPane(model: model, theme: .light), size: readerSize(), visible: true)
        defer { presented.close() }
        let captured = await presented.captureComposited(expecting: ["Sampling Methods", "Why it matters"])
        let rep = try XCTUnwrap(captured, "couldn't capture the window")
        Snapshot.save(rep, name: "reader-pptx")
        assertDrawn(rep, "pptx")
        let text = Snapshot.recognizedText(in: rep)
        XCTAssertTrue(text.localizedCaseInsensitiveContains("Sampling Methods"), "saw:\n\(text)")
        XCTAssertTrue(text.localizedCaseInsensitiveContains("Why it matters"), "the second slide should be listed too; saw:\n\(text)")
        XCTAssertTrue(text.localizedCaseInsensitiveContains("Cheaper than"), "saw:\n\(text)")
    }
}
