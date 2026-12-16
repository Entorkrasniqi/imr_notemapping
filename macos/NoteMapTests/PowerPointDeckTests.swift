import XCTest
@testable import NoteMap

final class PowerPointDeckTests: XCTestCase {
    // MARK: A real file

    func testReadsARealPresentation() throws {
        let deck = try PowerPointDeck.parse(try ZipArchive(url: try fixtureURL("sample.pptx")))
        XCTAssertEqual(deck.slides.map(\.number), [1, 2])

        XCTAssertEqual(deck.slides[0].title, "Sampling Methods")
        XCTAssertEqual(deck.slides[0].lines.map(\.text), ["A short introduction"])
        XCTAssertFalse(deck.slides[0].lines[0].isBullet, "a subtitle isn't a bullet")
        XCTAssertNil(deck.slides[0].notes)

        XCTAssertEqual(deck.slides[1].title, "Why it matters")
        XCTAssertEqual(deck.slides[1].lines.map(\.text), ["Representative samples", "Cheaper than a census"])
        XCTAssertTrue(deck.slides[1].lines.allSatisfy(\.isBullet), "body placeholders are bulleted")
        XCTAssertEqual(deck.slides[1].notes, "Mention the 2019 study.")
    }

    // MARK: Hand-built presentations

    private static let ns = #"xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships""#

    private func slideXML(_ shapes: String) -> String {
        #"<p:sld \#(Self.ns)><p:cSld><p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/>\#(shapes)</p:spTree></p:cSld></p:sld>"#
    }

    private func shape(_ text: String, placeholder: String? = nil, paragraphProperties: String = "") -> String {
        let ph = placeholder.map { "<p:ph \($0)/>" } ?? ""
        return #"<p:sp><p:nvSpPr><p:cNvPr id="2" name="S"/><p:cNvSpPr/><p:nvPr>\#(ph)</p:nvPr></p:nvSpPr><p:spPr/><p:txBody><a:bodyPr/><a:p>\#(paragraphProperties)<a:r><a:t>\#(text)</a:t></a:r></a:p></p:txBody></p:sp>"#
    }

