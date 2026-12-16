import Foundation

enum EpubError: LocalizedError {
    case noPackage
    case noChapters

    var errorDescription: String? {
        switch self {
        case .noPackage: return "This EPUB has no readable package file."
        case .noChapters: return "This EPUB has no chapters to show."
        }
    }
}

/// Paths inside a zip-based book. Pure string work.
enum ZipPaths {
    /// Resolves `relative` — as written in a file at `fromPath` (a manifest
    /// `href`, a link in a chapter) — to a path from the zip's root. Handles
    /// `..`, a leading `/`, percent-encoding, and drops any `#fragment` or
    /// `?query`.
    static func resolve(from fromPath: String, relative: String) -> String {
        let withoutSuffix = relative.split(separator: "#", omittingEmptySubsequences: false).first.map(String.init) ?? relative
        let withoutQuery = withoutSuffix.split(separator: "?", omittingEmptySubsequences: false).first.map(String.init) ?? withoutSuffix
        let decoded = withoutQuery.removingPercentEncoding ?? withoutQuery
        var segments: [Substring] = decoded.hasPrefix("/")
            ? []
            : Array(fromPath.split(separator: "/", omittingEmptySubsequences: true).dropLast())
        for part in decoded.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." { _ = segments.popLast() } else { segments.append(part) }
        }
        return segments.joined(separator: "/")
    }

    /// `https:`, `mailto:`, `data:` — anything with a scheme, so not a path inside the book.
    static func isExternal(_ href: String) -> Bool {
        href.trimmingCharacters(in: .whitespaces).range(of: "^[a-zA-Z][a-zA-Z0-9+.-]*:", options: .regularExpression) != nil
    }
}

/// The reading order and titles of an EPUB.
struct EpubBook: Equatable {
    struct Chapter: Equatable {
        let title: String
        /// Path inside the zip.
        let path: String
    }

    let title: String?
    let chapters: [Chapter]

    static func parse(_ archive: ZipArchive) throws -> EpubBook {
        // META-INF/container.xml points at the package (.opf) file.
        let container = try xml(archive.read("META-INF/container.xml"))
        guard let rootElement = try container.nodes(forXPath: "//*[local-name()='rootfile']").first as? XMLElement,
              let rootPath = rootElement.attribute(forName: "full-path")?.stringValue, !rootPath.isEmpty
        else { throw EpubError.noPackage }
        let opfPath = ZipPaths.resolve(from: "", relative: rootPath)
        guard archive.contains(opfPath) else { throw EpubError.noPackage }
        let opf = try xml(archive.read(opfPath))

        struct Item { let path: String; let type: String; let properties: String }
        var manifest: [String: Item] = [:]
        for case let item as XMLElement in try opf.nodes(forXPath: "//*[local-name()='manifest']/*[local-name()='item']") {
            guard let id = item.attribute(forName: "id")?.stringValue, let href = item.attribute(forName: "href")?.stringValue else { continue }
            manifest[id] = Item(
                path: ZipPaths.resolve(from: opfPath, relative: href),
                type: item.attribute(forName: "media-type")?.stringValue ?? "",
                properties: item.attribute(forName: "properties")?.stringValue ?? ""
            )
        }

        var spine: [Item] = []
        for case let ref as XMLElement in try opf.nodes(forXPath: "//*[local-name()='spine']/*[local-name()='itemref']") {
            guard ref.attribute(forName: "linear")?.stringValue != "no",
                  let id = ref.attribute(forName: "idref")?.stringValue, let item = manifest[id],
                  item.type == "application/xhtml+xml" || item.type == "text/html",
                  archive.contains(item.path)
            else { continue }
            spine.append(item)
        }
        guard !spine.isEmpty else { throw EpubError.noChapters }

        let titles = tableOfContents(archive: archive, manifest: manifest.values.map { ($0.path, $0.type, $0.properties) })
        let chapters = spine.enumerated().map { offset, item in
            Chapter(title: titles[item.path] ?? "Section \(offset + 1)", path: item.path)
        }
        let bookTitle = try opf.nodes(forXPath: "//*[local-name()='metadata']/*[local-name()='title']").first?.stringValue?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return EpubBook(title: bookTitle?.isEmpty == false ? bookTitle : nil, chapters: chapters)
    }

    /// Chapter titles by path, from the EPUB 3 navigation document or the
    /// older NCX. Missing or unreadable is fine — chapters just get numbers.
    private static func tableOfContents(archive: ZipArchive, manifest: [(path: String, type: String, properties: String)]) -> [String: String] {
        var titles: [String: String] = [:]
        if let nav = manifest.first(where: { $0.properties.split(separator: " ").contains("nav") }),
           let data = try? archive.read(nav.path), let doc = try? xml(data, tidy: true),
           let links = try? doc.nodes(forXPath: "//*[local-name()='nav']//*[local-name()='a']") {
            for case let link as XMLElement in links {
                guard let href = link.attribute(forName: "href")?.stringValue, !ZipPaths.isExternal(href) else { continue }
                let path = ZipPaths.resolve(from: nav.path, relative: href)
                let label = (link.stringValue ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
                if !label.isEmpty, titles[path] == nil { titles[path] = label }
            }
        }
        if titles.isEmpty, let ncx = manifest.first(where: { $0.type == "application/x-dtbncx+xml" }),
           let data = try? archive.read(ncx.path), let doc = try? xml(data),
           let points = try? doc.nodes(forXPath: "//*[local-name()='navPoint']") {
            for case let point as XMLElement in points {
                guard let label = (try? point.nodes(forXPath: "./*[local-name()='navLabel']/*[local-name()='text']"))?.first?.stringValue,
                      let src = (try? point.nodes(forXPath: "./*[local-name()='content']"))?.first.flatMap({ ($0 as? XMLElement)?.attribute(forName: "src")?.stringValue })
                else { continue }
                let path = ZipPaths.resolve(from: ncx.path, relative: src)
                let cleaned = label.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                if !cleaned.isEmpty, titles[path] == nil { titles[path] = cleaned }
            }
        }
        return titles
    }

    /// External entities are never loaded; `tidy` tolerates the HTML
    /// entities (`&nbsp;`) that strict XML rejects.
    private static func xml(_ data: Data, tidy: Bool = false) throws -> XMLDocument {
        var options: XMLNode.Options = [.nodeLoadExternalEntitiesNever]
        if tidy { options.insert(.documentTidyXML) }
        return try XMLDocument(data: data, options: options)
    }
}
