import AppKit

enum DocxError: LocalizedError {
    case noDocument

    var errorDescription: String? { "This file has no readable document body." }
}

/// Turns a Word document into rich text: headings, bold/italic/underline,
/// bulleted and numbered lists (with nesting), links, tables.
///
/// The system's own .docx importer was tried first, but it ignores
/// paragraph styles, so headings and bullets came out as plain lines. This
/// reads the styles and numbering definitions itself. What it leaves out:
/// images (marked with "[image]"), text boxes, headers, footers, footnotes,
/// and exact fonts, colors and page layout.
///
/// The output is meant for a white page: black text, dim secondary text.
enum DocxRenderer {
    struct Palette {
        var text = NSColor.black
        var dim = NSColor(white: 0.45, alpha: 1)
        var link = NSColor(srgbRed: 0, green: 0.37, blue: 0.85, alpha: 1)
        var border = NSColor(white: 0.72, alpha: 1)
    }

    /// Past this much text the rest is left off, so a huge file can't freeze the reader.
    static let maxCharacters = 3_000_000

    static func render(_ archive: ZipArchive, palette: Palette = Palette(), maxCharacters: Int = DocxRenderer.maxCharacters) throws -> NSAttributedString {
        let documentPath = try mainDocumentPath(in: archive)
        let document = try parse(archive.read(documentPath))
        guard let body = (try document.nodes(forXPath: "//*[local-name()='body']")).first as? XMLElement else { throw DocxError.noDocument }
        let renderer = Renderer(archive: archive, documentPath: documentPath, palette: palette, maxCharacters: maxCharacters)
        renderer.renderBlocks(of: body, in: nil)
        return renderer.finish()
    }

    // MARK: Package

    private static func mainDocumentPath(in archive: ZipArchive) throws -> String {
        if let data = try? archive.read("_rels/.rels"), let rels = try? parse(data),
           let relationships = try? rels.nodes(forXPath: "//*[local-name()='Relationship']") {
            for case let rel as XMLElement in relationships where rel.attribute(forName: "Type")?.stringValue?.hasSuffix("/officeDocument") == true {
                if let target = rel.attribute(forName: "Target")?.stringValue {
                    let path = ZipPaths.resolve(from: "", relative: target)
                    if archive.contains(path) { return path }
                }
            }
        }
        guard archive.contains("word/document.xml") else { throw DocxError.noDocument }
        return "word/document.xml"
    }