    /// A deck whose `sldIdLst` order differs from its file names.
    private func deck(slideFiles: [(name: String, xml: String)], order: [String], extra: [TestZip.Entry] = []) throws -> PowerPointDeck {
        var rels = ""
        var ids = ""
        for (index, file) in order.enumerated() {
            rels += #"<Relationship Id="rId\#(index + 1)" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide" Target="slides/\#(file)"/>"#
            ids += #"<p:sldId id="\#(256 + index)" r:id="rId\#(index + 1)"/>"#
        }
        var entries: [TestZip.Entry] = [
            .init(name: "ppt/presentation.xml", data: Data(#"<p:presentation \#(Self.ns)><p:sldIdLst>\#(ids)</p:sldIdLst></p:presentation>"#.utf8)),
            .init(name: "ppt/_rels/presentation.xml.rels", data: Data(#"<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\#(rels)</Relationships>"#.utf8)),
        ]
        entries += slideFiles.map { .init(name: "ppt/slides/\($0.name)", data: Data($0.xml.utf8), deflate: true) }
        entries += extra
        return try PowerPointDeck.parse(try ZipArchive(data: TestZip.make(entries)))
    }

    func testSlidesFollowThePresentationOrderNotTheFileNames() throws {
        let result = try deck(
            slideFiles: [
                ("slide1.xml", slideXML(shape("Was first, moved last", placeholder: #"type="title""#))),
                ("slide2.xml", slideXML(shape("Was second, now first", placeholder: #"type="title""#))),
                ("slide10.xml", slideXML(shape("Was tenth", placeholder: #"type="title""#))),
            ],
            order: ["slide2.xml", "slide10.xml", "slide1.xml"]
        )
        XCTAssertEqual(result.slides.map(\.title), ["Was second, now first", "Was tenth", "Was first, moved last"])
        XCTAssertEqual(result.slides.map(\.number), [1, 2, 3])
    }

    func testFallsBackToFileNamesWithoutAnOrderList() throws {
        let archive = try ZipArchive(data: TestZip.make([
            .init(name: "ppt/slides/slide10.xml", data: Data(slideXML(shape("ten", placeholder: #"type="title""#)).utf8)),
            .init(name: "ppt/slides/slide2.xml", data: Data(slideXML(shape("two", placeholder: #"type="title""#)).utf8)),
        ]))
        XCTAssertEqual(try PowerPointDeck.parse(archive).slides.map(\.title), ["two", "ten"], "natural order, so 2 comes before 10")
    }

    func testBulletsLevelsAndBoilerplate() throws {
        let body = #"""
        <p:sp><p:nvSpPr><p:cNvPr id="3" name="B"/><p:cNvSpPr/><p:nvPr><p:ph idx="1"/></p:nvPr></p:nvSpPr><p:spPr/><p:txBody><a:bodyPr/>
        <a:p><a:r><a:t>Top</a:t></a:r></a:p>
        <a:p><a:pPr lvl="1"/><a:r><a:t>Nested</a:t></a:r></a:p>
        <a:p><a:pPr lvl="99"/><a:r><a:t>Absurdly deep</a:t></a:r></a:p>
        <a:p><a:pPr><a:buNone/></a:pPr><a:r><a:t>No bullet here</a:t></a:r></a:p>
        <a:p><a:r><a:t>Line one</a:t></a:r><a:br/><a:r><a:t>line two</a:t></a:r></a:p>
        <a:p><a:r><a:t>   </a:t></a:r></a:p>
        </p:txBody></p:sp>
        """#
        let footer = shape("Confidential footer", placeholder: #"type="ftr""#) + shape("7", placeholder: #"type="sldNum""#)
        let loose = shape("A loose text box") + shape("A bulleted box", paragraphProperties: "<a:pPr><a:buChar char=\"-\"/></a:pPr>")
        let result = try deck(slideFiles: [("slide1.xml", slideXML(shape("Title", placeholder: #"type="title""#) + body + footer + loose))], order: ["slide1.xml"])

        let lines = result.slides[0].lines
        XCTAssertEqual(lines.map(\.text), ["Top", "Nested", "Absurdly deep", "No bullet here", "Line one\nline two", "A loose text box", "A bulleted box"])
        XCTAssertEqual(lines.map(\.level), [0, 1, 8, 0, 0, 0, 0], "levels are clamped")
        XCTAssertEqual(lines.map(\.isBullet), [true, true, true, false, true, false, true])
        XCTAssertFalse(lines.contains { $0.text.contains("Confidential") }, "footers and slide numbers are left out")
    }

    func testTablesAndGroupedShapesAreIncluded() throws {
        let table = #"""
        <p:graphicFrame><p:nvGraphicFramePr><p:cNvPr id="4" name="T"/><p:cNvGraphicFramePr/><p:nvPr/></p:nvGraphicFramePr><p:xfrm/><a:graphic><a:graphicData><a:tbl><a:tblGrid/>
        <a:tr><a:tc><a:txBody><a:p><a:r><a:t>Cohort</a:t></a:r></a:p></a:txBody></a:tc><a:tc><a:txBody><a:p><a:r><a:t>Rate</a:t></a:r></a:p></a:txBody></a:tc></a:tr>
        <a:tr><a:tc><a:txBody><a:p><a:r><a:t>Spring</a:t></a:r></a:p></a:txBody></a:tc><a:tc><a:txBody><a:p><a:r><a:t>41%</a:t></a:r></a:p></a:txBody></a:tc></a:tr>
        </a:tbl></a:graphicData></a:graphic></p:graphicFrame>
        """#
        let group = "<p:grpSp><p:nvGrpSpPr><p:cNvPr id=\"9\" name=\"G\"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/>\(shape("Inside a group"))</p:grpSp>"
        let result = try deck(slideFiles: [("slide1.xml", slideXML(table + group))], order: ["slide1.xml"])
        XCTAssertEqual(result.slides[0].lines.map(\.text), ["Cohort | Rate", "Spring | 41%", "Inside a group"])
        XCTAssertNil(result.slides[0].title)
    }

    func testPicturesOnlySlideIsStillListed() throws {
        let result = try deck(slideFiles: [("slide1.xml", slideXML(""))], order: ["slide1.xml"])
        XCTAssertEqual(result.slides.count, 1)
        XCTAssertTrue(result.slides[0].lines.isEmpty)
    }

    func testNotesComeFromTheLinkedNotesSlide() throws {
        let rels = #"<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/notesSlide" Target="../notesSlides/notesSlide7.xml"/></Relationships>"#
        let notes = #"<p:notes \#(Self.ns)><p:cSld><p:spTree>"# + shape("", placeholder: #"type="sldImg""#) + shape("Say this aloud", placeholder: #"type="body" idx="3""#) + shape("3", placeholder: #"type="sldNum""#) + "</p:spTree></p:cSld></p:notes>"
        let result = try deck(
            slideFiles: [("slide1.xml", slideXML(shape("Hi", placeholder: #"type="title""#)))],
            order: ["slide1.xml"],
            extra: [
                .init(name: "ppt/slides/_rels/slide1.xml.rels", data: Data(rels.utf8)),
                .init(name: "ppt/notesSlides/notesSlide7.xml", data: Data(notes.utf8)),
            ]
        )
        XCTAssertEqual(result.slides[0].notes, "Say this aloud")
    }

    // MARK: Bad input

    func testAnArchiveWithoutSlidesIsRejected() throws {
        let archive = try ZipArchive(data: TestZip.make([.init(name: "ppt/presentation.xml", data: Data("<p:presentation/>".utf8))]))
        XCTAssertThrowsError(try PowerPointDeck.parse(archive)) { XCTAssertTrue($0 is PowerPointError) }
    }

    func testBrokenSlideXMLFailsCleanly() throws {
        let archive = try ZipArchive(data: TestZip.make([.init(name: "ppt/slides/slide1.xml", data: Data("<p:sld><unclosed".utf8))]))
        XCTAssertThrowsError(try PowerPointDeck.parse(archive))
    }

    func testExternalEntitiesInASlideAreNotLoaded() throws {
        let hostile = #"<?xml version="1.0"?><!DOCTYPE x [<!ENTITY leak SYSTEM "file:///etc/hosts">]>"# + slideXML(shape("&leak;", placeholder: #"type="title""#))
        let archive = try ZipArchive(data: TestZip.make([.init(name: "ppt/slides/slide1.xml", data: Data(hostile.utf8))]))
        let title = (try? PowerPointDeck.parse(archive))?.slides.first?.title ?? ""
        XCTAssertFalse(title.contains("localhost"), "a local file must never leak into the text")
    }
}
