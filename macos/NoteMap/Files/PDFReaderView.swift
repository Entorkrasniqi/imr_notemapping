import SwiftUI
import PDFKit

/// Drives one `PDFView`: page, zoom, find, and unlocking a protected file.
@MainActor
final class PDFReaderModel: ObservableObject {
    let pdfView = PDFView()
    @Published private(set) var pageIndex = 0
    @Published private(set) var pageCount = 0
    @Published private(set) var failed = false
    @Published private(set) var isLocked = false
    @Published private(set) var wrongPassword = false
    @Published var query = ""
    @Published private(set) var matches: [PDFSelection] = []
    @Published private(set) var matchIndex = 0
    @Published private(set) var searched = false
    private var observer: NSObjectProtocol?

    init(url: URL, background: NSColor) {
        pdfView.autoScales = true
        pdfView.displayMode = .singlePageContinuous
        pdfView.displayDirection = .vertical
        pdfView.displaysPageBreaks = true
        pdfView.backgroundColor = background
        pdfView.minScaleFactor = 0.25
        pdfView.maxScaleFactor = 6

        if let document = PDFDocument(url: url) {
            pdfView.document = document
            isLocked = document.isLocked
            pageCount = document.pageCount
        } else {
            failed = true
        }
        observer = NotificationCenter.default.addObserver(forName: .PDFViewPageChanged, object: pdfView, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.syncPage() }
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    private func syncPage() {
        guard let document = pdfView.document, let page = pdfView.currentPage else { return }
        pageIndex = document.index(for: page)
    }

    func unlock(_ password: String) {
        guard let document = pdfView.document else { return }
        if document.unlock(withPassword: password) {
            isLocked = false
            wrongPassword = false
            pageCount = document.pageCount
            pdfView.document = document
        } else {
            wrongPassword = true
        }
    }

    // MARK: Zoom

    func zoomIn() { zoom(by: 1.2) }
    func zoomOut() { zoom(by: 1 / 1.2) }
    func fitWidth() { pdfView.autoScales = true }

    private func zoom(by factor: CGFloat) {
        pdfView.autoScales = false
        pdfView.scaleFactor = min(max(pdfView.scaleFactor * factor, pdfView.minScaleFactor), pdfView.maxScaleFactor)
    }

    // MARK: Find

    func search() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let document = pdfView.document, !text.isEmpty else {
            clearSearch()
            return
        }
        matches = document.findString(text, withOptions: [.caseInsensitive, .diacriticInsensitive])
        searched = true
        matches.forEach { $0.color = NSColor.systemYellow.withAlphaComponent(0.5) }
        pdfView.highlightedSelections = matches
        matchIndex = 0
        showCurrentMatch()
    }

    func clearSearch() {
        matches = []
        searched = false
        pdfView.highlightedSelections = nil
        pdfView.clearSelection()
    }

    func nextMatch() { stepMatch(1) }
    func previousMatch() { stepMatch(-1) }

    private func stepMatch(_ delta: Int) {
        guard !matches.isEmpty else { return }
        matchIndex = (matchIndex + delta + matches.count) % matches.count
        showCurrentMatch()
    }

    private func showCurrentMatch() {
        guard matches.indices.contains(matchIndex) else { return }
        let match = matches[matchIndex]
        pdfView.setCurrentSelection(match, animate: true)
        pdfView.go(to: match)
    }
}

struct PDFReaderView: View {
    let url: URL
    let style: FilesStyle
    @StateObject private var model: PDFReaderModel
    @State private var password = ""

    init(url: URL, style: FilesStyle) {
        self.url = url
        self.style = style
        _model = StateObject(wrappedValue: PDFReaderModel(url: url, background: NSColor(style.hairline)))
    }

    var body: some View {
        if model.failed {
            ReaderMessage(title: "This PDF can't be opened", detail: "The file may be damaged.", url: url, style: style)
        } else if model.isLocked {
            lockedView
        } else {
            VStack(spacing: 0) {
                toolbar
                PDFKitRepresentable(view: model.pdfView)
            }
        }
    }

    private var toolbar: some View {
        ReaderToolbar(style: style) {
            Text("\(min(model.pageIndex + 1, max(model.pageCount, 1))) / \(model.pageCount)")
                .font(.system(size: 12).monospacedDigit())
                .foregroundColor(style.dim)
                .accessibilityLabel("Page \(model.pageIndex + 1) of \(model.pageCount)")
            Spacer()
            findField
            ReaderToolButton(icon: "chevron.up", help: "Previous match", style: style, isDisabled: model.matches.isEmpty, action: model.previousMatch)
            ReaderToolButton(icon: "chevron.down", help: "Next match", style: style, isDisabled: model.matches.isEmpty, action: model.nextMatch)
            Divider().frame(height: 14)
            ReaderToolButton(icon: "minus.magnifyingglass", help: "Zoom out", style: style, action: model.zoomOut)
            ReaderToolButton(icon: "plus.magnifyingglass", help: "Zoom in", style: style, action: model.zoomIn)
            ReaderToolButton(icon: "arrow.left.and.right", help: "Fit to width", style: style, action: model.fitWidth)
        }
    }

    private var findField: some View {
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass").font(.system(size: 10)).foregroundColor(style.dim)
            TextField("Find in PDF", text: $model.query)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundColor(style.text)
                .frame(width: 120)
                .onSubmit { model.matches.isEmpty || !model.searched ? model.search() : model.nextMatch() }
                .onChange(of: model.query) { text in if text.isEmpty { model.clearSearch() } }
                .accessibilityLabel("Find in PDF")
            if model.searched {
                Text(model.matches.isEmpty ? "No matches" : "\(model.matchIndex + 1) of \(model.matches.count)")
                    .font(.system(size: 11)).foregroundColor(style.dim)
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 22)
        .background(RoundedRectangle(cornerRadius: 5).fill(style.field))
        .overlay(RoundedRectangle(cornerRadius: 5).stroke(style.fieldBorder, lineWidth: 1))
    }

    private var lockedView: some View {
        VStack(spacing: 10) {
            Image(systemName: "lock.fill").font(.system(size: 22)).foregroundColor(style.dim)
            Text("This PDF is password-protected").font(.system(size: 14, weight: .semibold)).foregroundColor(style.text)
            SecureField("Password", text: $password)
                .textFieldStyle(.roundedBorder)
                .frame(width: 220)
                .onSubmit { model.unlock(password) }
            if model.wrongPassword {
                Text("That password didn't work.").font(.system(size: 12)).foregroundColor(.red)
            }
            Button("Unlock") { model.unlock(password) }.disabled(password.isEmpty)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(style.list)
    }
}

struct PDFKitRepresentable: NSViewRepresentable {
    let view: PDFView

    func makeNSView(context: Context) -> PDFView { view }
    func updateNSView(_ view: PDFView, context: Context) {}
}
