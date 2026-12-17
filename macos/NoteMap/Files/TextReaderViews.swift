import SwiftUI
import AppKit

// MARK: - Shared read-only text view

/// A text view that fills the width but keeps its text in a readable column.
final class ReaderTextView: NSTextView {
    /// The widest the text gets; the rest is margin. `nil` fills the pane.
    var columnWidth: CGFloat?
    private let minimumInset: CGFloat = 24

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        let horizontal = columnWidth.map { max(minimumInset, (newSize.width - $0) / 2) } ?? minimumInset
        if abs(textContainerInset.width - horizontal) > 0.5 {
            textContainerInset = NSSize(width: horizontal, height: 24)
        }
    }
}

/// A scroll view that keeps its text exactly as wide as the visible area.
/// (Autoresizing alone drifts: a text view that starts 400 wide inside a
/// scroll view that starts 0 wide ends up wider than the pane by the
/// difference, so lines run off the edge.)
final class ReaderScrollView: NSScrollView {
    override func layout() {
        super.layout()
        guard let document = documentView else { return }
        let width = contentSize.width
        if width > 0, abs(document.frame.width - width) > 0.5 {
            document.setFrameSize(NSSize(width: width, height: document.frame.height))
        }
        if contentView.bounds.origin.x != 0 {
            contentView.scroll(to: NSPoint(x: 0, y: contentView.bounds.origin.y))
            reflectScrolledClipView(contentView)
        }
    }
}

/// Read-only, selectable rich text — what text, Markdown and Word files are
/// shown in. Selecting and copying works as in any text view, so a quote
/// can be pasted straight into a note.
struct ReadOnlyTextView: NSViewRepresentable {
    let text: NSAttributedString
    let background: NSColor
    /// Word pages are a white sheet whatever the theme.
    var forceLightAppearance = false
    var columnWidth: CGFloat?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layoutManager.addTextContainer(container)

        let textView = ReaderTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 400), textContainer: container)
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.delegate = context.coordinator

        let scroll = ReaderScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.documentView = textView
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let textView = scroll.documentView as? ReaderTextView else { return }
        textView.columnWidth = columnWidth
        textView.backgroundColor = background
        textView.drawsBackground = true
        scroll.backgroundColor = background
        scroll.drawsBackground = true
        scroll.appearance = forceLightAppearance ? NSAppearance(named: .aqua) : nil
        if context.coordinator.shownText !== text {
            context.coordinator.shownText = text
            textView.textStorage?.setAttributedString(text)
            textView.scrollToBeginningOfDocument(nil)
        }
        textView.setFrameSize(textView.frame.size)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var shownText: NSAttributedString?

        /// Only web and mail links open (in the default app); anything else,
        /// like a `file:` link inside a document, is ignored.
        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:))
            if let url, MarkdownRenderer.isSafeLink(url) { NSWorkspace.shared.open(url) }
            return true
        }
    }
}

// MARK: - Text and Markdown

struct TextReaderView: View {
    let url: URL
    let isMarkdown: Bool
    let style: FilesStyle
    @State private var content: NSAttributedString?
    @State private var failed = false
    @State private var truncated = false

    /// Reading more than this into a text view would make it crawl.
    static let maxBytes = 8 * 1024 * 1024

    var body: some View {
        if failed {
            ReaderMessage(title: "This file can't be read", detail: "It may not be plain text.", url: url, style: style)
        } else if let content {
            VStack(spacing: 0) {
                if truncated {
                    Text("Showing the first \(FileIdentifier.formatSize(Self.maxBytes)) of this file.")
                        .font(.system(size: 11)).foregroundColor(style.warningText)
                        .padding(.horizontal, 10).frame(height: 22).frame(maxWidth: .infinity, alignment: .leading)
                        .background(style.warningBackground)
                }
                ReadOnlyTextView(text: content, background: NSColor(style.list), columnWidth: isMarkdown ? 760 : nil)
            }
        } else {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                .task(id: style.theme) { await load() }
        }
    }

    private func load() async {
        let url = self.url
        let loaded = await Task.detached { Self.readText(at: url) }.value
        guard let loaded else { failed = true; return }
        truncated = loaded.truncated
        let palette = MarkdownRenderer.Palette(
            text: NSColor(style.text), dim: NSColor(style.dim),
            codeBackground: NSColor(style.hairline).withAlphaComponent(0.55),
            link: NSColor(FilesStyle.selection)
        )
        content = isMarkdown
            ? MarkdownRenderer.render(loaded.text, palette: palette)
            : NSAttributedString(string: loaded.text, attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular),
                .foregroundColor: NSColor(style.text),
            ])
    }

    /// The file's text (UTF-8, falling back to Latin-1) and whether it was cut short.
    ///
    /// `nonisolated` on purpose: a `View` type is main-actor isolated, so
    /// without it the "detached" read in `load()` hops back to the main thread
    /// and a big file would freeze the window while it loads.
    nonisolated static func readText(at url: URL, maxBytes: Int = TextReaderView.maxBytes) -> (text: String, truncated: Bool)? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        let truncated = data.count > maxBytes
        let head = truncated ? data.prefix(maxBytes) : data
        if let text = String(data: head, encoding: .utf8) { return (text, truncated) }
        if truncated {
            // The cut may have split a multi-byte character.
            for cut in 1...3 {
                if let text = String(data: head.dropLast(cut), encoding: .utf8) { return (text, true) }
            }
        }
        return String(data: head, encoding: .isoLatin1).map { ($0, truncated) }
    }
}

// MARK: - Word

struct WordReaderView: View {
    let url: URL
    let style: FilesStyle
    @State private var content: NSAttributedString?
    @State private var failed = false

    var body: some View {
        if failed {
            ReaderMessage(
                title: "This document can't be shown here",
                detail: "It may be damaged or use features the reader doesn't support. You can still open it in Word or Pages.",
                url: url, style: style
            )
        } else if let content {
            // A document is a white page whatever the theme.
            ReadOnlyTextView(text: content, background: .white, forceLightAppearance: true, columnWidth: 760)
        } else {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity).task { await load() }
        }
    }

    private func load() async {
        let url = self.url
        let rendered = await Task.detached { () -> NSAttributedString? in
            do {
                return try DocxRenderer.render(try ZipArchive(url: url))
            } catch {
                NSLog("Failed to read Word file: \(error)")
                return nil
            }
        }.value
        if let rendered { content = rendered } else { failed = true }
    }
}
