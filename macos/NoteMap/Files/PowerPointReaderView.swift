import SwiftUI
import AppKit

// MARK: - Reading a .pptx

enum PowerPointError: LocalizedError {
    case noSlides

    var errorDescription: String? { "This presentation has no slides to show." }
}

/// The text of a PowerPoint presentation, slide by slide, in presentation
/// order — titles, bullets (with their indentation), tables and speaker
/// notes. Layout, images and animations aren't reproduced.
///
/// (Quick Look can preview a .pptx in Finder, but inside a sandboxed app it
/// falls back to a single small thumbnail of the first slide, so the file
/// is read directly instead.)
struct PowerPointDeck: Equatable {
    struct Line: Equatable {
        let text: String
        /// 0 for top level, up to 8.
        let level: Int
        let isBullet: Bool
    }

    struct Slide: Equatable, Identifiable {
        let number: Int
        let title: String?
        let lines: [Line]
        let notes: String?

        var id: Int { number }
    }

    let slides: [Slide]

    static let maxSlides = 5_000
    private static let maxPartBytes = 16 * 1024 * 1024
    private static let relationshipsNamespace = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    /// Placeholders that repeat on every slide and say nothing about it.
    private static let boilerplate: Set<String> = ["sldNum", "dt", "ftr", "hdr", "sldImg"]

    static func parse(_ archive: ZipArchive) throws -> PowerPointDeck {
        var slides: [Slide] = []
        for (offset, path) in try slidePaths(in: archive).prefix(maxSlides).enumerated() {
            let doc = try xml(archive.read(path, maxBytes: maxPartBytes))
            let shapes = shapes(in: doc)
            let title = shapes.first(where: \.isTitle)?.lines.map(\.text).joined(separator: " ")
            let body = shapes.filter { !$0.isTitle }.flatMap(\.lines)
            slides.append(Slide(
                number: offset + 1,
                title: title.flatMap { $0.isEmpty ? nil : $0 },
                lines: Array(body.prefix(2_000)),
                notes: notes(for: path, in: archive)
            ))
        }
        guard !slides.isEmpty else { throw PowerPointError.noSlides }
        return PowerPointDeck(slides: slides)
    }

    // MARK: Order

