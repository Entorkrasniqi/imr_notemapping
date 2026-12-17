import SwiftUI

/// One board: the canvas, its zoom controls, load/empty/error states, and
/// the note editor.
struct BoardView: View {
    @ObservedObject var store: BoardStore
    @ObservedObject private var files: FilesModel
    @EnvironmentObject private var appModel: AppModel
    @EnvironmentObject private var themeStore: ThemeStore
    @AppStorage("filesSidebarCollapsed") private var sidebarCollapsed = false
    @AppStorage("filesReaderWidth") private var readerWidthPreference = 520.0
    @State private var dragStartWidth: CGFloat?

    init(store: BoardStore) {
        self.store = store
        _files = ObservedObject(wrappedValue: store.files)
    }

    /// The narrowest the board keeps while the reader is open.
    private static let minimumBoardWidth: CGFloat = 320
    private static let minimumReaderWidth: CGFloat = 280

    var body: some View {
        let palette = themeStore.theme.palette
        GeometryReader { geometry in
            HStack(spacing: 0) {
                if sidebarCollapsed {
                    FilesRail(model: files, theme: themeStore.theme) { sidebarCollapsed = false }
                } else {
                    FilesSidebar(model: files, theme: themeStore.theme) { sidebarCollapsed = true }
                    FilesStyle(theme: themeStore.theme).hairline.frame(width: 1)
                }
                if files.isReaderOpen {
                    let width = readerWidth(in: geometry.size.width)
                    ReaderPane(model: files, theme: themeStore.theme)
                        .frame(width: width)
                    resizeHandle(currentWidth: width, total: geometry.size.width)
                }
                boardPane(palette)
            }
        }
        .navigationTitle(store.board.name)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    appModel.backToDashboard()
                } label: {
                    Label("Boards", systemImage: "chevron.left")
                }
                .help("Back to your boards")
            }
            ToolbarItem(placement: .status) {
                Text(saveStatusText)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.secondary)
                    .accessibilityLabel(saveStatusText)
            }
            ToolbarItemGroup(placement: .primaryAction) {
                ThemeToggle()
                Button {
                    sidebarCollapsed.toggle()
                } label: {
                    Label("Files", systemImage: "sidebar.left")
                }
                .help(sidebarCollapsed ? "Show files" : "Hide files")
                Button {
                    store.canvas?.fitView()
                } label: {
                    Label("Fit View", systemImage: "arrow.up.left.and.arrow.down.right")
                }
                .help("Fit all notes in view")
                Button {
                    store.canvas?.addNoteAtCenter()
                } label: {
                    Label("Add Note", systemImage: "plus")
                }
                .help("Add a note (⌘↩ or ⌘N)")
                .disabled(store.status != .ready)
            }
        }
        .task {
            await store.load()
        }
        .task {
            await files.load()
        }
    }

    /// The reader's width: the saved one, kept inside what the window allows.
    private func readerWidth(in total: CGFloat) -> CGFloat {
        let sidebar: CGFloat = sidebarCollapsed ? 37 : FilesSidebar.width + 1
        let available = total - sidebar - Self.minimumBoardWidth - 6
        return min(max(CGFloat(readerWidthPreference), Self.minimumReaderWidth), max(Self.minimumReaderWidth, available))
    }

    private func resizeHandle(currentWidth: CGFloat, total: CGFloat) -> some View {
        let style = FilesStyle(theme: themeStore.theme)
        return style.hairline
            .frame(width: 1)
            .frame(maxHeight: .infinity)
            .padding(.horizontal, 2.5)
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { drag in
                        let start = dragStartWidth ?? currentWidth
                        dragStartWidth = start
                        let sidebar: CGFloat = sidebarCollapsed ? 37 : FilesSidebar.width + 1
                        let limit = max(Self.minimumReaderWidth, total - sidebar - Self.minimumBoardWidth - 6)
                        readerWidthPreference = Double(min(max(start + drag.translation.width, Self.minimumReaderWidth), limit))
                    }
                    .onEnded { _ in dragStartWidth = nil }
            )
            .accessibilityLabel("Resize the reader")
    }

    private func boardPane(_ palette: ThemePalette) -> some View {
        ZStack {
            CanvasRepresentable(store: store, theme: themeStore.theme)

            CanvasControls(palette: palette) { action in
                switch action {
                case .zoomIn: store.canvas?.zoomIn()
                case .zoomOut: store.canvas?.zoomOut()
                case .fit: store.canvas?.fitView(padding: 0.1)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .padding(15)

            statusOverlay(palette)

            if let note = store.editingNote {
                NoteEditorOverlay(store: store, note: note, theme: themeStore.theme)
                    .id(note.id)
            }
        }
        .frame(minWidth: Self.minimumBoardWidth)
        .background(palette.canvasBackground.swiftUI)
    }

    private var saveStatusText: String {
        switch store.saveStatus {
        case .idle: return ""
        case .saving: return "Saving…"
        case .saved: return "Saved"
        case .error: return "Couldn't save — will retry on your next change"
        }
    }

    @ViewBuilder
    private func statusOverlay(_ palette: ThemePalette) -> some View {
        switch store.status {
        case .loading:
            Text("Loading your board…")
                .font(.system(size: 13))
                .foregroundColor(palette.textTertiary.swiftUI)
                .allowsHitTesting(false)
        case .error:
            blockingMessage("Couldn't load this board.", palette: palette) {
                Button("Try again") { Task { await store.load() } }
                    .buttonStyle(.pill(.primary, palette))
            }
        case .notFound:
            blockingMessage("This board doesn't exist any more.", palette: palette) {
                Button("Back to your boards") { appModel.backToDashboard() }
                    .buttonStyle(.pill(.primary, palette))
            }
        case .ready:
            if store.nodes.isEmpty && store.editingNoteID == nil {
                Text("Double-click anywhere, or press ⌘↩, to create your first note.")
                    .font(.system(size: 13))
                    .foregroundColor(palette.textTertiary.swiftUI)
                    .multilineTextAlignment(.center)
                    .padding()
                    .allowsHitTesting(false)
            }
        }
    }

    private func blockingMessage<Actions: View>(_ message: String, palette: ThemePalette,
                                                @ViewBuilder actions: () -> Actions) -> some View {
        ZStack {
            palette.canvasBackground.swiftUI.opacity(0.85)
            VStack(spacing: 12) {
                Text(message)
                    .font(.system(size: 13))
                    .foregroundColor(palette.textSecondary.swiftUI)
                actions()
            }
        }
    }
}

struct CanvasRepresentable: NSViewRepresentable {
    let store: BoardStore
    let theme: Theme

    func makeNSView(context: Context) -> CanvasView {
        let canvas = CanvasView(store: store)
        canvas.theme = theme
        store.canvas = canvas
        return canvas
    }

    func updateNSView(_ canvas: CanvasView, context: Context) {
        canvas.theme = theme
    }
}

/// Zoom in, zoom out, fit view, stacked bottom-left.
struct CanvasControls: View {
    enum Action { case zoomIn, zoomOut, fit }

    let palette: ThemePalette
    let perform: (Action) -> Void

    var body: some View {
        VStack(spacing: 0) {
            button("plus", "Zoom in", .zoomIn)
            palette.canvasDots.swiftUI.opacity(0.6).frame(height: 1)
            button("minus", "Zoom out", .zoomOut)
            palette.canvasDots.swiftUI.opacity(0.6).frame(height: 1)
            button("viewfinder", "Fit view", .fit)
        }
        .frame(width: 26)
        .background(palette.controlBackground.swiftUI)
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .shadow(color: .black.opacity(0.08), radius: 2)
    }

    private func button(_ icon: String, _ title: String, _ action: Action) -> some View {
        Button { perform(action) } label: {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(palette.controlGlyph.swiftUI)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
    }
}
