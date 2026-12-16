import SwiftUI
import WebKit

/// Opens an EPUB: reads its structure, unpacks it once to a cache folder,
/// and tracks which chapter is showing.
@MainActor
final class EpubReaderModel: ObservableObject {
    enum State {
        case loading
        case ready(book: EpubBook, root: URL)
        case failed(String)
    }

    @Published private(set) var state = State.loading
    @Published private(set) var chapterIndex = 0
    /// Blocks every `http(s)` request a book makes, so opening one never
    /// contacts a server (a hostile book could otherwise track you).
    private(set) var blockRemoteRules: WKContentRuleList?

    private let fileID: String
    private let url: URL

    init(fileID: String, url: URL) {
        self.fileID = fileID
        self.url = url
    }

    func load() async {
        guard case .loading = state else { return }
        let fileID = self.fileID
        let url = self.url
        do {
            let prepared = try await Task.detached { try Self.prepare(fileID: fileID, url: url) }.value
            blockRemoteRules = await Self.compileBlockRemoteRules()
            state = .ready(book: prepared.book, root: prepared.root)
        } catch {
            NSLog("Failed to open EPUB: \(error)")
            state = .failed(error.localizedDescription)
        }
    }

    nonisolated private static func prepare(fileID: String, url: URL) throws -> (book: EpubBook, root: URL) {
        let archive = try ZipArchive(url: url)
        let book = try EpubBook.parse(archive)
        let root = cacheDirectory(forFileID: fileID)
        let marker = root.appendingPathComponent(".unpacked")
        let fileManager = FileManager.default
        if !fileManager.fileExists(atPath: marker.path) {
            // A previous attempt that was interrupted leaves a half-unpacked folder.
            try? fileManager.removeItem(at: root)
            try archive.extract(to: root)
            try Data().write(to: marker)
        }
        return (book, root)
    }

    private static func compileBlockRemoteRules() async -> WKContentRuleList? {
        let rules = #"[{"trigger":{"url-filter":"^(https?|wss?|ftp)://"},"action":{"type":"block"}}]"#
        return await withCheckedContinuation { continuation in
            WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "ScriptumOS.blockRemote", encodedContentRuleList: rules) { list, error in
                if let error { NSLog("Couldn't compile the EPUB block list: \(error)") }
                continuation.resume(returning: list)
            }
        }
    }

    // MARK: Navigation

    var book: EpubBook? {
        if case .ready(let book, _) = state { return book }
        return nil
    }

    func go(to index: Int) {
        guard let book, book.chapters.indices.contains(index) else { return }
        chapterIndex = index
    }

    func next() { go(to: chapterIndex + 1) }
    func previous() { go(to: chapterIndex - 1) }

    /// A link inside the book to a chapter file. Returns whether it was one.
    @discardableResult
    func go(toChapterAt fileURL: URL, root: URL) -> Bool {
        guard let book else { return false }
        let prefix = root.standardizedFileURL.path + "/"
        let path = fileURL.standardizedFileURL.path
        guard path.hasPrefix(prefix) else { return false }
        let relative = String(path.dropFirst(prefix.count))
        guard let index = book.chapters.firstIndex(where: { $0.path == relative }) else { return false }
        chapterIndex = index
        return true
    }

    // MARK: Cache

    nonisolated static func cacheDirectory(forFileID id: String) -> URL {
        let base = (try? FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("ScriptumOS/epub/\(id)", isDirectory: true)
    }

    nonisolated static func discardCache(forFileID id: String) {
        try? FileManager.default.removeItem(at: cacheDirectory(forFileID: id))
    }
}

struct EpubReaderView: View {
    let fileID: String
    let url: URL
    let style: FilesStyle
    @StateObject private var model: EpubReaderModel

    init(fileID: String, url: URL, style: FilesStyle) {
        self.fileID = fileID
        self.url = url
        self.style = style
        _model = StateObject(wrappedValue: EpubReaderModel(fileID: fileID, url: url))
    }

    var body: some View {
        switch model.state {
        case .loading:
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity).task { await model.load() }
        case .failed(let message):
            ReaderMessage(title: "This book can't be opened", detail: message, url: url, style: style)
        case .ready(let book, let root):
            VStack(spacing: 0) {
                toolbar(book)
                EpubWebView(
                    root: root,
                    chapterURL: root.appendingPathComponent(book.chapters[min(model.chapterIndex, book.chapters.count - 1)].path),
                    blockRules: model.blockRemoteRules,
                    onNavigate: { model.go(toChapterAt: $0, root: root) }
                )
            }
        }
    }

    private func toolbar(_ book: EpubBook) -> some View {
        ReaderToolbar(style: style) {
            ReaderToolButton(icon: "chevron.left", help: "Previous chapter", style: style, isDisabled: model.chapterIndex == 0, action: model.previous)
            Menu {
                ForEach(Array(book.chapters.enumerated()), id: \.offset) { index, chapter in
                    Button(chapter.title) { model.go(to: index) }
                }
            } label: {
                Text(book.chapters[min(model.chapterIndex, book.chapters.count - 1)].title)
                    .font(.system(size: 12)).lineLimit(1)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .frame(maxWidth: 320)
            .accessibilityLabel("Chapters")
            ReaderToolButton(icon: "chevron.right", help: "Next chapter", style: style,
                             isDisabled: model.chapterIndex >= book.chapters.count - 1, action: model.next)
            Spacer()
            Text("\(model.chapterIndex + 1) / \(book.chapters.count)")
                .font(.system(size: 12).monospacedDigit()).foregroundColor(style.dim)
        }
    }
}

/// One chapter, shown from the unpacked book. Scripts are off, remote
/// requests are blocked, and the page can only read inside the book's own
/// folder.
struct EpubWebView: NSViewRepresentable {
    let root: URL
    let chapterURL: URL
    let blockRules: WKContentRuleList?
    let onNavigate: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        if let blockRules { configuration.userContentController.add(blockRules) }
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        let coordinator = context.coordinator
        coordinator.root = root
        coordinator.currentChapter = chapterURL
        coordinator.onNavigate = onNavigate
        if coordinator.loaded != chapterURL {
            coordinator.loaded = chapterURL
            webView.loadFileURL(chapterURL, allowingReadAccessTo: root)
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var root = URL(fileURLWithPath: "/")
        var currentChapter = URL(fileURLWithPath: "/")
        var loaded: URL?
        var onNavigate: (URL) -> Void = { _ in }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = navigationAction.request.url else { return decisionHandler(.cancel) }
            let isClick = navigationAction.navigationType == .linkActivated

            if url.isFileURL {
                guard url.standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path + "/") else { return decisionHandler(.cancel) }
                if isClick && url.standardizedFileURL.path != currentChapter.standardizedFileURL.path {
                    // A link to another chapter: the model picks it, then this view loads it.
                    onNavigate(url)
                    return decisionHandler(.cancel)
                }
                return decisionHandler(.allow)
            }
            if isClick, MarkdownRenderer.isSafeLink(url) { NSWorkspace.shared.open(url) }
            decisionHandler(.cancel)
        }
    }
}
