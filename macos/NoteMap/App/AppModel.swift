import AppKit

/// App-wide state: which screen is showing, the library, and the open
/// board. Screens are switched here rather than by URL.
@MainActor
final class AppModel: ObservableObject {
    enum Route: Equatable {
        case launching
        /// The library couldn't be opened (the message says why).
        case failed(String)
        case dashboard
        case board
    }

    @Published private(set) var route: Route = .launching
    @Published private(set) var activeBoard: BoardStore?
    /// The one-time "Import from Supabase" sheet.
    @Published var showingImport = false

    /// Bumped when something outside the dashboard changed the library
    /// (an import), so the board list reloads.
    @Published private(set) var libraryRevision = 0

    private(set) var library: LibraryStore?
    private var pendingFlush: Task<Void, Never>?

    private var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    /// Opens the library on this Mac (creating it on first launch) and
    /// takes the day's backup.
    func start() async {
        guard route == .launching, !isRunningTests else { return }
        do {
            let library = try LibraryStore(directory: try LibraryStore.defaultDirectory())
            self.library = library
            do {
                try await library.backUpIfNeeded()
            } catch {
                // A failed backup must never keep the app from opening.
                NSLog("Backup failed: \(error)")
            }
            route = .dashboard
        } catch {
            NSLog("Could not open the library: \(error)")
            route = .failed(error.localizedDescription)
        }
    }

    func open(_ board: BoardSummary) {
        guard let library else { return }
        activeBoard = BoardStore(board: board, library: library)
        route = .board
    }

    func backToDashboard() {
        let board = activeBoard
        route = .dashboard
        activeBoard = nil
        pendingFlush = Task { await board?.flushPendingSave() }
    }

    func libraryDidChange() { libraryRevision += 1 }

    /// Opens the folder holding the database, its backups and attached files.
    func showLibraryInFinder() {
        guard let directory = try? LibraryStore.defaultDirectory() else { return }
        NSWorkspace.shared.activateFileViewerSelecting([directory])
    }

    /// The dashboard waits for this so note counts include the last edits.
    func waitForPendingSaves() async {
        await pendingFlush?.value
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var appModel: AppModel?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Quitting mid-edit shouldn't drop the last 400ms of changes; wait
    /// (briefly) for the pending save.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let store = appModel?.activeBoard, store.hasUnsavedChanges else { return .terminateNow }
        Task { @MainActor in
            let flush = Task { await store.flushPendingSave() }
            let timeout = Task {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                flush.cancel()
            }
            await flush.value
            timeout.cancel()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
