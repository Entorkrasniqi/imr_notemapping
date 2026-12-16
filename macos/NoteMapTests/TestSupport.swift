import XCTest
import SwiftUI
import AppKit
import Compression
import Vision
import WebKit
@testable import NoteMap

/// Fixture files (real documents written by real tools — see
/// `scripts/make-test-fixtures.py`).
func fixtureURL(_ name: String, file: StaticString = #filePath) throws -> URL {
    let ext = (name as NSString).pathExtension
    let stem = (name as NSString).deletingPathExtension
    let bundle = Bundle(for: LibraryStoreTests.self)
    guard let url = bundle.url(forResource: stem, withExtension: ext) ?? bundle.url(forResource: stem, withExtension: ext, subdirectory: "Fixtures") else {
        throw XCTSkip("Fixture \(name) isn't in the test bundle")
    }
    return url
}

func makeTemporaryDirectory(_ label: String) -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(label)-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

// MARK: - Building files

enum TestFiles {
    /// A PDF with real, selectable text, one page per string.
    static func pdf(pages: [String]) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let consumer = CGDataConsumer(data: data)!
        let context = CGContext(consumer: consumer, mediaBox: &box, nil)!
        for text in pages {
            context.beginPDFPage(nil)
            let attributed = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 28)])
            context.textPosition = CGPoint(x: 72, y: 680)
            CTLineDraw(CTLineCreateWithAttributedString(attributed), context)
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    static func png(width: Int = 40, height: Int = 24, color: NSColor = .systemBlue) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        color.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])!
    }

    @discardableResult
    static func write(_ data: Data, named name: String, in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }
}

// MARK: - A zip writer, for hostile and edge-case archives

enum TestZip {
    struct Entry {
        let name: String
        let data: Data
        var deflate = false
    }

    static func make(_ entries: [Entry]) -> Data {
        var out = Data()
        var central = Data()
        for entry in entries {
            let name = Data(entry.name.utf8)
            let stored = entry.deflate ? deflate(entry.data) : entry.data
            let method = entry.deflate ? 8 : 0
            let offset = out.count
            out += le32(0x0403_4B50) + le16(20) + le16(0) + le16(method) + le16(0) + le16(0)
            out += le32(crc32(entry.data)) + le32(stored.count) + le32(entry.data.count) + le16(name.count) + le16(0) + name + stored

            central += le32(0x0201_4B50) + le16(20) + le16(20) + le16(0) + le16(method) + le16(0) + le16(0)
            central += le32(crc32(entry.data)) + le32(stored.count) + le32(entry.data.count) + le16(name.count)
            central += le16(0) + le16(0) + le16(0) + le16(0) + le32(0) + le32(offset) + name
        }
        let directoryOffset = out.count
        out += central
        out += le32(0x0605_4B50) + le16(0) + le16(0) + le16(entries.count) + le16(entries.count)
        out += le32(central.count) + le32(directoryOffset) + le16(0)
        return out
    }

    static func deflate(_ data: Data) -> Data {
        var output = Data(count: data.count + 1024)
        let written = output.withUnsafeMutableBytes { destination in
            data.withUnsafeBytes { source in
                compression_encode_buffer(
                    destination.bindMemory(to: UInt8.self).baseAddress!, destination.count,
                    source.bindMemory(to: UInt8.self).baseAddress!, source.count, nil, COMPRESSION_ZLIB
                )
            }
        }
        return output.prefix(written)
    }

    private static func le16(_ value: Int) -> Data { Data([UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF)]) }
    private static func le32(_ value: Int) -> Data {
        Data([UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF), UInt8((value >> 16) & 0xFF), UInt8((value >> 24) & 0xFF)])
    }

    private static func crc32(_ data: Data) -> Int {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ (0xEDB8_8320 & (0 &- (crc & 1))) }
        }
        return Int(~crc)
    }
}

// MARK: - Offscreen rendering

