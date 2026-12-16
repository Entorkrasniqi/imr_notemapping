import XCTest
@testable import NoteMap

final class FileIdentifierTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws { directory = makeTemporaryDirectory("FileIdentifierTests") }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }

    private func file(_ name: String, _ bytes: [UInt8]) throws -> URL {
        try TestFiles.write(Data(bytes), named: name, in: directory)
    }

    private func file(_ name: String, text: String) throws -> URL {
        try TestFiles.write(Data(text.utf8), named: name, in: directory)
    }

    func testRecognisesTypesByContentsNotByName() throws {
        // A PDF called .txt, a PNG called .pdf: the contents win.
        let pdf = try TestFiles.write(TestFiles.pdf(pages: ["x"]), named: "really-a-pdf.txt", in: directory)
        XCTAssertEqual(try FileIdentifier.identify(url: pdf), IdentifiedFile(format: .pdf, mimeType: "application/pdf", fileExtension: "pdf"))

        let png = try TestFiles.write(TestFiles.png(), named: "photo.pdf", in: directory)
        XCTAssertEqual(try FileIdentifier.identify(url: png).format, .image)
        XCTAssertEqual(try FileIdentifier.identify(url: png).mimeType, "image/png")
    }

    func testImageSignatures() throws {
        XCTAssertEqual(try FileIdentifier.identify(url: file("a.bin", [0xFF, 0xD8, 0xFF, 0xE0, 0, 0])).mimeType, "image/jpeg")
        XCTAssertEqual(try FileIdentifier.identify(url: file("b.bin", Array("GIF89a....".utf8))).mimeType, "image/gif")
        XCTAssertEqual(try FileIdentifier.identify(url: file("c.bin", Array("RIFF....WEBPVP8 ".utf8))).mimeType, "image/webp")
    }

    func testPDFWithJunkBeforeTheSignature() throws {
        let url = try file("junk.pdf", [0x0A, 0x0A] + Array("%PDF-1.7\n".utf8) + Array(repeating: 0x20, count: 20))
        XCTAssertEqual(try FileIdentifier.identify(url: url).format, .pdf)
    }

    func testTextAndMarkdownNeedTheRightExtensionAndRealText() throws {
        XCTAssertEqual(try FileIdentifier.identify(url: file("notes.txt", text: "hello")).format, .text)
        let markdown = try FileIdentifier.identify(url: file("README.markdown", text: "# Title"))
        XCTAssertEqual(markdown, IdentifiedFile(format: .markdown, mimeType: "text/markdown", fileExtension: "md"))
        // Same bytes, no text extension: not accepted.
        XCTAssertThrowsError(try FileIdentifier.identify(url: file("notes.dat", text: "hello"))) { error in
            XCTAssertEqual(error as? FileRejection, .unsupported("notes.dat"))
        }
        // A "text" file that is really binary.
        XCTAssertThrowsError(try FileIdentifier.identify(url: file("fake.txt", [0x68, 0x00, 0x69, 0x00])))
        XCTAssertThrowsError(try FileIdentifier.identify(url: file("latin.txt", [0x63, 0x61, 0x66, 0xE9]))) // Latin-1, not UTF-8
    }

    func testUnicodeTextCutAtTheSampleBoundaryIsStillText() throws {
        // 64 KiB sample cuts through the middle of a three-byte character.
        let text = String(repeating: "a", count: 65_535) + "€€€"
        XCTAssertEqual(try FileIdentifier.identify(url: file("long.txt", text: text)).format, .text)
    }

    func testRejections() throws {
        XCTAssertThrowsError(try FileIdentifier.identify(url: file("empty.pdf", []))) { XCTAssertEqual($0 as? FileRejection, .empty("empty.pdf")) }
        XCTAssertThrowsError(try FileIdentifier.identify(url: file("logo.svg", text: "<svg xmlns='http://www.w3.org/2000/svg'/>"))) {
            XCTAssertEqual($0 as? FileRejection, .unsupported("logo.svg"))
        }
        let ole: [UInt8] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1] + Array(repeating: 0, count: 64)
        XCTAssertThrowsError(try FileIdentifier.identify(url: file("old.doc", ole))) { XCTAssertEqual($0 as? FileRejection, .legacyOffice("old.doc")) }
        XCTAssertThrowsError(try FileIdentifier.identify(url: file("old.ppt", ole))) { XCTAssertEqual($0 as? FileRejection, .legacyOffice("old.ppt")) }
        XCTAssertThrowsError(try FileIdentifier.identify(url: directory)) { XCTAssertEqual($0 as? FileRejection, .unreadable(directory.lastPathComponent)) }
    }

    func testOfficeAndBookFilesMustReallyBeThatKind() throws {
        let docx = try fixtureURL("sample.docx")
        XCTAssertEqual(try FileIdentifier.identify(url: docx), IdentifiedFile(format: .word, mimeType: FileFormat.docxMime, fileExtension: "docx"))
        XCTAssertEqual(try FileIdentifier.identify(url: try fixtureURL("sample.pptx")).format, .powerpoint)
        XCTAssertEqual(try FileIdentifier.identify(url: try fixtureURL("sample.epub")).format, .epub)

        // Right extension, wrong contents: a docx is not a pptx, and a plain zip is neither.
        let swapped = try TestFiles.write(try Data(contentsOf: docx), named: "deck.pptx", in: directory)
        XCTAssertThrowsError(try FileIdentifier.identify(url: swapped))
        let plainZip = try TestFiles.write(TestZip.make([.init(name: "hello.txt", data: Data("hi".utf8))]), named: "report.docx", in: directory)
        XCTAssertThrowsError(try FileIdentifier.identify(url: plainZip))
        let unknownZip = try TestFiles.write(TestZip.make([.init(name: "hello.txt", data: Data("hi".utf8))]), named: "archive.zip", in: directory)
        XCTAssertThrowsError(try FileIdentifier.identify(url: unknownZip))
    }

    func testRejectionMessagesNameTheFile() {
        XCTAssertTrue(FileRejection.unsupported("a.svg").localizedDescription.contains("“a.svg”"))
        XCTAssertTrue(FileRejection.legacyOffice("a.doc").localizedDescription.contains(".docx"))
    }
}