    fileprivate static func parse(_ data: Data) throws -> XMLDocument {
        try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever])
    }

    // MARK: Renderer

    private final class Renderer {
        static let wordNamespace = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
        static let relationshipNamespace = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"

        struct StyleInfo {
            var name = ""
            var basedOn: String?
            var outlineLevel: Int?
            var numID: Int?
            var level: Int?
        }

        enum Kind {
            case body, title, subtitle
            case heading(Int)
        }

        let palette: Palette
        let maxCharacters: Int
        var styles: [String: StyleInfo] = [:]
        /// numId → level → number format.
        var numbering: [Int: [Int: String]] = [:]
        /// Relationship id → address, for external links.
        var links: [String: URL] = [:]
        var counters: [Int: [Int]] = [:]
        let output = NSMutableAttributedString()
        var truncated = false

        init(archive: ZipArchive, documentPath: String, palette: Palette, maxCharacters: Int) {
            self.palette = palette
            self.maxCharacters = maxCharacters
            let directory = (documentPath as NSString).deletingLastPathComponent
            let name = (documentPath as NSString).lastPathComponent
            let relsPath = (directory.isEmpty ? "" : directory + "/") + "_rels/\(name).rels"

            var stylesPath = ZipPaths.resolve(from: documentPath, relative: "styles.xml")
            var numberingPath = ZipPaths.resolve(from: documentPath, relative: "numbering.xml")
            if let data = try? archive.read(relsPath), let rels = try? DocxRenderer.parse(data),
               let relationships = try? rels.nodes(forXPath: "//*[local-name()='Relationship']") {
                for case let rel as XMLElement in relationships {
                    guard let id = rel.attribute(forName: "Id")?.stringValue, let type = rel.attribute(forName: "Type")?.stringValue,
                          let target = rel.attribute(forName: "Target")?.stringValue else { continue }
                    if type.hasSuffix("/styles") { stylesPath = ZipPaths.resolve(from: documentPath, relative: target) }
                    if type.hasSuffix("/numbering") { numberingPath = ZipPaths.resolve(from: documentPath, relative: target) }
                    if type.hasSuffix("/hyperlink"), rel.attribute(forName: "TargetMode")?.stringValue == "External",
                       let url = URL(string: target), MarkdownRenderer.isSafeLink(url) {
                        links[id] = url
                    }
                }
            }
            if let data = try? archive.read(stylesPath), let doc = try? DocxRenderer.parse(data) { readStyles(doc) }
            if let data = try? archive.read(numberingPath), let doc = try? DocxRenderer.parse(data) { readNumbering(doc) }
        }

        // MARK: Definitions

        private func readStyles(_ doc: XMLDocument) {
            guard let nodes = try? doc.nodes(forXPath: "//*[local-name()='style']") else { return }
            for case let style as XMLElement in nodes {
                guard let id = attribute(style, "styleId") else { continue }
                var info = StyleInfo()
                info.name = (attribute(child(style, "name"), "val") ?? "").lowercased()
                info.basedOn = attribute(child(style, "basedOn"), "val")
                if let properties = child(style, "pPr") {
                    info.outlineLevel = attribute(child(properties, "outlineLvl"), "val").flatMap { Int($0) }
                    let numPr = child(properties, "numPr")
                    info.numID = attribute(child(numPr, "numId"), "val").flatMap { Int($0) }
                    info.level = attribute(child(numPr, "ilvl"), "val").flatMap { Int($0) }
                }
                styles[id] = info
            }
        }

        private func readNumbering(_ doc: XMLDocument) {
            var abstract: [String: [Int: String]] = [:]
            if let nodes = try? doc.nodes(forXPath: "//*[local-name()='abstractNum']") {
                for case let node as XMLElement in nodes {
                    guard let id = attribute(node, "abstractNumId") else { continue }
                    var levels: [Int: String] = [:]
                    for level in children(node, "lvl") {
                        if let index = attribute(level, "ilvl").flatMap({ Int($0) }) {
                            levels[index] = attribute(child(level, "numFmt"), "val") ?? "decimal"
                        }
                    }
                    abstract[id] = levels
                }
            }
            if let nodes = try? doc.nodes(forXPath: "//*[local-name()='num']") {
                for case let node as XMLElement in nodes {
                    if let numID = attribute(node, "numId").flatMap({ Int($0) }),
                       let abstractID = attribute(child(node, "abstractNumId"), "val"), let levels = abstract[abstractID] {
                        numbering[numID] = levels
                    }
                }
            }
        }

        // MARK: Blocks

        /// Paragraphs and tables inside `container` (the body, a table cell, a content control).
        func renderBlocks(of container: XMLElement, in block: NSTextBlock?) {
            for element in elements(container) {
                guard !truncated else { return }
                switch element.localName {
                case "p": renderParagraph(element, in: block)
                case "tbl": renderTable(element, in: block)
                case "sdt": if let content = child(element, "sdtContent") { renderBlocks(of: content, in: block) }
                default: break
                }
            }
        }

        private func renderTable(_ table: XMLElement, in outer: NSTextBlock?) {
            let rows = children(table, "tr")
            guard !rows.isEmpty else { return }
            if let outer {
                // A table inside a table cell: flattened into the cell's own paragraphs.
                for row in rows { for cell in children(row, "tc") { renderBlocks(of: cell, in: outer) } }
                return
            }
            var layout: [[(cell: XMLElement, column: Int, span: Int)]] = []
            for row in rows {
                var column = 0
                var cells: [(XMLElement, Int, Int)] = []
                for cell in children(row, "tc") {
                    let span = min(max(attribute(child(child(cell, "tcPr"), "gridSpan"), "val").flatMap { Int($0) } ?? 1, 1), 64)
                    cells.append((cell, column, span))
                    column += span
                }
                layout.append(cells)
            }
            let columns = max(layout.map { $0.map { $0.column + $0.span }.max() ?? 0 }.max() ?? 1, 1)
            let textTable = NSTextTable()
            textTable.numberOfColumns = columns
            for (rowIndex, cells) in layout.enumerated() {
                for (cell, column, span) in cells {
                    let block = NSTextTableBlock(table: textTable, startingRow: rowIndex, rowSpan: 1, startingColumn: column, columnSpan: span)
                    block.setBorderColor(palette.border)
                    block.setWidth(0.75, type: .absoluteValueType, for: .border)
                    block.setWidth(5, type: .absoluteValueType, for: .padding)
                    block.setContentWidth(100 / CGFloat(columns) * CGFloat(span), type: .percentageValueType)
                    let before = output.length
                    renderBlocks(of: cell, in: block)
                    if output.length == before { appendParagraph(NSAttributedString(string: "\n"), kind: .body, in: block, alignment: .natural, indent: nil) }
                }
            }
        }

        // MARK: Paragraphs

        private func renderParagraph(_ paragraph: XMLElement, in block: NSTextBlock?) {
            let properties = child(paragraph, "pPr")
            let styleID = attribute(child(properties, "pStyle"), "val")
            let kind = self.kind(ofStyle: styleID)
            let base = font(for: kind)

            var line = NSMutableAttributedString()
            var indent: (level: Int, marker: String)?
            if let (numID, level) = listPosition(for: properties, styleID: styleID), let marker = marker(numID: numID, level: level) {
                indent = (level, marker)
                line.append(NSAttributedString(string: marker + "\t", attributes: [.font: base, .foregroundColor: palette.dim]))
            }
            appendInline(of: paragraph, link: nil, base: base, to: line)

            let alignment: NSTextAlignment
            switch attribute(child(properties, "jc"), "val") {
            case "center": alignment = .center
            case "right", "end": alignment = .right
            case "both", "distribute": alignment = .justified
            default: alignment = .natural
            }

            // Blank paragraphs are Word's way of spacing; keep them, but short.
            if line.length == 0 || (indent == nil && line.string.trimmingCharacters(in: .whitespaces).isEmpty) {
                line = NSMutableAttributedString(string: "", attributes: [.font: NSFont.systemFont(ofSize: 7)])
            }
            line.append(NSAttributedString(string: "\n", attributes: [.font: line.length == 0 ? NSFont.systemFont(ofSize: 7) : base]))
            appendParagraph(line, kind: kind, in: block, alignment: alignment, indent: indent.map { $0.level })
        }

        private func appendParagraph(_ text: NSAttributedString, kind: Kind, in block: NSTextBlock?, alignment: NSTextAlignment, indent level: Int?) {
            guard !truncated else { return }
            let style = NSMutableParagraphStyle()
            style.alignment = alignment
            style.lineSpacing = 2
            style.paragraphSpacing = block == nil ? 6 : 0
            switch kind {
            case .title: style.paragraphSpacingBefore = 4; style.paragraphSpacing = 12
            case .heading: style.paragraphSpacingBefore = 12; style.paragraphSpacing = 4
            default: break
            }
            if let level {
                let hanging: CGFloat = 20
                let left = 14 + CGFloat(level) * 22 + hanging
                style.firstLineHeadIndent = left - hanging
                style.headIndent = left
                style.tabStops = [NSTextTab(textAlignment: .left, location: left)]
                style.paragraphSpacing = 2
            }
            if let block { style.textBlocks = [block] }

            let styled = NSMutableAttributedString(attributedString: text)
            styled.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: styled.length))
            output.append(styled)
            if output.length > maxCharacters { truncated = true }
        }

        func finish() -> NSAttributedString {
            if truncated {
                output.append(NSAttributedString(string: "\n[The rest of this document isn't shown — it is very long.]\n", attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: palette.dim]))
            }
            if output.length == 0 {
                output.append(NSAttributedString(string: "This document has no text.", attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: palette.dim]))
            }
            return output
        }

        // MARK: Styles and lists

        private func kind(ofStyle id: String?) -> Kind {
            var current = id
            var depth = 0
            while let styleID = current, depth < 12, let info = styles[styleID] {
                if info.name == "title" { return .title }
                if info.name == "subtitle" { return .subtitle }
                if info.name.hasPrefix("heading "), let level = Int(info.name.dropFirst("heading ".count)), level >= 1 {
                    return .heading(min(level, 6))
                }
                if let outline = info.outlineLevel, outline >= 0, outline < 9 { return .heading(min(outline + 1, 6)) }
                current = info.basedOn
                depth += 1
            }
            return .body
        }

        private func font(for kind: Kind) -> NSFont {
            switch kind {
            case .body: return NSFont.systemFont(ofSize: 14)
            case .title: return NSFont.systemFont(ofSize: 28, weight: .bold)
            case .subtitle: return NSFont.systemFont(ofSize: 17, weight: .regular)
            case .heading(let level):
                let sizes: [CGFloat] = [0, 24, 20, 17, 15, 14, 14]
                return NSFont.systemFont(ofSize: sizes[level], weight: .bold)
            }
        }

        private func listPosition(for properties: XMLElement?, styleID: String?) -> (numID: Int, level: Int)? {
            let direct = child(properties, "numPr")
            var numID = attribute(child(direct, "numId"), "val").flatMap { Int($0) }
            var level = attribute(child(direct, "ilvl"), "val").flatMap { Int($0) }
            var current = styleID
            var depth = 0
            while let id = current, depth < 12, let info = styles[id], numID == nil || level == nil {
                if numID == nil { numID = info.numID }
                if level == nil { level = info.level }
                current = info.basedOn
                depth += 1
            }
            // numId 0 switches numbering off.
            guard let numID, numID != 0 else { return nil }
            return (numID, min(max(level ?? 0, 0), 8))
        }

        private func marker(numID: Int, level: Int) -> String? {
            let format = numbering[numID]?[level] ?? "bullet"
            if format == "none" { return nil }
            if format == "bullet" { return ["•", "◦", "▪"][level % 3] }
            var counts = counters[numID] ?? Array(repeating: 0, count: 9)
            counts[level] += 1
            for deeper in (level + 1)..<9 { counts[deeper] = 0 }
            counters[numID] = counts
            let number = counts[level]
            switch format {
            case "lowerLetter": return Self.letters(number).lowercased() + "."
            case "upperLetter": return Self.letters(number) + "."
            case "lowerRoman": return Self.roman(number).lowercased() + "."
            case "upperRoman": return Self.roman(number) + "."
            default: return "\(number)."
            }
        }

        private static func letters(_ number: Int) -> String {
            var number = max(number, 1)
            var result = ""
            while number > 0 {
                number -= 1
                result = String(UnicodeScalar(UInt8(65 + number % 26))) + result
                number /= 26
            }
            return result
        }

        private static func roman(_ number: Int) -> String {
            guard number > 0, number < 4000 else { return "\(number)" }
            var remaining = number
            var result = ""
            for (value, symbol) in [(1000, "M"), (900, "CM"), (500, "D"), (400, "CD"), (100, "C"), (90, "XC"), (50, "L"), (40, "XL"), (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")] {
                while remaining >= value { result += symbol; remaining -= value }
            }
            return result
        }

        // MARK: Runs

        private func appendInline(of container: XMLElement, link: URL?, base: NSFont, to text: NSMutableAttributedString) {
            for element in elements(container) {
                switch element.localName {
                case "r":
                    appendRun(element, link: link, base: base, to: text)
                case "hyperlink":
                    let id = element.attribute(forLocalName: "id", uri: Self.relationshipNamespace)?.stringValue
                    appendInline(of: element, link: id.flatMap { links[$0] } ?? link, base: base, to: text)
                case "ins", "smartTag", "fldSimple", "customXml", "sdtContent":
                    appendInline(of: element, link: link, base: base, to: text)
                case "sdt":
                    if let content = child(element, "sdtContent") { appendInline(of: content, link: link, base: base, to: text) }
                default:
                    break // pPr, bookmarks, deletions (w:del), proofing marks, …
                }
            }
        }

        private func appendRun(_ run: XMLElement, link: URL?, base: NSFont, to text: NSMutableAttributedString) {
            let properties = child(run, "rPr")
            var font = base
            if isOn(child(properties, "b")) { font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) }
            if isOn(child(properties, "i")) { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }

            var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: palette.text]
            if isOn(child(properties, "strike")) || isOn(child(properties, "dstrike")) {
                attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            }
            if let underline = attribute(child(properties, "u"), "val"), underline != "none" {
                attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
            }
            switch attribute(child(properties, "vertAlign"), "val") {
            case "superscript":
                attributes[.font] = NSFont(descriptor: font.fontDescriptor, size: font.pointSize * 0.75) ?? font
                attributes[.baselineOffset] = font.pointSize * 0.35
            case "subscript":
                attributes[.font] = NSFont(descriptor: font.fontDescriptor, size: font.pointSize * 0.75) ?? font
                attributes[.baselineOffset] = -font.pointSize * 0.2
            default: break
            }
            if let link {
                attributes[.link] = link
                attributes[.foregroundColor] = palette.link
                attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
            }

            var content = ""
            for part in elements(run) {
                switch part.localName {
                case "t": content += part.stringValue ?? ""
                case "tab": content += "\t"
                case "br", "cr": if attribute(part, "type") != "page" { content += "\n" }
                case "noBreakHyphen": content += "\u{2011}"
                case "drawing", "pict":
                    if !content.isEmpty { text.append(NSAttributedString(string: content, attributes: attributes)); content = "" }
                    text.append(NSAttributedString(string: "[image]", attributes: [.font: font, .foregroundColor: palette.dim]))
                default: break // instrText (field codes), delText, footnote references, …
                }
            }
            if !content.isEmpty { text.append(NSAttributedString(string: content, attributes: attributes)) }
        }

        // MARK: XML helpers

        func elements(_ element: XMLElement) -> [XMLElement] { (element.children ?? []).compactMap { $0 as? XMLElement } }

        func children(_ element: XMLElement, _ name: String) -> [XMLElement] { elements(element).filter { $0.localName == name } }

        func child(_ element: XMLElement?, _ name: String) -> XMLElement? {
            guard let element else { return nil }
            return elements(element).first { $0.localName == name }
        }

        /// A `w:`-namespaced attribute, whatever prefix the file uses.
        func attribute(_ element: XMLElement?, _ name: String) -> String? {
            guard let element else { return nil }
            return element.attribute(forLocalName: name, uri: Self.wordNamespace)?.stringValue ?? element.attribute(forName: name)?.stringValue
        }

        /// A toggle like `<w:b/>`: on unless it says `w:val="0"`/`false`/`off`.
        func isOn(_ element: XMLElement?) -> Bool {
            guard let element else { return false }
            guard let value = attribute(element, "val")?.lowercased() else { return true }
            return !["0", "false", "off"].contains(value)
        }
    }
}
