import Foundation
import Compression

enum ZipError: LocalizedError {
    case notAZip
    case unsupported(String)
    case corrupt(String)
    case missing(String)
    case tooLarge(String)

    var errorDescription: String? {
        switch self {
        case .notAZip: return "This isn't a valid zip-based file."
        case .unsupported(let why): return "Unsupported zip feature: \(why)."
        case .corrupt(let path): return "“\(path)” is damaged."
        case .missing(let path): return "“\(path)” is missing from the file."
        case .tooLarge(let path): return "“\(path)” is too large to open."
        }
    }
}

/// A small, read-only zip reader — Word, PowerPoint and EPUB files are all
/// zips, and Foundation can't open one. Handles the two methods those files
/// use (stored and deflate); refuses encryption and zip64.
///
/// The file is memory-mapped, so opening a big book reads only the entries
/// asked for. Entry sizes are checked before anything is allocated, so a
/// zip bomb is refused rather than inflated.
struct ZipArchive {
    struct Entry {
        let path: String
        let method: Int
        let compressedSize: Int
        let uncompressedSize: Int
        let localHeaderOffset: Int

        var isDirectory: Bool { path.hasSuffix("/") }
    }

    private let data: Data
    let entries: [Entry]
    private let index: [String: Entry]

    init(url: URL) throws {
        try self.init(data: try Data(contentsOf: url, options: .mappedIfSafe))
    }

    init(data: Data) throws {
        self.data = data
        guard data.count >= 22 else { throw ZipError.notAZip }

        // The end-of-central-directory record is within the last 64 KB + 22.
        let searchStart = max(0, data.count - 22 - 65_535)
        var eocd: Int?
        var position = data.count - 22
        while position >= searchStart {
            if Self.u32(data, position) == 0x0605_4B50 { eocd = position; break }
            position -= 1
        }
        guard let eocd else { throw ZipError.notAZip }

        let count = Self.u16(data, eocd + 10)
        let directorySize = Self.u32(data, eocd + 12)
        let directoryOffset = Self.u32(data, eocd + 16)
        if count == 0xFFFF || directorySize == 0xFFFF_FFFF || directoryOffset == 0xFFFF_FFFF {
            throw ZipError.unsupported("zip64")
        }
        guard directoryOffset + directorySize <= data.count else { throw ZipError.notAZip }

        var entries: [Entry] = []
        var cursor = directoryOffset
        for _ in 0..<count {
            guard cursor + 46 <= data.count, Self.u32(data, cursor) == 0x0201_4B50 else { throw ZipError.notAZip }
            let flags = Self.u16(data, cursor + 8)
            let method = Self.u16(data, cursor + 10)
            let compressed = Self.u32(data, cursor + 20)
            let uncompressed = Self.u32(data, cursor + 24)
            let nameLength = Self.u16(data, cursor + 28)
            let extraLength = Self.u16(data, cursor + 30)
            let commentLength = Self.u16(data, cursor + 32)
            let localOffset = Self.u32(data, cursor + 42)
            guard cursor + 46 + nameLength <= data.count else { throw ZipError.notAZip }
            if flags & 1 != 0 { throw ZipError.unsupported("encryption") }
            let nameBytes = data[(data.startIndex + cursor + 46)..<(data.startIndex + cursor + 46 + nameLength)]
            let path = String(decoding: nameBytes, as: UTF8.self)
            entries.append(Entry(path: path, method: method, compressedSize: compressed,
                                 uncompressedSize: uncompressed, localHeaderOffset: localOffset))
            cursor += 46 + nameLength + extraLength + commentLength
        }
        self.entries = entries
        index = Dictionary(entries.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
    }

    func contains(_ path: String) -> Bool { index[path] != nil }

    /// The bytes of one entry. `maxBytes` bounds what it may inflate to.
    func read(_ path: String, maxBytes: Int = 64 * 1024 * 1024) throws -> Data {
        guard let entry = index[path] else { throw ZipError.missing(path) }
        return try read(entry, maxBytes: maxBytes)
    }

    func read(_ entry: Entry, maxBytes: Int = 64 * 1024 * 1024) throws -> Data {
        guard entry.uncompressedSize <= maxBytes else { throw ZipError.tooLarge(entry.path) }
        let local = entry.localHeaderOffset
        guard local + 30 <= data.count, Self.u32(data, local) == 0x0403_4B50 else { throw ZipError.corrupt(entry.path) }
        let start = local + 30 + Self.u16(data, local + 26) + Self.u16(data, local + 28)
        guard start + entry.compressedSize <= data.count else { throw ZipError.corrupt(entry.path) }
        let compressed = data[(data.startIndex + start)..<(data.startIndex + start + entry.compressedSize)]

        switch entry.method {
        case 0:
            guard entry.compressedSize == entry.uncompressedSize else { throw ZipError.corrupt(entry.path) }
            return Data(compressed)
        case 8:
            if entry.uncompressedSize == 0 { return Data() }
            var output = Data(count: entry.uncompressedSize)
            let written = output.withUnsafeMutableBytes { destination -> Int in
                compressed.withUnsafeBytes { source -> Int in
                    guard let destinationBase = destination.bindMemory(to: UInt8.self).baseAddress,
                          let sourceBase = source.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                    // Apple's COMPRESSION_ZLIB is a raw deflate stream — what zip stores.
                    return compression_decode_buffer(destinationBase, destination.count, sourceBase, source.count, nil, COMPRESSION_ZLIB)
                }
            }
            guard written == entry.uncompressedSize else { throw ZipError.corrupt(entry.path) }
            return output
        default:
            throw ZipError.unsupported("compression method \(entry.method)")
        }
    }

    /// Unpacks everything under `directory`, refusing any entry that would
    /// land outside it (`../`, absolute paths, backslashes — "zip slip") and
    /// capping the total so a bomb can't fill the disk.
    func extract(to directory: URL, maxTotalBytes: Int = 512 * 1024 * 1024, maxEntries: Int = 20_000) throws {
        guard entries.count <= maxEntries else { throw ZipError.tooLarge("archive") }
        let fileManager = FileManager.default
        let root = directory.standardizedFileURL
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        var total = 0
        for entry in entries {
            guard let relative = Self.safeRelativePath(entry.path) else { continue }
            let destination = root.appendingPathComponent(relative).standardizedFileURL
            guard destination.path.hasPrefix(root.path + "/") else { continue }
            if entry.isDirectory {
                try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
                continue
            }
            total += entry.uncompressedSize
            guard total <= maxTotalBytes else { throw ZipError.tooLarge("archive") }
            try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try read(entry).write(to: destination, options: .atomic)
        }
    }

    /// `nil` for a path that isn't a plain relative path inside the archive.
    static func safeRelativePath(_ path: String) -> String? {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\"), !path.contains("\0") else { return nil }
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        guard !parts.isEmpty, !parts.contains("..") else { return nil }
        return parts.joined(separator: "/")
    }

    // MARK: - Little-endian reads

    private static func u16(_ data: Data, _ offset: Int) -> Int {
        let base = data.startIndex + offset
        return Int(data[base]) | Int(data[base + 1]) << 8
    }

    private static func u32(_ data: Data, _ offset: Int) -> Int {
        let base = data.startIndex + offset
        return Int(data[base]) | Int(data[base + 1]) << 8 | Int(data[base + 2]) << 16 | Int(data[base + 3]) << 24
    }
}
