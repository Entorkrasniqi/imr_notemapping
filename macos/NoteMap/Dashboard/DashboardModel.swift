import Foundation

/// The dashboard's data and actions.
@MainActor
final class DashboardModel: ObservableObject {
    enum Status { case loading, ready, error }

    @Published private(set) var status = Status.loading
    @Published private(set) var boards: [BoardSummary] = []
    @Published private(set) var isCreating = false
    /// Shown in a banner when an action fails.
    @Published var message: String?

    private let library: LibraryStore

    init(library: LibraryStore) {
        self.library = library
    }

    func load() async {
        status = .loading
        do {
            boards = try await library.listBoards()
            status = .ready
        } catch {
            NSLog("Failed to load boards: \(error)")
            status = .error
        }
    }

    func createBoard() async -> BoardSummary? {
        message = nil
        isCreating = true
        defer { isCreating = false }
        do {
            return try await library.createBoard(name: "Untitled board")
        } catch {
            NSLog("Failed to create board: \(error)")
            message = "Something went wrong creating that board. Try again."
            return nil
        }
    }

    /// Optimistic, reverted if the write fails.
    func rename(_ board: BoardSummary, to rawName: String) async {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != board.name, let index = boards.firstIndex(where: { $0.id == board.id }) else { return }
        let previous = boards
        boards[index].name = name
        do {
            try await library.renameBoard(id: board.id, name: name)
        } catch {
            NSLog("Failed to rename board: \(error)")
            boards = previous
        }
    }

    func delete(_ board: BoardSummary) async {
        let previous = boards
        boards.removeAll { $0.id == board.id }
        message = nil
        do {
            try await library.deleteBoard(id: board.id)
        } catch {
            NSLog("Failed to delete board: \(error)")
            boards = previous
            message = "Couldn't delete “\(board.name)”. Nothing was removed."
        }
    }
}