    /// The slide parts, in the order the presentation lists them. (Slides
    /// that were reordered keep their old file names, so the names alone
    /// can't be trusted.)
    private static func slidePaths(in archive: ZipArchive) throws -> [String] {
        if let ordered = try? orderedSlidePaths(in: archive), !ordered.isEmpty { return ordered }
        // Fallback: by the number in the file name.
        let fallback = archive.entries.map(\.path)
            .filter { $0.range(of: #"^ppt/slides/slide\d+\.xml$"#, options: .regularExpression) != nil }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return fallback
    }

    private static func orderedSlidePaths(in archive: ZipArchive) throws -> [String] {
        let presentation = try xml(archive.read("ppt/presentation.xml", maxBytes: maxPartBytes))
        let relationships = try xml(archive.read("ppt/_rels/presentation.xml.rels", maxBytes: maxPartBytes))
        var targets: [String: String] = [:]
        for case let rel as XMLElement in try relationships.nodes(forXPath: "//*[local-name()='Relationship']") {
            guard let id = rel.attribute(forName: "Id")?.stringValue, let target = rel.attribute(forName: "Target")?.stringValue else { continue }
            targets[id] = ZipPaths.resolve(from: "ppt/presentation.xml", relative: target)
        }
        var paths: [String] = []
        for case let slide as XMLElement in try presentation.nodes(forXPath: "//*[local-name()='sldIdLst']/*[local-name()='sldId']") {
            guard let id = slide.attribute(forLocalName: "id", uri: relationshipsNamespace)?.stringValue,
                  let path = targets[id], archive.contains(path) else { continue }
            paths.append(path)
        }
        return paths
    }

    // MARK: Notes

    private static func notes(for slidePath: String, in archive: ZipArchive) -> String? {
        let directory = (slidePath as NSString).deletingLastPathComponent
        let name = (slidePath as NSString).lastPathComponent
        let relsPath = "\(directory)/_rels/\(name).rels"
        guard let relsData = try? archive.read(relsPath, maxBytes: maxPartBytes), let rels = try? xml(relsData),
              let relationships = try? rels.nodes(forXPath: "//*[local-name()='Relationship']")
        else { return nil }
        for case let rel as XMLElement in relationships {
            guard rel.attribute(forName: "Type")?.stringValue?.hasSuffix("/notesSlide") == true,
                  let target = rel.attribute(forName: "Target")?.stringValue else { continue }
            let notesPath = ZipPaths.resolve(from: slidePath, relative: target)
            guard let data = try? archive.read(notesPath, maxBytes: maxPartBytes), let doc = try? xml(data) else { return nil }
            let text = shapes(in: doc).filter { !$0.isTitle }.flatMap(\.lines).map(\.text).joined(separator: "\n")
            return text.isEmpty ? nil : text
        }
        return nil
    }

    // MARK: Shapes

    private struct Shape {
        let isTitle: Bool
        let lines: [Line]
    }

    private static func shapes(in doc: XMLDocument) -> [Shape] {
        guard let tree = (try? doc.nodes(forXPath: "//*[local-name()='spTree']"))?.first as? XMLElement else { return [] }
        var shapes: [Shape] = []
        collect(from: tree, into: &shapes)
        return shapes
    }

    private static func collect(from container: XMLElement, into shapes: inout [Shape]) {
        for child in elements(of: container) {
            switch child.localName {
            case "sp":
                if let shape = shape(from: child) { shapes.append(shape) }
            case "graphicFrame":
                let rows = descendants(of: child, named: "tr").map { row in
                    descendants(of: row, named: "tc").map { cell in
                        descendants(of: cell, named: "p").map(paragraphText).filter { !$0.isEmpty }.joined(separator: " ")
                    }.joined(separator: " | ")
                }.filter { !$0.replacingOccurrences(of: "|", with: "").trimmingCharacters(in: .whitespaces).isEmpty }
                if !rows.isEmpty { shapes.append(Shape(isTitle: false, lines: rows.map { Line(text: $0, level: 0, isBullet: false) })) }
            case "grpSp":
                collect(from: child, into: &shapes)
            default:
                break
            }
        }
    }

    private static func shape(from sp: XMLElement) -> Shape? {
        let placeholder = descendants(of: sp, named: "ph").first
        let kind = placeholder?.attribute(forName: "type")?.stringValue
        if let kind, boilerplate.contains(kind) { return nil }
        guard let body = elements(of: sp).first(where: { $0.localName == "txBody" }) else { return nil }

        let isTitle = kind == "title" || kind == "ctrTitle"
        // Body placeholders are bulleted unless a paragraph says otherwise.
        let bulletsByDefault = placeholder != nil && !isTitle && kind != "subTitle"
        var lines: [Line] = []
        for paragraph in elements(of: body).filter({ $0.localName == "p" }) {
            let text = paragraphText(paragraph)
            guard !text.isEmpty else { continue }
            let properties = elements(of: paragraph).first { $0.localName == "pPr" }
            let level = min(max(Int(properties?.attribute(forName: "lvl")?.stringValue ?? "") ?? 0, 0), 8)
            let markers = Set((properties.map { elements(of: $0) } ?? []).compactMap(\.localName))
            let isBullet = markers.contains("buNone") ? false : (markers.contains("buChar") || markers.contains("buAutoNum") || bulletsByDefault)
            lines.append(Line(text: text, level: level, isBullet: isBullet && !isTitle))
        }
        return lines.isEmpty ? nil : Shape(isTitle: isTitle, lines: lines)
    }

    /// The text of one `a:p`: runs joined, line breaks kept.
    private static func paragraphText(_ paragraph: XMLElement) -> String {
        var text = ""
        for child in elements(of: paragraph) {
            switch child.localName {
            case "r", "fld": text += elements(of: child).first { $0.localName == "t" }?.stringValue ?? ""
            case "br": text += "\n"
            default: break
            }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: XML helpers

    private static func elements(of element: XMLElement) -> [XMLElement] {
        (element.children ?? []).compactMap { $0 as? XMLElement }
    }

    /// Every element called `name` below `element`, in document order (not looking inside a match).
    private static func descendants(of element: XMLElement, named name: String) -> [XMLElement] {
        elements(of: element).flatMap { child in
            child.localName == name ? [child] : descendants(of: child, named: name)
        }
    }

    private static func xml(_ data: Data) throws -> XMLDocument {
        try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever])
    }
}

// MARK: - The reader

struct PowerPointReaderView: View {
    let url: URL
    let style: FilesStyle
    @State private var state = LoadState.loading

    private enum LoadState {
        case loading
        case loaded(PowerPointDeck)
        case failed
    }

    var body: some View {
        switch state {
        case .loading:
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(style.list)
                .task { await load() }
        case .failed:
            ReaderMessage(
                title: "This presentation can't be shown here",
                detail: "It may be damaged or use features the reader doesn't support. You can still open it in Keynote or PowerPoint.",
                url: url, style: style
            )
        case .loaded(let deck):
            VStack(spacing: 0) {
                ReaderToolbar(style: style) {
                    Text(deck.slides.count == 1 ? "1 slide" : "\(deck.slides.count) slides")
                        .font(.system(size: 11)).foregroundColor(style.dim)
                    Spacer()
                    Button("Open in Default App") { NSWorkspace.shared.open(url) }.controlSize(.small)
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(deck.slides) { SlideCard(slide: $0, style: style) }
                        Text("Showing each slide's text and notes. Open the file in Keynote or PowerPoint to see layouts, images and animations.")
                            .font(.system(size: 11)).foregroundColor(style.dim)
                            .padding(.top, 4)
                    }
                    .textSelection(.enabled)
                    .padding(16)
                    .frame(maxWidth: 760, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
                .background(style.list)
            }
        }
    }

    private func load() async {
        let url = self.url
        let deck = await Task.detached { () -> PowerPointDeck? in
            guard let archive = try? ZipArchive(url: url) else { return nil }
            return try? PowerPointDeck.parse(archive)
        }.value
        state = deck.map(LoadState.loaded) ?? .failed
    }
}

private struct SlideCard: View {
    let slide: PowerPointDeck.Slide
    let style: FilesStyle

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("SLIDE \(slide.number)")
                .font(.system(size: 10, weight: .semibold)).tracking(0.6).foregroundColor(style.dim)
            if let title = slide.title {
                Text(title).font(.system(size: 17, weight: .semibold)).foregroundColor(style.text)
            }
            if slide.title == nil && slide.lines.isEmpty {
                Text("No text on this slide").font(.system(size: 12).italic()).foregroundColor(style.dim)
            }
            ForEach(Array(slide.lines.enumerated()), id: \.offset) { _, line in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if line.isBullet { Text("•").foregroundColor(style.dim) }
                    Text(line.text).foregroundColor(style.text)
                }
                .font(.system(size: 13))
                .padding(.leading, CGFloat(line.level) * 18)
            }
            if let notes = slide.notes {
                VStack(alignment: .leading, spacing: 3) {
                    Text("NOTES").font(.system(size: 10, weight: .semibold)).tracking(0.6).foregroundColor(style.dim)
                    Text(notes).font(.system(size: 12)).foregroundColor(style.dim)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(style.chrome)
                .cornerRadius(4)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(style.stripe)
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(style.hairline, lineWidth: 1))
        .cornerRadius(6)
    }
}