/// Draws a SwiftUI view into a bitmap, without putting anything on screen,
/// and saves a PNG so the result can be looked at.
@MainActor
enum Snapshot {
    static var directory: URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ScriptumOS-snapshots", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// `settle` gives async content (PDF pages, loaded text) time to appear.
    static func render<V: View>(_ view: V, size: CGSize, name: String, theme: Theme = .light, settle: TimeInterval = 0.8) async -> NSBitmapImageRep {
        let host = NSHostingView(rootView: view.environment(\.colorScheme, theme == .light ? .light : .dark).frame(width: size.width, height: size.height))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = theme.appearance
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        // Suspend (not just spin the run loop) so the views' own async loads get the main actor.
        await wait(upTo: settle)
        host.layoutSubtreeIfNeeded()
        let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: rep)
        save(rep, name: name)
        window.close()
        return rep
    }

    /// A window kept open so web views and the like can be inspected too.
    @MainActor
    struct Presented {
        let host: NSView
        let window: NSWindow

        func capture() -> NSBitmapImageRep {
            host.layoutSubtreeIfNeeded()
            let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: rep)
            return rep
        }

        /// What the window server actually composited for this window (own window only,
        /// so no screen-recording permission is involved). This sees content that
        /// `cacheDisplay` can't: tiled and out-of-process layers such as PDFKit's pages.
        func captureComposited() -> NSBitmapImageRep? {
            typealias Fn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
            guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
            let create = unsafeBitCast(symbol, to: Fn.self)
            // includingWindow (8), bounds ignoring framing (1) + nominal resolution (16)
            guard let image = create(.null, 8, UInt32(window.windowNumber), 1 | 16)?.takeRetainedValue() else { return nil }
            return NSBitmapImageRep(cgImage: image)
        }

        /// Captures again and again until the window shows `expecting` (read back with OCR),
        /// or `timeout` passes — a loaded machine can take a while to draw a window, and a
        /// fixed wait is either too short or wastes time. Returns the last capture either way.
        func captureComposited(expecting phrases: [String], timeout: TimeInterval = 40) async -> NSBitmapImageRep? {
            var last: NSBitmapImageRep?
            let deadline = Date().addingTimeInterval(timeout)
            repeat {
                await Snapshot.wait(upTo: 0.5)
                guard let rep = captureComposited() else { continue }
                last = rep
                guard Snapshot.distinctColors(in: rep, step: 4) > 6 else { continue }
                let text = Snapshot.recognizedText(in: rep)
                if phrases.allSatisfy({ text.localizedCaseInsensitiveContains($0) }) { return rep }
            } while Date() < deadline
            return last
        }

        func close() { window.close() }
    }

    /// `visible` orders the window in, far off-screen, so views that only draw
    /// for a visible window (PDFKit) do — without anything appearing on screen.
    static func present<V: View>(_ view: V, size: CGSize, theme: Theme = .light, visible: Bool = false) -> Presented {
        let host = NSHostingView(rootView: view.environment(\.colorScheme, theme == .light ? .light : .dark).frame(width: size.width, height: size.height))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = theme.appearance
        window.contentView = host
        if visible {
            window.ignoresMouseEvents = true
            window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
            window.orderFrontRegardless()
        }
        host.layoutSubtreeIfNeeded()
        return Presented(host: host, window: window)
    }

    /// Lets the run loop turn until `done()` or the time runs out.
    static func wait(upTo seconds: TimeInterval, until done: () -> Bool = { false }) async {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline, !done() {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    static func allSubviews(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap { allSubviews(of: $0) }
    }

    static func webSnapshot(_ web: WKWebView) async -> NSBitmapImageRep? {
        await withCheckedContinuation { continuation in
            web.takeSnapshot(with: nil) { image, _ in
                guard let tiff = image?.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else {
                    return continuation.resume(returning: nil)
                }
                continuation.resume(returning: rep)
            }
        }
    }

    /// The text a person would read in the image (on-device OCR), as one line
    /// with single spaces. Vision decides for itself where a piece of text
    /// ends — on a 1x display (a CI runner) it returns "SECOND" and "FILE"
    /// separately — so its line breaks say nothing about layout. Keeping them
    /// would also let an "is not visible" check pass for text that is there.
    static func recognizedText(in rep: NSBitmapImageRep) -> String {
        guard let cgImage = rep.cgImage else { return "" }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try? VNImageRequestHandler(cgImage: cgImage).perform([request])
        let pieces = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        return pieces.joined(separator: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func save(_ rep: NSBitmapImageRep, name: String) {
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: directory.appendingPathComponent("\(name).png"))
        }
    }

    /// How many different colors a sample of the image contains — a blank or
    /// uniformly grey render has one or two.
    static func distinctColors(in rep: NSBitmapImageRep, step: Int = 3) -> Int {
        var seen = Set<UInt32>()
        var y = 0
        while y < rep.pixelsHigh {
            var x = 0
            while x < rep.pixelsWide {
                if let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) {
                    let value = UInt32(color.redComponent * 255) << 16 | UInt32(color.greenComponent * 255) << 8 | UInt32(color.blueComponent * 255)
                    seen.insert(value)
                }
                x += step
            }
            y += step
        }
        return seen.count
    }

    /// True if any sampled pixel is close to `color`.
    static func contains(_ color: NSColor, in rep: NSBitmapImageRep, tolerance: CGFloat = 0.08) -> Bool {
        guard let target = color.usingColorSpace(.sRGB) else { return false }
        for y in stride(from: 0, to: rep.pixelsHigh, by: 2) {
            for x in stride(from: 0, to: rep.pixelsWide, by: 2) {
                guard let pixel = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if abs(pixel.redComponent - target.redComponent) < tolerance,
                   abs(pixel.greenComponent - target.greenComponent) < tolerance,
                   abs(pixel.blueComponent - target.blueComponent) < tolerance { return true }
            }
        }
        return false
    }
}
