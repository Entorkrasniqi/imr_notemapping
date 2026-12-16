import Foundation

/// What a board file is, which decides how it's read. A link has no stored
/// file, so it isn't a format.
enum FileFormat: String, CaseIterable {
    case pdf, image, text, markdown, word, powerpoint, epub

    init?(mimeType: String?) {
        switch mimeType {
        case "application/pdf": self = .pdf
        case "image/png", "image/jpeg", "image/webp", "image/gif": self = .image
        case "text/plain": self = .text
        case "text/markdown": self = .markdown
        case Self.docxMime: self = .word
        case Self.pptxMime: self = .powerpoint
        case "application/epub+zip": self = .epub
        default: return nil
        }
    }

    static let docxMime = "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
    static let pptxMime = "application/vnd.openxmlformats-officedocument.presentationml.presentation"

    /// "Item Type" in the sidebar's info section.
    var label: String {
        switch self {
        case .pdf: return "PDF Document"
        case .image: return "Image"
        case .text: return "Text File"
        case .markdown: return "Markdown Document"
        case .word: return "Word Document"
        case .powerpoint: return "PowerPoint Presentation"
        case .epub: return "EPUB Book"
        }
    }

    var systemImage: String {
        switch self {
        case .pdf: return "doc.richtext"
        case .image: return "photo"
        case .text: return "doc.plaintext"
        case .markdown: return "doc.text"
        case .word: return "doc.text.fill"
        case .powerpoint: return "play.rectangle"
        case .epub: return "book.closed"
        }
    }
}

/// A file that passed `FileIdentifier` and can be added to a board.
struct IdentifiedFile: Equatable {
    let format: FileFormat
    let mimeType: String
    let fileExtension: String
}

/// Why a file was turned away before anything was copied. The messages are
/// shown to the user as they are.
enum FileRejection: LocalizedError, Equatable {
    case unsupported(String)
    case legacyOffice(String)
    case empty(String)
    case tooLarge(String)
    case unreadable(String)

    var errorDescription: String? {
        switch self {
        case .unsupported(let name):
            return "“\(name)” isn't a supported file. Add a PDF, an image, a text or Markdown file, a Word (.docx) or PowerPoint (.pptx) file, or an EPUB."
        case .legacyOffice(let name):
            return "“\(name)” is an old-format Office file (.doc/.ppt). Save it as .docx or .pptx first."
        case .empty(let name):
            return "“\(name)” is empty."
        case .tooLarge(let name):
            return "“\(name)” is over \(FileIdentifier.formatSize(FileIdentifier.maxBytes))."
        case .unreadable(let name):
            return "“\(name)” couldn't be read."
        }
    }
}

/// Works out what a file really is from its *contents*, not its name: a
/// PDF is whatever starts with `%PDF-`, however it was named. Names only
/// break ties where contents can't (text has no signature; Word, PowerPoint
/// and EPUB are all zip files).
enum FileIdentifier {
    /// A sanity cap, so dragging in a disk image by mistake doesn't fill the
    /// disk. Real papers and books are far smaller.
    static let maxBytes = 512 * 1024 * 1024
    private static let sampleBytes = 64 * 1024

