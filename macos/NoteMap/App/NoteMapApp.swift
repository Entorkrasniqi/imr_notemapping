import SwiftUI

@main
struct NoteMapApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var appModel = AppModel()
    @StateObject private var themeStore = ThemeStore()

    var body: some Scene {
        Window("ScriptumOS", id: "main") {
            RootView()
                .environmentObject(appModel)
                .environmentObject(themeStore)
                .frame(minWidth: 900, minHeight: 560)
                .onAppear { appDelegate.appModel = appModel }
        }
        .defaultSize(width: 1240, height: 820)
        .commands { NoteMapCommands(appModel: appModel, themeStore: themeStore) }
    }
}

struct RootView: View {
    @EnvironmentObject private var appModel: AppModel
    @EnvironmentObject private var themeStore: ThemeStore

    var body: some View {
        Group {
            switch appModel.route {
            case .launching:
                ZStack {
                    PageBackground(palette: themeStore.theme.palette)
                    ProgressView().controlSize(.small)
                }
            case .failed(let message):
                LibraryFailedView(message: message)
            case .dashboard:
                if let library = appModel.library {
                    DashboardView(library: library)
                }
            case .board:
                if let store = appModel.activeBoard {
                    BoardView(store: store).id(store.board.id)
                }
            }
        }
        .task { await appModel.start() }
        .sheet(isPresented: $appModel.showingImport) {
            if let library = appModel.library {
                ImportView(library: library, onFinished: { appModel.libraryDidChange() })
            }
        }
    }
}

struct NoteMapCommands: Commands {
    @ObservedObject var appModel: AppModel
    @ObservedObject var themeStore: ThemeStore
    @AppStorage("filesSidebarCollapsed") private var filesSidebarCollapsed = false

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Note") { appModel.activeBoard?.canvas?.addNoteAtCenter() }
                .keyboardShortcut("n")
                .disabled(appModel.route != .board)
            Button("Add Files to Board…") { appModel.activeBoard?.files.chooseFilesToAdd() }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(appModel.route != .board)
            Button("Back to Boards") { appModel.backToDashboard() }
                .keyboardShortcut("[")
                .disabled(appModel.route != .board)
            Divider()
            Button("Show Library in Finder") { appModel.showLibraryInFinder() }
            Button("Import from Supabase…") { appModel.showingImport = true }
                .disabled(appModel.route != .dashboard)
        }
        CommandGroup(after: .sidebar) {
            Button(filesSidebarCollapsed ? "Show Files Sidebar" : "Hide Files Sidebar") { filesSidebarCollapsed.toggle() }
                .keyboardShortcut("s", modifiers: [.command, .control])
                .disabled(appModel.route != .board)
        }
        CommandGroup(after: .toolbar) {
            Button("Zoom In") { appModel.activeBoard?.canvas?.zoomIn() }
                .keyboardShortcut("=")
                .disabled(appModel.route != .board)
            Button("Zoom Out") { appModel.activeBoard?.canvas?.zoomOut() }
                .keyboardShortcut("-")
                .disabled(appModel.route != .board)
            Button("Fit View") { appModel.activeBoard?.canvas?.fitView() }
                .keyboardShortcut("0")
                .disabled(appModel.route != .board)
            Divider()
            Picker("Theme", selection: $themeStore.theme) {
                ForEach(Theme.allCases) { theme in
                    Text(theme.label).tag(theme)
                }
            }
            Divider()
        }
    }
}

/// Shown when the library on disk can't be opened — a newer database
/// version, a full disk, a damaged file.
struct LibraryFailedView: View {
    @EnvironmentObject private var themeStore: ThemeStore
    let message: String

    private var libraryPath: String {
        (try? LibraryStore.defaultDirectory().path) ?? "Application Support/ScriptumOS"
    }

    var body: some View {
        let palette = themeStore.theme.palette
        ZStack {
            PageBackground(palette: palette)
            VStack(alignment: .leading, spacing: 12) {
                LogoMark(size: 40)
                Text("ScriptumOS couldn't open your library")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(palette.textPrimary.swiftUI)
                Text(message)
                    .font(.system(size: 13))
                    .foregroundColor(palette.textSecondary.swiftUI)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                Text("Nothing was changed. Your boards are still on disk in \(libraryPath); quit and try again, or restore a copy from its Backups folder.")
                    .font(.system(size: 13))
                    .foregroundColor(palette.textSecondary.swiftUI)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: 420)
        }
        .navigationTitle("ScriptumOS")
    }
}