final class FileNamingTests: XCTestCase {
    func testTitleFromFileName() {
        XCTAssertEqual(FileIdentifier.title(fromFileName: "Attention Is All You Need.pdf"), "Attention Is All You Need")
        XCTAssertEqual(FileIdentifier.title(fromFileName: "Notes.v2.MD"), "Notes.v2")
        XCTAssertEqual(FileIdentifier.title(fromFileName: ".pdf"), "Untitled")
        XCTAssertEqual(FileIdentifier.title(fromFileName: "archive.tar"), "archive.tar", "unknown extensions are part of the name")
        XCTAssertEqual(FileIdentifier.title(fromFileName: String(repeating: "x", count: 300) + ".pdf").count, 200)
    }

    func testFormatSize() {
        XCTAssertEqual(FileIdentifier.formatSize(512), "512 B")
        XCTAssertEqual(FileIdentifier.formatSize(2048), "2 KB")
        XCTAssertEqual(FileIdentifier.formatSize(1_572_864), "1.5 MB")
        XCTAssertEqual(FileIdentifier.formatSize(25 * 1024 * 1024), "25 MB")
    }

    func testLinkNormalisation() {
        XCTAssertEqual(FileIdentifier.normalizedLink("https://example.com/a?b=1")?.absoluteString, "https://example.com/a?b=1")
        XCTAssertEqual(FileIdentifier.normalizedLink("  example.com/page ")?.absoluteString, "https://example.com/page")
        XCTAssertEqual(FileIdentifier.normalizedLink("localhost:3000")?.absoluteString, "https://localhost:3000")
        XCTAssertEqual(FileIdentifier.normalizedLink("HTTP://Example.com")?.scheme, "http")

        XCTAssertNil(FileIdentifier.normalizedLink(""))
        XCTAssertNil(FileIdentifier.normalizedLink("two words.com"))
        XCTAssertNil(FileIdentifier.normalizedLink("javascript:alert(1)"))
        XCTAssertNil(FileIdentifier.normalizedLink("file:///etc/passwd"))
        XCTAssertNil(FileIdentifier.normalizedLink("ftp://example.com"))
        XCTAssertNil(FileIdentifier.normalizedLink("https://user:pass@example.com"), "credentials in the address are a phishing shape")
        XCTAssertNil(FileIdentifier.normalizedLink("https://nodots"))
        XCTAssertNil(FileIdentifier.normalizedLink("https://example.com/" + String(repeating: "a", count: 2000)))
    }