    static func identify(url: URL) throws -> IdentifiedFile {
        let name = url.lastPathComponent
        let size: Int
        let sample: Data
        do {
            size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            sample = try handle.read(upToCount: sampleBytes) ?? Data()
        } catch {
            throw FileRejection.unreadable(name)
        }
        if size == 0 { throw FileRejection.empty(name) }
        if size > maxBytes { throw FileRejection.tooLarge(name) }

        let bytes = [UInt8](sample)
        let ext = url.pathExtension.lowercased()

        if startsLikePDF(bytes) { return IdentifiedFile(format: .pdf, mimeType: "application/pdf", fileExtension: "pdf") }
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) {
            return IdentifiedFile(format: .image, mimeType: "image/png", fileExtension: "png")
        }
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) {
            return IdentifiedFile(format: .image, mimeType: "image/jpeg", fileExtension: "jpg")
        }
        if bytes.starts(with: Array("GIF87a".utf8)) || bytes.starts(with: Array("GIF89a".utf8)) {
            return IdentifiedFile(format: .image, mimeType: "image/gif", fileExtension: "gif")
        }
        if bytes.count >= 12, bytes.starts(with: Array("RIFF".utf8)), Array(bytes[8..<12]) == Array("WEBP".utf8) {
            return IdentifiedFile(format: .image, mimeType: "image/webp", fileExtension: "webp")
        }

        // The old binary Word/PowerPoint format (an OLE "compound file").
        if bytes.starts(with: [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]), ["doc", "ppt"].contains(ext) {
            throw FileRejection.legacyOffice(name)
        }

        if bytes.starts(with: [0x50, 0x4B, 0x03, 0x04]) {
            return try identifyZip(url: url, extension: ext, name: name)
        }

        if ["txt", "text", "md", "markdown"].contains(ext), looksLikeText(sample, truncated: size > sampleBytes) {
            let isMarkdown = ext == "md" || ext == "markdown"
            return IdentifiedFile(
                format: isMarkdown ? .markdown : .text,
                mimeType: isMarkdown ? "text/markdown" : "text/plain",
                fileExtension: isMarkdown ? "md" : "txt"
            )
        }
        throw FileRejection.unsupported(name)
    }

    /// A zip is Word, PowerPoint or an EPUB by its extension — and by what's
    /// inside, so a renamed archive can't pass as a document.
    private static func identifyZip(url: URL, extension ext: String, name: String) throws -> IdentifiedFile {
        let required: (FileFormat, String, String, String)
        switch ext {
        case "docx": required = (.word, FileFormat.docxMime, "docx", "word/document.xml")
        case "pptx": required = (.powerpoint, FileFormat.pptxMime, "pptx", "ppt/presentation.xml")
        case "epub": required = (.epub, "application/epub+zip", "epub", "META-INF/container.xml")
        default: throw FileRejection.unsupported(name)
        }
        guard let archive = try? ZipArchive(url: url), archive.contains(required.3) else {
            throw FileRejection.unsupported(name)
        }
        return IdentifiedFile(format: required.0, mimeType: required.1, fileExtension: required.2)
    }

    /// Some PDFs carry a few bytes of junk before `%PDF-` (the spec allows
    /// up to 1024); readers look in the first kilobyte, so do the same.
    static func startsLikePDF(_ bytes: [UInt8]) -> Bool {
        let signature = Array("%PDF-".utf8)
        let window = Array(bytes.prefix(1024))
        guard window.count >= signature.count else { return false }
        for start in 0...(window.count - signature.count) where Array(window[start..<(start + signature.count)]) == signature {
            return true
        }
        return false
    }

    /// No NUL bytes and valid UTF-8. When the sample is only the start of a
    /// bigger file, a character cut off at its end is fine.
    static func looksLikeText(_ sample: Data, truncated: Bool) -> Bool {
        if sample.contains(0) { return false }
        if String(data: sample, encoding: .utf8) != nil { return true }
        guard truncated else { return false }
        return (1...3).contains { cut in
            sample.count > cut && String(data: sample.dropLast(cut), encoding: .utf8) != nil
        }
    }

    // MARK: - Names and sizes

    /// `Attention Is All You Need.pdf` → `Attention Is All You Need`.
    static func title(fromFileName fileName: String) -> String {
        let trimmed = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        let stem = trimmed.range(of: #"\.(pdf|png|jpe?g|webp|gif|txt|text|md|markdown|docx|pptx|epub)$"#,
                                 options: [.regularExpression, .caseInsensitive])
            .map { String(trimmed[..<$0.lowerBound]) } ?? trimmed
        let cleaned = stem.trimmingCharacters(in: .whitespacesAndNewlines)
        return String((cleaned.isEmpty ? "Untitled" : cleaned).prefix(200))
    }

    static func formatSize(_ bytes: Int) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        if bytes < 1024 * 1024 { return "\(Int((Double(bytes) / 1024).rounded())) KB" }
        let megabytes = Double(bytes) / (1024 * 1024)
        return megabytes < 10 ? String(format: "%.1f MB", megabytes) : "\(Int(megabytes.rounded())) MB"
    }

    // MARK: - Links

    /// Turns what someone typed into a link address, or `nil` if it isn't
    /// one worth keeping: only http(s), no `user:password@` (a common
    /// phishing shape), a real host. A bare `example.com/page` gets `https://`.
    static func normalizedLink(_ input: String) -> URL? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
        let hasScheme = trimmed.range(of: "^[a-zA-Z][a-zA-Z0-9+.-]*:", options: .regularExpression) != nil
            && trimmed.range(of: #"^[^/]*:\d+(/|$)"#, options: .regularExpression) == nil
        guard var components = URLComponents(string: hasScheme ? trimmed : "https://" + trimmed),
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              components.user == nil, components.password == nil,
              let host = components.host, host.contains(".") || host == "localhost"
        else { return nil }
        components.scheme = scheme // stored in one canonical form
        guard let url = components.url, url.absoluteString.count <= 2000 else { return nil }
        return url
    }

    /// A readable default title for a link: its host, without a leading `www.`.
    static func title(forLink url: URL) -> String {
        let host = (url.host ?? "Link").replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression)
        return String(host.prefix(200))
    }
}
