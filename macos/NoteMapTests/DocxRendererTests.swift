import XCTest
import AppKit
@testable import NoteMap

final class DocxRendererTests: XCTestCase {
    // MARK: Helpers

    private static let w = #"xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships""#

    private func docx(body: String, styles: String = "", numbering: String = "", relationships: String = "") throws -> NSAttributedString {
        var entries: [TestZip.Entry] = [
            .init(name: "word/document.xml", data: Data(#"<w:document \#(Self.w)><w:body>\#(body)</w:body></w:document>"#.utf8), deflate: true),
            .init(name: "word/_rels/document.xml.rels", data: Data(#"""
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
            <Relationship Id="rIdS" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
            <Relationship Id="rIdN" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/numbering" Target="numbering.xml"/>
            \#(relationships)</Relationships>
            """#.utf8)),
        ]
        entries.append(.init(name: "word/styles.xml", data: Data(#"<w:styles \#(Self.w)>\#(styles)</w:styles>"#.utf8)))
        entries.append(.init(name: "word/numbering.xml", data: Data(#"<w:numbering \#(Self.w)>\#(numbering)</w:numbering>"#.utf8)))
        return try DocxRenderer.render(try ZipArchive(data: TestZip.make(entries)))
    }

    private func p(_ text: String, style: String? = nil, extra: String = "") -> String {
        let pPr = (style.map { #"<w:pStyle w:val="\#($0)"/>"# } ?? "") + extra
        return #"<w:p>\#(pPr.isEmpty ? "" : "<w:pPr>\(pPr)</w:pPr>")<w:r><w:t xml:space="preserve">\#(text)</w:t></w:r></w:p>"#
    }

    private func font(_ text: NSAttributedString, at needle: String) throws -> NSFont {
        let range = (text.string as NSString).range(of: needle)
        XCTAssertNotEqual(range.location, NSNotFound, "\(needle) is missing from: \(text.string)")
        return try XCTUnwrap(text.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont)
    }

    private func attribute(_ key: NSAttributedString.Key, _ text: NSAttributedString, at needle: String) -> Any? {
        let range = (text.string as NSString).range(of: needle)
        guard range.location != NSNotFound else { return nil }
        return text.attribute(key, at: range.location, effectiveRange: nil)
    }

    private static let headingStyles = #"""
    <w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="heading 1"/></w:style>
    <w:style w:type="paragraph" w:styleId="Heading2"><w:name w:val="heading 2"/></w:style>
    <w:style w:type="paragraph" w:styleId="Title"><w:name w:val="Title"/></w:style>
    <w:style w:type="paragraph" w:styleId="MyHeading"><w:name w:val="My Heading"/><w:basedOn w:val="Heading1"/></w:style>
    <w:style w:type="paragraph" w:styleId="Outlined"><w:name w:val="Chapter"/><w:pPr><w:outlineLvl w:val="1"/></w:pPr></w:style>
    """#

    // MARK: A real file

    func testRealDocumentKeepsItsHeadingsBulletsAndTable() throws {
        let text = try DocxRenderer.render(try ZipArchive(url: try fixtureURL("sample.docx")))
        let body = try font(text, at: "ordinary sentence")
        let heading1 = try font(text, at: "Quarterly Research Notes")
        let heading2 = try font(text, at: "Findings")
        XCTAssertGreaterThan(heading1.pointSize, heading2.pointSize)
        XCTAssertGreaterThan(heading2.pointSize, body.pointSize)
        XCTAssertTrue(NSFontManager.shared.traits(of: heading1).contains(.boldFontMask))

        XCTAssertTrue(text.string.contains("•\tResponses rose in every cohort."), "bullets come from the List Bullet style: \(text.string)")
        XCTAssertTrue(NSFontManager.shared.traits(of: try font(text, at: "bold text")).contains(.boldFontMask))
        XCTAssertTrue(NSFontManager.shared.traits(of: try font(text, at: "italic text")).contains(.italicFontMask))

        let cell = attribute(.paragraphStyle, text, at: "Cohort") as? NSParagraphStyle
        let block = try XCTUnwrap(cell?.textBlocks.first as? NSTextTableBlock, "table cells carry a text-table block")
        XCTAssertEqual(block.table.numberOfColumns, 2)
        XCTAssertEqual(block.startingRow, 0)
        let spring = (attribute(.paragraphStyle, text, at: "Spring") as? NSParagraphStyle)?.textBlocks.first as? NSTextTableBlock
        XCTAssertEqual(spring?.startingRow, 1)
        let rate = (attribute(.paragraphStyle, text, at: "41%") as? NSParagraphStyle)?.textBlocks.first as? NSTextTableBlock
        XCTAssertEqual(rate?.startingColumn, 1)
    }

    // MARK: Headings

    func testHeadingKindsAreFoundByNameBasedOnAndOutlineLevel() throws {
        let text = try docx(
            body: p("A title", style: "Title") + p("One", style: "Heading1") + p("Two", style: "Heading2")
                + p("Derived", style: "MyHeading") + p("Outlined", style: "Outlined") + p("Plain"),
            styles: Self.headingStyles
        )
        let sizes = try ["A title", "One", "Two", "Derived", "Outlined", "Plain"].map { try font(text, at: $0).pointSize }
        XCTAssertEqual(sizes[0], 28)
        XCTAssertGreaterThan(sizes[1], sizes[2])
        XCTAssertEqual(sizes[3], sizes[1], "a style based on Heading 1 is a Heading 1")
        XCTAssertEqual(sizes[4], sizes[2], "outline level 1 is a second-level heading")
        XCTAssertEqual(sizes[5], 14)
    }

    func testAStyleLoopDoesNotHang() throws {
        let styles = #"<w:style w:styleId="A"><w:name w:val="a"/><w:basedOn w:val="B"/></w:style><w:style w:styleId="B"><w:name w:val="b"/><w:basedOn w:val="A"/></w:style>"#
        let text = try docx(body: p("Loops", style: "A"), styles: styles)
        XCTAssertTrue(text.string.contains("Loops"))
    }

    // MARK: Lists

    private static let numbering = #"""
    <w:abstractNum w:abstractNumId="0"><w:lvl w:ilvl="0"><w:numFmt w:val="bullet"/></w:lvl><w:lvl w:ilvl="1"><w:numFmt w:val="bullet"/></w:lvl></w:abstractNum>
    <w:abstractNum w:abstractNumId="1"><w:lvl w:ilvl="0"><w:numFmt w:val="decimal"/></w:lvl><w:lvl w:ilvl="1"><w:numFmt w:val="lowerLetter"/></w:lvl><w:lvl w:ilvl="2"><w:numFmt w:val="lowerRoman"/></w:lvl></w:abstractNum>
    <w:num w:numId="1"><w:abstractNumId w:val="0"/></w:num>
    <w:num w:numId="2"><w:abstractNumId w:val="1"/></w:num>
    """#

    private func item(_ text: String, num: Int, level: Int = 0) -> String {
        p(text, extra: #"<w:numPr><w:ilvl w:val="\#(level)"/><w:numId w:val="\#(num)"/></w:numPr>"#)
    }

    func testNumberedListsCountAndNestAndRestartLowerLevels() throws {
        let text = try docx(
            body: item("first", num: 2) + item("sub a", num: 2, level: 1) + item("sub b", num: 2, level: 1) + item("deep", num: 2, level: 2)
                + item("second", num: 2) + item("sub again", num: 2, level: 1),
            numbering: Self.numbering
        )
        let lines = text.string.components(separatedBy: "\n")
        XCTAssertEqual(Array(lines.prefix(6)), ["1.\tfirst", "a.\tsub a", "b.\tsub b", "i.\tdeep", "2.\tsecond", "a.\tsub again"])

        let top = attribute(.paragraphStyle, text, at: "first") as? NSParagraphStyle
        let nested = attribute(.paragraphStyle, text, at: "sub a") as? NSParagraphStyle
        XCTAssertGreaterThan(nested?.headIndent ?? 0, top?.headIndent ?? 0)
    }

    func testBulletsAndSeparateListsCountSeparately() throws {
        let text = try docx(
            body: item("dot", num: 1) + item("ring", num: 1, level: 1) + item("one", num: 2) + item("two", num: 2),
            numbering: Self.numbering
        )
        XCTAssertEqual(text.string.components(separatedBy: "\n").prefix(4).map { $0 }, ["•\tdot", "◦\tring", "1.\tone", "2.\ttwo"])
    }

    func testListNumberingFromTheStyleAndNumIdZeroSwitchesItOff() throws {
        let styles = #"<w:style w:styleId="Bullets"><w:name w:val="List Bullet"/><w:pPr><w:numPr><w:numId w:val="1"/></w:numPr></w:pPr></w:style>"#
        let text = try docx(
            body: p("from style", style: "Bullets") + p("switched off", style: "Bullets", extra: #"<w:numPr><w:numId w:val="0"/></w:numPr>"#),
            styles: styles, numbering: Self.numbering
        )
        XCTAssertEqual(text.string.components(separatedBy: "\n").prefix(2).map { $0 }, ["•\tfrom style", "switched off"])
    }

    func testHugeListNumbersDoNotCrash() throws {
        let text = try docx(body: item("x", num: 2, level: 99) + item("y", num: 2, level: -3), numbering: Self.numbering)
        XCTAssertTrue(text.string.contains("x") && text.string.contains("y"))
    }

    // MARK: Inline formatting

    func testRunFormatting() throws {
        let body = #"""
        <w:p><w:r><w:rPr><w:b/></w:rPr><w:t>bold</w:t></w:r><w:r><w:rPr><w:b w:val="0"/></w:rPr><w:t>notbold</w:t></w:r>
        <w:r><w:rPr><w:u w:val="single"/></w:rPr><w:t>under</w:t></w:r><w:r><w:rPr><w:strike/></w:rPr><w:t>struck</w:t></w:r>
        <w:r><w:rPr><w:vertAlign w:val="superscript"/></w:rPr><w:t>sup</w:t></w:r>
        <w:r><w:t>a</w:t><w:tab/><w:t>b</w:t><w:br/><w:t>c</w:t><w:noBreakHyphen/><w:t>d</w:t></w:r></w:p>
        """#
        let text = try docx(body: body)
        XCTAssertTrue(NSFontManager.shared.traits(of: try font(text, at: "bold")).contains(.boldFontMask))
        XCTAssertFalse(NSFontManager.shared.traits(of: try font(text, at: "notbold")).contains(.boldFontMask), "w:val=0 turns it off")
        XCTAssertNotNil(attribute(.underlineStyle, text, at: "under"))
        XCTAssertNotNil(attribute(.strikethroughStyle, text, at: "struck"))
        XCTAssertGreaterThan((attribute(.baselineOffset, text, at: "sup") as? CGFloat) ?? 0, 0)
        XCTAssertTrue(text.string.contains("a\tb\nc\u{2011}d"))
    }

    func testPageBreaksAreNotShownAsBlankLines() throws {
        let text = try docx(body: #"<w:p><w:r><w:t>a</w:t><w:br w:type="page"/><w:t>b</w:t></w:r></w:p>"#)
        XCTAssertTrue(text.string.hasPrefix("ab\n"))
    }

    func testFieldCodesDeletionsAndHiddenMachineryAreNotShown() throws {
        let body = #"""
        <w:p><w:r><w:t>Visible </w:t></w:r><w:r><w:instrText> HYPERLINK "http://evil.example" </w:instrText></w:r>
        <w:del><w:r><w:delText>deleted words</w:delText></w:r></w:del><w:ins><w:r><w:t>inserted</w:t></w:r></w:ins>
        <w:bookmarkStart w:id="0" w:name="x"/><w:proofErr w:type="spellStart"/></w:p>
        """#
        let text = try docx(body: body)
        XCTAssertEqual(text.string.trimmingCharacters(in: .whitespacesAndNewlines), "Visible inserted")
    }

    func testImagesAreMarkedNotSilentlyDropped() throws {
        let text = try docx(body: #"<w:p><w:r><w:t>Before</w:t></w:r><w:r><w:drawing/></w:r><w:r><w:t>After</w:t></w:r></w:p>"#)
        XCTAssertTrue(text.string.contains("Before[image]After"))
    }

    func testAlignment() throws {
        let text = try docx(body: p("middle", extra: #"<w:jc w:val="center"/>"#) + p("end", extra: #"<w:jc w:val="right"/>"#))
        XCTAssertEqual((attribute(.paragraphStyle, text, at: "middle") as? NSParagraphStyle)?.alignment, .center)
        XCTAssertEqual((attribute(.paragraphStyle, text, at: "end") as? NSParagraphStyle)?.alignment, .right)
    }

    // MARK: Links

    func testOnlyExternalWebLinksAreClickable() throws {
        let rels = #"""
        <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink" Target="https://example.com/page" TargetMode="External"/>
        <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink" Target="javascript:alert(1)" TargetMode="External"/>
        <Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink" Target="file:///etc/passwd" TargetMode="External"/>
        <Relationship Id="rId4" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink" Target="mailto:a@b.c" TargetMode="External"/>
        """#
        let body = #"""
        <w:p><w:hyperlink r:id="rId1"><w:r><w:t>web</w:t></w:r></w:hyperlink> <w:hyperlink r:id="rId2"><w:r><w:t>script</w:t></w:r></w:hyperlink>
        <w:hyperlink r:id="rId3"><w:r><w:t>local</w:t></w:r></w:hyperlink> <w:hyperlink r:id="rId4"><w:r><w:t>mail</w:t></w:r></w:hyperlink>
        <w:hyperlink w:anchor="top"><w:r><w:t>internal</w:t></w:r></w:hyperlink></w:p>
        """#
        let text = try docx(body: body, relationships: rels)
        XCTAssertEqual((attribute(.link, text, at: "web") as? URL)?.absoluteString, "https://example.com/page")
        XCTAssertNil(attribute(.link, text, at: "script"))
        XCTAssertNil(attribute(.link, text, at: "local"))
        XCTAssertNotNil(attribute(.link, text, at: "mail"))
        XCTAssertNil(attribute(.link, text, at: "internal"))
        XCTAssertTrue(text.string.contains("script"), "the words are still shown, just not clickable")
    }

    // MARK: Tables

    private func cell(_ text: String, span: Int? = nil) -> String {
        #"<w:tc><w:tcPr>\#(span.map { "<w:gridSpan w:val=\"\($0)\"/>" } ?? "")</w:tcPr>\#(p(text))</w:tc>"#
    }

    func testTablesKeepRowsColumnsAndMergedCells() throws {
        let table = "<w:tbl>" + "<w:tr>" + cell("wide", span: 2) + cell("c") + "</w:tr>" + "<w:tr>" + cell("a") + cell("b") + cell("c2") + "</w:tr>" + "<w:tr><w:tc><w:p/></w:tc></w:tr></w:tbl>"
        let text = try docx(body: table)
        func block(_ needle: String) -> NSTextTableBlock? {
            (attribute(.paragraphStyle, text, at: needle) as? NSParagraphStyle)?.textBlocks.first as? NSTextTableBlock
        }
        XCTAssertEqual(block("wide")?.table.numberOfColumns, 3)
        XCTAssertEqual(block("wide")?.columnSpan, 2)
        XCTAssertEqual(block("c")?.startingColumn, 2)
        XCTAssertEqual(block("b")?.startingColumn, 1)
        XCTAssertEqual(block("b")?.startingRow, 1)
        XCTAssertEqual(block("c2")?.startingColumn, 2)
    }

    func testNestedTablesAndContentControlsAreFlattenedNotLost() throws {
        let nested = "<w:tbl><w:tr><w:tc>\(p("outer"))<w:tbl><w:tr><w:tc>\(p("inner"))</w:tc></w:tr></w:tbl></w:tc></w:tr></w:tbl>"
        let control = "<w:sdt><w:sdtContent>\(p("in a content control"))</w:sdtContent></w:sdt>"
        let text = try docx(body: nested + control)
        XCTAssertTrue(text.string.contains("outer"))
        XCTAssertTrue(text.string.contains("inner"))
        XCTAssertTrue(text.string.contains("in a content control"))
    }

    // MARK: Package-level

    func testBlankParagraphsStaySmallAndAnEmptyDocumentSaysSo() throws {
        let blank = try docx(body: p("a") + "<w:p/><w:p/>" + p("b"))
        XCTAssertEqual(blank.string, "a\n\n\nb\n")
        // "a\n" + two blank paragraphs + "b\n": the newlines at 2 and 3 belong to the blank ones.
        let blankFont = try XCTUnwrap(blank.attribute(.font, at: 2, effectiveRange: nil) as? NSFont)
        XCTAssertLessThan(blankFont.pointSize, 14, "blank paragraphs are kept but short")

        let empty = try docx(body: "")
        XCTAssertEqual(empty.string, "This document has no text.")
    }

    func testMissingBodyAndMissingStylesFilesFailOrDegradeCleanly() throws {
        XCTAssertThrowsError(try DocxRenderer.render(try ZipArchive(data: TestZip.make([.init(name: "other.txt", data: Data("x".utf8))])))) {
            XCTAssertTrue($0 is DocxError)
        }
        // No styles.xml / numbering.xml at all: the text still comes through.
        let bare = try ZipArchive(data: TestZip.make([.init(name: "word/document.xml", data: Data(#"<w:document \#(Self.w)><w:body>\#(p("still readable", style: "Heading1"))</w:body></w:document>"#.utf8))]))
        XCTAssertTrue(try DocxRenderer.render(bare).string.contains("still readable"))
        XCTAssertThrowsError(try DocxRenderer.render(try ZipArchive(data: TestZip.make([.init(name: "word/document.xml", data: Data("<w:document><unclosed".utf8))]))))
    }

    func testFindsTheMainPartThroughThePackageRelationships() throws {
        let archive = try ZipArchive(data: TestZip.make([
            .init(name: "_rels/.rels", data: Data(#"<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/main.xml"/></Relationships>"#.utf8)),
            .init(name: "word/main.xml", data: Data(#"<w:document \#(Self.w)><w:body>\#(p("in main.xml"))</w:body></w:document>"#.utf8)),
        ]))
        XCTAssertTrue(try DocxRenderer.render(archive).string.contains("in main.xml"))
    }

    func testExternalEntitiesAreNotLoaded() throws {
        let hostile = #"<?xml version="1.0"?><!DOCTYPE x [<!ENTITY leak SYSTEM "file:///etc/hosts">]><w:document \#(Self.w)><w:body><w:p><w:r><w:t>&leak;</w:t></w:r></w:p></w:body></w:document>"#
        let archive = try ZipArchive(data: TestZip.make([.init(name: "word/document.xml", data: Data(hostile.utf8))]))
        let text = (try? DocxRenderer.render(archive))?.string ?? ""
        XCTAssertFalse(text.contains("localhost"), "a local file must never leak into the text")
    }

    func testAVeryLongDocumentIsCutAndSaysSo() throws {
        let entries: [TestZip.Entry] = [.init(name: "word/document.xml", data: Data(#"<w:document \#(Self.w)><w:body>\#(String(repeating: p(String(repeating: "x", count: 500)), count: 40))</w:body></w:document>"#.utf8), deflate: true)]
        let text = try DocxRenderer.render(try ZipArchive(data: TestZip.make(entries)), maxCharacters: 5_000)
        XCTAssertLessThan(text.length, 5_000 + 501 + 100, "stops soon after the limit")
        XCTAssertTrue(text.string.contains("isn't shown"))
        XCTAssertFalse(try DocxRenderer.render(try ZipArchive(data: TestZip.make(entries))).string.contains("isn't shown"), "a normal-sized document is shown in full")
    }
}