    func testLinkTitleIsTheHost() {
        XCTAssertEqual(FileIdentifier.title(forLink: URL(string: "https://www.example.com/x")!), "example.com")
        XCTAssertEqual(FileIdentifier.title(forLink: URL(string: "https://docs.example.org")!), "docs.example.org")
    }

    func testZipPathResolution() {
        XCTAssertEqual(ZipPaths.resolve(from: "OEBPS/content.opf", relative: "chapter1.xhtml"), "OEBPS/chapter1.xhtml")
        XCTAssertEqual(ZipPaths.resolve(from: "OEBPS/text/ch.xhtml", relative: "../images/a.png"), "OEBPS/images/a.png")
        XCTAssertEqual(ZipPaths.resolve(from: "OEBPS/content.opf", relative: "Chapter%20Two.xhtml#start"), "OEBPS/Chapter Two.xhtml")
        XCTAssertEqual(ZipPaths.resolve(from: "OEBPS/a.xhtml", relative: "/META-INF/x"), "META-INF/x")
        XCTAssertEqual(ZipPaths.resolve(from: "a.xhtml", relative: "../../../etc/passwd"), "etc/passwd", "can't climb above the archive root")
        XCTAssertEqual(ZipPaths.resolve(from: "", relative: "OEBPS/content.opf"), "OEBPS/content.opf")
        XCTAssertTrue(ZipPaths.isExternal("https://example.com"))
        XCTAssertTrue(ZipPaths.isExternal("mailto:a@b.c"))
        XCTAssertFalse(ZipPaths.isExternal("chapter2.xhtml"))
    }
}

final class MarkdownRendererTests: XCTestCase {
    private let palette = MarkdownRenderer.Palette(text: .black, dim: .gray, codeBackground: .lightGray, link: .blue)

    private func render(_ markdown: String) -> NSAttributedString { MarkdownRenderer.render(markdown, palette: palette) }

    private func font(at text: NSAttributedString, of needle: String) -> NSFont? {
        let range = (text.string as NSString).range(of: needle)
        guard range.location != NSNotFound else { return nil }
        return text.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont
    }

    func testHeadingsAreBigAndBold() throws {
        let text = render("# Big\n\n###### Small\n\nbody")
        let big = try XCTUnwrap(font(at: text, of: "Big"))
        let small = try XCTUnwrap(font(at: text, of: "Small"))
        let body = try XCTUnwrap(font(at: text, of: "body"))
        XCTAssertGreaterThan(big.pointSize, small.pointSize)
        XCTAssertGreaterThan(small.pointSize, body.pointSize - 0.5)
        XCTAssertTrue(NSFontManager.shared.traits(of: big).contains(.boldFontMask))
        XCTAssertFalse(text.string.contains("#"), "the markers are not shown")
    }

    func testInlineStyles() throws {
        let text = render("plain **bold** and *italic* and `code` and ~~gone~~")
        XCTAssertEqual(text.string, "plain bold and italic and code and gone\n")
        XCTAssertTrue(NSFontManager.shared.traits(of: try XCTUnwrap(font(at: text, of: "bold"))).contains(.boldFontMask))
        XCTAssertTrue(NSFontManager.shared.traits(of: try XCTUnwrap(font(at: text, of: "italic"))).contains(.italicFontMask))
        XCTAssertTrue(try XCTUnwrap(font(at: text, of: "code")).isFixedPitch)
        let gone = (text.string as NSString).range(of: "gone")
        XCTAssertNotNil(text.attribute(.strikethroughStyle, at: gone.location, effectiveRange: nil))
    }

