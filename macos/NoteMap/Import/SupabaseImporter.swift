import Foundation

/// What an import did, for the sheet to report.
struct ImportSummary: Equatable {
    var boardsImported = 0
    /// Boards already in the library (from an earlier run), left untouched.
    var boardsSkipped = 0
    var notes = 0
    var arrows = 0
    var filesImported = 0
    var filesAlreadyThere = 0
    /// One line per file that couldn't be copied; the rest still imported.
    var fileProblems: [String] = []
    /// Boards whose local note/arrow counts don't match Supabase's.
    var mismatches: [String] = []

    var isClean: Bool { fileProblems.isEmpty && mismatches.isEmpty }
}

/// Copies every board, note, arrow and file from the hosted project into the
/// local library.
///
/// Safe to run again: boards, files and links keep their original ids, and
/// anything already in the library is skipped rather than overwritten, so
/// edits made locally since an earlier import are never clobbered.
enum SupabaseImporter {
    static func run(
        source: SupabaseSource,
        library: LibraryStore,
        progress: @escaping @Sendable (String) -> Void
    ) async throws -> ImportSummary {
        var summary = ImportSummary()
        let boards = try await source.listBoards()
        progress("Found \(boards.count) \(boards.count == 1 ? "board" : "boards") in Supabase.")

        for board in boards {
            try Task.checkCancellation()
            let contents = try await source.contents(boardID: board.id)
            let created = try await library.importBoard(
                id: board.id, name: board.name, createdAt: board.createdAt, updatedAt: board.updatedAt,
                nodes: contents.nodes, edges: contents.edges
            )
            if created {
                summary.boardsImported += 1
                summary.notes += contents.nodes.count
                summary.arrows += contents.edges.count
                progress("“\(board.name)”: \(contents.nodes.count) notes, \(contents.edges.count) arrows.")
                // Read back what was written and compare with what was sent.
                let stored = try await library.loadBoardContents(boardID: board.id)
                if stored.nodes.count != contents.nodes.count || stored.edges.count != contents.edges.count {
                    summary.mismatches.append(board.name)
                }
            } else {
                summary.boardsSkipped += 1
                progress("“\(board.name)” is already in your library — skipped.")
            }

            try await importFiles(of: board, source: source, library: library, into: &summary, progress: progress)
        }
        return summary
    }

    private static func importFiles(
        of board: RemoteBoard, source: SupabaseSource, library: LibraryStore,
        into summary: inout ImportSummary, progress: @Sendable (String) -> Void
    ) async throws {
        for file in try await source.files(boardID: board.id) {
            try Task.checkCancellation()
            if try await library.hasFile(id: file.id) {
                summary.filesAlreadyThere += 1
                continue
            }
            do {
                switch file.kind {
                case .link:
                    guard let url = file.url else { throw SupabaseSourceError.invalidResponse }
                    _ = try await library.addLink(boardID: board.id, id: file.id, name: file.name, url: url, createdAt: file.createdAt)
                case .file:
                    guard let path = file.storagePath, !path.isEmpty else { throw SupabaseSourceError.invalidResponse }
                    let data = try await source.download(storagePath: path)
                    _ = try await library.addFile(
                        boardID: board.id, id: file.id, name: file.name,
                        mimeType: file.mimeType ?? "application/octet-stream",
                        fileExtension: (path as NSString).pathExtension,
                        contents: data, createdAt: file.createdAt
                    )
                }
                summary.filesImported += 1
                progress("  \(file.kind == .link ? "Link" : "File"): \(file.name)")
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                summary.fileProblems.append("\(board.name) / \(file.name): \(error.localizedDescription)")
                progress("  Couldn't copy “\(file.name)”: \(error.localizedDescription)")
            }
        }
    }
}
