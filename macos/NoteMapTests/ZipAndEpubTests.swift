import XCTest
@testable import NoteMap

final class ZipArchiveTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws { directory = makeTemporaryDirectory("ZipArchiveTests") }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }

    func testReadsRealWordAndPowerPointFiles() throws {
        let docx = try ZipArchive(url: try fixtureURL("sample.docx"))
        XCTAssertTrue(docx.contains("word/document.xml"))
        let xml = String(decoding: try docx.read("word/document.xml"), as: UTF8.self)
        XCTAssertTrue(xml.contains("<w:document"), "deflated entries inflate to real XML")

        let pptx = try ZipArchive(url: try fixtureURL("sample.pptx"))
        XCTAssertTrue(pptx.contains("ppt/presentation.xml"))
    }

    func testReadsStoredAndDeflatedEntries() throws {
        let text = String(repeating: "the quick brown fox ", count: 500)
        let data = TestZip.make([
            .init(name: "stored.txt", data: Data("plain".utf8)),
            .init(name: "squashed.txt", data: Data(text.utf8), deflate: true),
        ])
        let archive = try ZipArchive(data: data)
        XCTAssertEqual(String(decoding: try archive.read("stored.txt"), as: UTF8.self), "plain")
        XCTAssertEqual(String(decoding: try archive.read("squashed.txt"), as: UTF8.self), text)
        XCTAssertLessThan(archive.entries.first { $0.path == "squashed.txt" }!.compressedSize, text.utf8.count / 5)
    }

    func testMissingEntry() throws {
        let archive = try ZipArchive(data: TestZip.make([.init(name: "a.txt", data: Data("a".utf8))]))
        XCTAssertThrowsError(try archive.read("nope.txt")) {
            guard case ZipError.missing = $0 else { return XCTFail("\($0)") }
        }
    }

    func testRefusesAnEntryBiggerThanTheLimit() throws {
        let big = Data(repeating: 0x41, count: 100_000)
        let archive = try ZipArchive(data: TestZip.make([.init(name: "big.txt", data: big, deflate: true)]))
        XCTAssertThrowsError(try archive.read("big.txt", maxBytes: 1_000)) {
            guard case ZipError.tooLarge = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertEqual(try archive.read("big.txt").count, 100_000)
    }

    func testNotAZipAndTruncatedFiles() throws {
        XCTAssertThrowsError(try ZipArchive(data: Data("definitely not a zip".utf8)))
        XCTAssertThrowsError(try ZipArchive(data: Data()))
        let whole = TestZip.make([.init(name: "a.txt", data: Data("hello".utf8))])
        XCTAssertThrowsError(try ZipArchive(data: whole.prefix(whole.count - 10)), "cut off inside the end record")
        XCTAssertThrowsError(try ZipArchive(data: whole.prefix(20)))
    }

    func testCorruptCompressedDataIsReportedNotCrashed() throws {
        var data = TestZip.make([.init(name: "a.txt", data: Data(String(repeating: "hello ", count: 200).utf8), deflate: true)])
        // Scribble over the compressed bytes (they start after the 30-byte header and the name).
        let start = 30 + "a.txt".utf8.count
        for index in start..<(start + 8) { data[index] = 0xFF }
        let archive = try ZipArchive(data: data)
        XCTAssertThrowsError(try archive.read("a.txt"))
    }

    func testExtractWritesFilesAndFolders() throws {
        let archive = try ZipArchive(data: TestZip.make([
            .init(name: "dir/", data: Data()),
            .init(name: "dir/inner/a.txt", data: Data("a".utf8)),
            .init(name: "b.txt", data: Data("b".utf8), deflate: true),
        ]))
        try archive.extract(to: directory)
        XCTAssertEqual(try String(contentsOf: directory.appendingPathComponent("dir/inner/a.txt")), "a")
        XCTAssertEqual(try String(contentsOf: directory.appendingPathComponent("b.txt")), "b")
    }

    func testZipSlipEntriesAreNeverWrittenOutsideTheFolder() throws {
        let sandbox = directory.appendingPathComponent("target", isDirectory: true)
        let archive = try ZipArchive(data: TestZip.make([
            .init(name: "../escaped.txt", data: Data("evil".utf8)),
            .init(name: "/tmp/absolute-escape.txt", data: Data("evil".utf8)),
            .init(name: "ok/../../escaped2.txt", data: Data("evil".utf8)),
            .init(name: "back\\slash.txt", data: Data("evil".utf8)),
            .init(name: "fine.txt", data: Data("good".utf8)),
        ]))
        try archive.extract(to: sandbox)

        let fileManager = FileManager.default
        XCTAssertFalse(fileManager.fileExists(atPath: directory.appendingPathComponent("escaped.txt").path))
        XCTAssertFalse(fileManager.fileExists(atPath: directory.appendingPathComponent("escaped2.txt").path))
        XCTAssertFalse(fileManager.fileExists(atPath: "/tmp/absolute-escape.txt"))
        XCTAssertEqual(try fileManager.contentsOfDirectory(atPath: sandbox.path), ["fine.txt"], "only the harmless entry is unpacked")
    }

    func testExtractStopsAtTheTotalSizeLimit() throws {
        let archive = try ZipArchive(data: TestZip.make([
            .init(name: "a.bin", data: Data(repeating: 1, count: 600), deflate: true),
            .init(name: "b.bin", data: Data(repeating: 2, count: 600), deflate: true),
        ]))
        XCTAssertThrowsError(try archive.extract(to: directory.appendingPathComponent("limited"), maxTotalBytes: 1_000)) {
            guard case ZipError.tooLarge = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertThrowsError(try archive.extract(to: directory.appendingPathComponent("few"), maxEntries: 1))
    }

    func testSafeRelativePath() {
        XCTAssertEqual(ZipArchive.safeRelativePath("a//b/c.txt"), "a/b/c.txt")
        for bad in ["", "/", "/etc/passwd", "../x", "a/../../x", "a\\b", "a\0b"] {
            XCTAssertNil(ZipArchive.safeRelativePath(bad), bad)
        }
    }
}

final class EpubBookTests: XCTestCase {
    func testReadsTitleOrderAndNavigationTitlesFromAnEpub3() throws {
        let book = try EpubBook.parse(try ZipArchive(url: try fixtureURL("sample.epub")))
        XCTAssertEqual(book.title, "The Sample Book")
        // Chapter 3 is marked linear="no" — an ancillary page, not part of the reading order.
        XCTAssertEqual(book.chapters.map(\.path), ["OEBPS/chapter1.xhtml", "OEBPS/Chapter Two.xhtml"])
        // Titles come from the contents page; the non-breaking space is tidied.
        XCTAssertEqual(book.chapters.map(\.title), ["Chapter One: The Beginning", "Chapter Two"])
    }

    func testReadsTitlesFromAnEpub2ContentsFile() throws {
        let book = try EpubBook.parse(try ZipArchive(url: try fixtureURL("sample-ncx.epub")))
        XCTAssertEqual(book.chapters.map(\.title), ["Old Chapter One", "Old Chapter Two"])
    }

    func testAChapterWithoutATitleGetsANumber() throws {
        let archive = try ZipArchive(data: TestZip.make([
            .init(name: "META-INF/container.xml", data: Data(#"<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="book.opf"/></rootfiles></container>"#.utf8)),
            .init(name: "book.opf", data: Data(#"<package xmlns="http://www.idpf.org/2007/opf"><manifest><item id="a" href="a.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="a"/></spine></package>"#.utf8)),
            .init(name: "a.xhtml", data: Data("<html xmlns='http://www.w3.org/1999/xhtml'><body>hi</body></html>".utf8)),
        ]))
        let book = try EpubBook.parse(archive)
        XCTAssertNil(book.title)
        XCTAssertEqual(book.chapters.count, 1)
        XCTAssertFalse(book.chapters[0].title.isEmpty)
    }

    func testBrokenBooksFailCleanly() throws {
        XCTAssertThrowsError(try EpubBook.parse(try ZipArchive(data: TestZip.make([.init(name: "x.txt", data: Data("x".utf8))]))))
        let emptySpine = try ZipArchive(data: TestZip.make([
            .init(name: "META-INF/container.xml", data: Data(#"<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="book.opf"/></rootfiles></container>"#.utf8)),
            .init(name: "book.opf", data: Data(#"<package xmlns="http://www.idpf.org/2007/opf"><manifest/><spine/></package>"#.utf8)),
        ]))
        XCTAssertThrowsError(try EpubBook.parse(emptySpine)) { XCTAssertEqual($0 as? EpubError, .noChapters) }
        let garbage = try ZipArchive(data: TestZip.make([
            .init(name: "META-INF/container.xml", data: Data("<<<not xml".utf8)),
        ]))
        XCTAssertThrowsError(try EpubBook.parse(garbage))
    }

    func testExternalEntitiesAreNotLoaded() throws {
        // A hostile OPF that tries to pull a local file into the title.
        let opf = """
        <?xml version="1.0"?>
        <!DOCTYPE package [<!ENTITY secret SYSTEM "file:///etc/hosts">]>
        <package xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/">
        <metadata><dc:title>&secret;</dc:title></metadata>
        <manifest><item id="a" href="a.xhtml" media-type="application/xhtml+xml"/></manifest>
        <spine><itemref idref="a"/></spine></package>
        """
        let archive = try ZipArchive(data: TestZip.make([
            .init(name: "META-INF/container.xml", data: Data(#"<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="book.opf"/></rootfiles></container>"#.utf8)),
            .init(name: "book.opf", data: Data(opf.utf8)),
            .init(name: "a.xhtml", data: Data("<html xmlns='http://www.w3.org/1999/xhtml'><body>hi</body></html>".utf8)),
        ]))
        let title = (try? EpubBook.parse(archive))?.title ?? ""
        XCTAssertFalse(title.contains("localhost"), "the local file must not leak into the book")
    }
}