    func testListsAreBulletedAndNumberedAndNested() {
        let text = render("- one\n- two\n  - nested\n\n1. first\n2. second")
        let lines = text.string.components(separatedBy: "\n")
        XCTAssertEqual(lines[0], "•\tone")
        XCTAssertEqual(lines[1], "•\ttwo")
        XCTAssertEqual(lines[2], "•\tnested")
        XCTAssertEqual(lines[3], "1.\tfirst")
        XCTAssertEqual(lines[4], "2.\tsecond")
        let nestedIndent = (text.attribute(.paragraphStyle, at: (text.string as NSString).range(of: "nested").location, effectiveRange: nil) as? NSParagraphStyle)?.headIndent
        let topIndent = (text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.headIndent
        XCTAssertGreaterThan(nestedIndent ?? 0, topIndent ?? 0)
    }

    func testCodeBlocksKeepTheirLinesAndAreNotParsed() throws {
        let text = render("```swift\nlet **x** = 1\n  indented\n```\nafter")
        XCTAssertTrue(text.string.contains("let **x** = 1\n  indented"))
        XCTAssertTrue(try XCTUnwrap(font(at: text, of: "let")).isFixedPitch)
    }

    func testLinesOfACodeBlockStayTogether() throws {
        let text = render("before\n\n```\nline one\nline two\nline three\n```\nafter")
        func style(_ needle: String) -> NSParagraphStyle? {
            text.attribute(.paragraphStyle, at: (text.string as NSString).range(of: needle).location, effectiveRange: nil) as? NSParagraphStyle
        }
        XCTAssertEqual(style("line one")?.paragraphSpacing, 0, "no gap between the lines")
        XCTAssertEqual(style("line two")?.paragraphSpacing, 0)
        XCTAssertGreaterThan(style("line three")?.paragraphSpacing ?? 0, 0, "space only after the block")
        XCTAssertGreaterThan(style("line one")?.paragraphSpacingBefore ?? 0, 0, "and some before it")
        XCTAssertEqual(style("line two")?.paragraphSpacingBefore, 0)
        XCTAssertTrue(text.string.contains("line one\nline two\nline three"), "copying gives back plain lines")
    }

    func testOnlyWebAndMailLinksAreClickable() throws {
        let text = render("[web](https://example.com) [mail](mailto:a@b.c) [bad](javascript:alert(1)) [file](file:///etc/passwd)")
        func link(_ word: String) -> Any? { text.attribute(.link, at: (text.string as NSString).range(of: word).location, effectiveRange: nil) }
        XCTAssertEqual((link("web") as? URL)?.absoluteString, "https://example.com")
        XCTAssertNotNil(link("mail"))
        XCTAssertNil(link("bad"))
        XCTAssertNil(link("file"))
    }

    func testRawHTMLAndImagesAreNeverRendered() {
        let text = render("<script>alert(1)</script>\n\n![a cat](https://tracker.invalid/cat.png)")
        XCTAssertTrue(text.string.contains("<script>alert(1)</script>"), "shown as text")
        var hasAttachment = false
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, _, _ in if value != nil { hasAttachment = true } }
        XCTAssertFalse(hasAttachment)
    }

    func testQuotesRulesAndTables() {
        let text = render("> quoted\n> more\n\n---\n\n| a | b |\n|---|---|\n| 1 | 2 |")
        XCTAssertTrue(text.string.contains("quoted more"))
        XCTAssertTrue(text.string.contains("────"))
        XCTAssertTrue(text.string.contains("| a | b |"))
    }

    func testWindowsLineEndingsAndEmptyInput() {
        XCTAssertEqual(render("one\r\ntwo\r\n\r\nthree").string, "one two\nthree\n")
        XCTAssertEqual(render("").string, "")
        XCTAssertEqual(render("# ").string.trimmingCharacters(in: .whitespacesAndNewlines), "#")
    }
}
