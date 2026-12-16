import Foundation
import CoreGraphics

/// The app's whole data layer: every board, note, arrow and attached file,
/// stored on this Mac. It replaces the hosted Supabase backend the web app
/// used — no accounts, no network, nothing to deploy.
///
/// Layout, under `~/Library/Application Support/ScriptumOS/` (inside the
/// app's sandbox container):
///
///     library.sqlite        boards, notes, arrows, file records
///     Files/<board>/<file>  the attached PDFs, images, documents
///     Backups/              a dated copy of library.sqlite, one per day
///
/// An actor, so the one SQLite connection is only ever touched serially and
/// disk writes happen off the main thread.
actor LibraryStore {
    nonisolated let directory: URL
    nonisolated let filesDirectory: URL
    private let backupsDirectory: URL
    private let database: SQLiteDatabase

    /// Opens (creating on first launch) the library in `directory`.
    init(directory: URL) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        filesDirectory = directory.appendingPathComponent("Files", isDirectory: true)
        backupsDirectory = directory.appendingPathComponent("Backups", isDirectory: true)
        database = try SQLiteDatabase(path: directory.appendingPathComponent("library.sqlite").path)
        try Self.migrate(database)
    }

    static func defaultDirectory() throws -> URL {
        try FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("ScriptumOS", isDirectory: true)
    }

    // MARK: - Schema

    /// Each entry upgrades the database by one version, in order; the index
    /// + 1 is the `PRAGMA user_version` it leaves behind. Never edit an
    /// entry that has shipped — append a new one.
    private static let migrations: [String] = [
        """
        CREATE TABLE boards (
            id         TEXT PRIMARY KEY NOT NULL,
            name       TEXT NOT NULL,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL
        );

        CREATE TABLE nodes (
            id         TEXT PRIMARY KEY NOT NULL,
            board_id   TEXT NOT NULL REFERENCES boards(id) ON DELETE CASCADE,
            position_x REAL NOT NULL,
            position_y REAL NOT NULL,
            width      REAL NOT NULL,
            height     REAL NOT NULL,
            content    TEXT
        );
        CREATE INDEX nodes_board_id ON nodes(board_id);

        CREATE TABLE edges (
            id             TEXT PRIMARY KEY NOT NULL,
            board_id       TEXT NOT NULL REFERENCES boards(id) ON DELETE CASCADE,
            source_node_id TEXT NOT NULL REFERENCES nodes(id) ON DELETE CASCADE,
            target_node_id TEXT NOT NULL REFERENCES nodes(id) ON DELETE CASCADE,
            source_handle  TEXT,
            target_handle  TEXT
        );
        CREATE INDEX edges_board_id ON edges(board_id);
        CREATE INDEX edges_source_node_id ON edges(source_node_id);
        CREATE INDEX edges_target_node_id ON edges(target_node_id);

        CREATE TABLE board_files (
            id          TEXT PRIMARY KEY NOT NULL,
            board_id    TEXT NOT NULL REFERENCES boards(id) ON DELETE CASCADE,
            kind        TEXT NOT NULL CHECK (kind IN ('file', 'link')),
            name        TEXT NOT NULL,
            mime_type   TEXT,
            size_bytes  INTEGER NOT NULL DEFAULT 0,
            url         TEXT,
            stored_name TEXT,
            created_at  REAL NOT NULL,
            CHECK (
                (kind = 'file' AND stored_name IS NOT NULL AND url IS NULL)
                OR (kind = 'link' AND url IS NOT NULL AND stored_name IS NULL)
            )
        );
        CREATE INDEX board_files_board_id ON board_files(board_id);
        """,
    ]

    private static func migrate(_ database: SQLiteDatabase) throws {
        let current = try database.userVersion
        guard current <= migrations.count else {
            throw LibraryError.newerSchema(found: current, supported: migrations.count)
        }
        for (index, script) in migrations.enumerated() where index >= current {
            try database.transaction {
                try database.executeScript(script)
                try database.setUserVersion(index + 1)
            }
        }
    }

    // MARK: - Boards

    /// Most recently changed first.
    func listBoards() throws -> [BoardSummary] {
        try database.query("""
            SELECT b.id, b.name, b.updated_at,
                   (SELECT COUNT(*) FROM nodes n WHERE n.board_id = b.id)
            FROM boards b
            ORDER BY b.updated_at DESC, b.created_at DESC
            """) { row in
            BoardSummary(
                id: row.text(0) ?? "",
                name: row.text(1) ?? "",
                updatedAt: Date(timeIntervalSince1970: row.double(2)),
                noteCount: row.int(3)
            )
        }
    }

    func createBoard(name: String, id: String = newRowID(), createdAt: Date = Date()) throws -> BoardSummary {
        try database.execute(
            "INSERT INTO boards (id, name, created_at, updated_at) VALUES (?, ?, ?, ?)",
            [.text(id), .text(name), .double(createdAt.timeIntervalSince1970), .double(createdAt.timeIntervalSince1970)]
        )
        return BoardSummary(id: id, name: name, updatedAt: createdAt, noteCount: 0)
    }

    func hasBoard(id: String) throws -> Bool {
        try database.query("SELECT 1 FROM boards WHERE id = ?", [.text(id)]) { _ in true }.isEmpty == false
    }

    func renameBoard(id: String, name: String) throws {
        try database.execute(
            "UPDATE boards SET name = ?, updated_at = ? WHERE id = ?",
            [.text(name), .double(Date().timeIntervalSince1970), .text(id)]
        )
    }

    /// Deletes the board's notes, arrows and file records (the database
    /// cascades), then its folder of attached files.
    func deleteBoard(id: String) throws {
        let folder = try boardFolder(id)
        try database.execute("DELETE FROM boards WHERE id = ?", [.text(id)])
        // After the rows are gone: leftover bytes are harmless, a row that
        // points at a missing file is not.
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: - Canvas

    func loadBoardContents(boardID: String) throws -> (nodes: [NoteNode], edges: [BoardEdge]) {
        guard try hasBoard(id: boardID) else { throw BoardNotFoundError() }
        let nodes = try database.query(
            "SELECT id, position_x, position_y, width, height, content FROM nodes WHERE board_id = ?",
            [.text(boardID)]
        ) { row in
            NoteNode(
                id: row.text(0) ?? "",
                position: CGPoint(x: row.double(1), y: row.double(2)),
                width: CGFloat(row.double(3)),
                height: CGFloat(row.double(4)),
                content: Self.decodeContent(row.text(5))
            )
        }
        let edges = try database.query(
            "SELECT id, source_node_id, target_node_id, source_handle, target_handle FROM edges WHERE board_id = ?",
            [.text(boardID)]
        ) { row in
            BoardEdge(
                id: row.text(0) ?? "",
                source: row.text(1) ?? "",
                target: row.text(2) ?? "",
                sourceHandle: row.text(3),
                targetHandle: row.text(4)
            )
        }
        return (nodes, edges)
    }

    /// Writes one save in a single transaction, in the order that keeps the
    /// foreign keys satisfied: arrow deletes, note deletes, note upserts,
    /// arrow upserts. If any statement fails nothing is written, and the
    /// board's store keeps the rows dirty for the next attempt.
    ///
    /// `touch: false` leaves the board's "last changed" time alone (the
    /// importer keeps the original).
    func apply(_ changes: BoardChanges, boardID: String, touch: Bool = true) throws {
        guard !changes.isEmpty else { return }
        try database.transaction { try write(changes, boardID: boardID, touch: touch) }
    }

    /// The statements of one save. Must run inside a transaction.
    private func write(_ changes: BoardChanges, boardID: String, touch: Bool) throws {
        for id in changes.edgeIDsToDelete {
            try database.execute("DELETE FROM edges WHERE id = ?", [.text(id)])
        }
        for id in changes.nodeIDsToDelete {
            try database.execute("DELETE FROM nodes WHERE id = ?", [.text(id)])
        }
        for node in changes.nodes {
            try database.execute("""
                INSERT INTO nodes (id, board_id, position_x, position_y, width, height, content)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    position_x = excluded.position_x, position_y = excluded.position_y,
                    width = excluded.width, height = excluded.height, content = excluded.content
                """, [
                .text(node.id), .text(boardID),
                .double(Double(node.position.x)), .double(Double(node.position.y)),
                .double(Double(node.width)), .double(Double(node.height)),
                .optionalText(try Self.encodeContent(node.content)),
            ])
        }
        for edge in changes.edges {
            try database.execute("""
                INSERT INTO edges (id, board_id, source_node_id, target_node_id, source_handle, target_handle)
                VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    source_node_id = excluded.source_node_id, target_node_id = excluded.target_node_id,
                    source_handle = excluded.source_handle, target_handle = excluded.target_handle
                """, [
                .text(edge.id), .text(boardID), .text(edge.source), .text(edge.target),
                .optionalText(edge.sourceHandle), .optionalText(edge.targetHandle),
            ])
        }
        if touch {
            try database.execute(
                "UPDATE boards SET updated_at = ? WHERE id = ?",
                [.double(Date().timeIntervalSince1970), .text(boardID)]
            )
        }
    }

    /// Creates a board with its notes and arrows in one transaction, keeping
    /// the ids and dates it came with. Does nothing — and returns `false` —
    /// if a board with that id already exists, so an import can be re-run.
    func importBoard(
        id: String, name: String, createdAt: Date, updatedAt: Date,
        nodes: [NoteNode], edges: [BoardEdge]
    ) throws -> Bool {
        guard try !hasBoard(id: id) else { return false }
        try database.transaction {
            try database.execute(
                "INSERT INTO boards (id, name, created_at, updated_at) VALUES (?, ?, ?, ?)",
                [.text(id), .text(name), .double(createdAt.timeIntervalSince1970), .double(updatedAt.timeIntervalSince1970)]
            )
            try write(BoardChanges(nodes: nodes, edges: edges), boardID: id, touch: false)
        }
        return true
    }

    // MARK: - Files

    func listFiles(boardID: String) throws -> [BoardFile] {
        try database.query("""
            SELECT id, board_id, kind, name, mime_type, size_bytes, url, stored_name, created_at
            FROM board_files WHERE board_id = ? ORDER BY created_at, name
            """, [.text(boardID)]) { row in
            BoardFile(
                id: row.text(0) ?? "",
                boardID: row.text(1) ?? "",
                kind: BoardFile.Kind(rawValue: row.text(2) ?? "") ?? .file,
                name: row.text(3) ?? "",
                mimeType: row.text(4),
                sizeBytes: row.int(5),
                url: row.text(6),
                storedName: row.text(7),
                createdAt: Date(timeIntervalSince1970: row.double(8))
            )
        }
    }

    func hasFile(id: String) throws -> Bool {
        try database.query("SELECT 1 FROM board_files WHERE id = ?", [.text(id)]) { _ in true }.isEmpty == false
    }

    /// Copies `contents` into the board's folder and records it. The bytes
    /// are written first, so a failure never leaves a record without a file.
    func addFile(
        boardID: String, id: String = newRowID(), name: String, mimeType: String,
        fileExtension: String, contents: Data, createdAt: Date = Date()
    ) throws -> BoardFile {
        try storeFile(boardID: boardID, id: id, name: name, mimeType: mimeType, fileExtension: fileExtension, createdAt: createdAt) { destination in
            try contents.write(to: destination, options: .atomic)
            return contents.count
        }
    }

    /// Like `addFile(contents:)`, but copies straight from `source` on disk,
    /// so a large PDF is never loaded into memory.
    func addFile(
        boardID: String, id: String = newRowID(), name: String, mimeType: String,
        fileExtension: String, copying source: URL, createdAt: Date = Date()
    ) throws -> BoardFile {
        try storeFile(boardID: boardID, id: id, name: name, mimeType: mimeType, fileExtension: fileExtension, createdAt: createdAt) { destination in
            try FileManager.default.copyItem(at: source, to: destination)
            return try destination.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        }
    }

    private func storeFile(
        boardID: String, id: String, name: String, mimeType: String, fileExtension: String,
        createdAt: Date, write: (URL) throws -> Int
    ) throws -> BoardFile {
        let storedName = "\(id).\(Self.safeExtension(fileExtension))"
        let url = try fileURL(boardID: boardID, storedName: storedName)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let size = try write(url)
        let file = BoardFile(
            id: id, boardID: boardID, kind: .file, name: name, mimeType: mimeType,
            sizeBytes: size, url: nil, storedName: storedName, createdAt: createdAt
        )
        do {
            try insert(file)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        return file
    }

    func addLink(boardID: String, id: String = newRowID(), name: String, url: String, createdAt: Date = Date()) throws -> BoardFile {
        let file = BoardFile(
            id: id, boardID: boardID, kind: .link, name: name, mimeType: nil,
            sizeBytes: 0, url: url, storedName: nil, createdAt: createdAt
        )
        try insert(file)
        return file
    }

    func renameFile(id: String, name: String) throws {
        try database.execute("UPDATE board_files SET name = ? WHERE id = ?", [.text(name), .text(id)])
    }

    func deleteFile(_ file: BoardFile) throws {
        let url = try storedFileURL(file)
        try database.execute("DELETE FROM board_files WHERE id = ?", [.text(file.id)])
        if let url { try? FileManager.default.removeItem(at: url) }
    }

    /// Where an attached file's bytes are on disk (`nil` for a link).
    nonisolated func storedFileURL(_ file: BoardFile) throws -> URL? {
        guard let storedName = file.storedName else { return nil }
        return try fileURL(boardID: file.boardID, storedName: storedName)
    }

    private func insert(_ file: BoardFile) throws {
        try database.execute("""
            INSERT INTO board_files (id, board_id, kind, name, mime_type, size_bytes, url, stored_name, created_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, [
            .text(file.id), .text(file.boardID), .text(file.kind.rawValue), .text(file.name),
            .optionalText(file.mimeType), .integer(file.sizeBytes), .optionalText(file.url),
            .optionalText(file.storedName), .double(file.createdAt.timeIntervalSince1970),
        ])
    }

    // MARK: - Backups

    /// Keeps a dated copy of the database — at most one per day, the newest
    /// `keep` of them. The notes now live only here, so a bad edit or a
    /// failing disk shouldn't be the end of them. (The attached files in
    /// `Files/` aren't copied; Time Machine covers those.)
    @discardableResult
    func backUpIfNeeded(now: Date = Date(), keep: Int = 14) throws -> URL? {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: backupsDirectory, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let destination = backupsDirectory.appendingPathComponent("library-\(formatter.string(from: now)).sqlite")
        guard !fileManager.fileExists(atPath: destination.path) else { return nil }
        try database.copy(to: destination)

        let backups = try fileManager.contentsOfDirectory(atPath: backupsDirectory.path)
            .filter { $0.hasPrefix("library-") && $0.hasSuffix(".sqlite") }
            .sorted(by: >)
        for stale in backups.dropFirst(keep) {
            try? fileManager.removeItem(at: backupsDirectory.appendingPathComponent(stale))
        }
        return destination
    }

    // MARK: - Helpers

    private static func encodeContent(_ content: JSONValue?) throws -> String? {
        guard let content else { return nil }
        return String(decoding: try content.encodedData(), as: UTF8.self)
    }

    /// An unreadable note shows as empty rather than keeping the whole board
    /// from opening.
    private static func decodeContent(_ text: String?) -> JSONValue? {
        guard let text else { return nil }
        do {
            return try JSONValue.decode(Data(text.utf8))
        } catch {
            NSLog("Could not read a note's content: \(error)")
            return nil
        }
    }

    private nonisolated func boardFolder(_ boardID: String) throws -> URL {
        try Self.requireSafe(boardID)
        return filesDirectory.appendingPathComponent(boardID, isDirectory: true)
    }

    private nonisolated func fileURL(boardID: String, storedName: String) throws -> URL {
        try Self.requireSafe(storedName)
        return try boardFolder(boardID).appendingPathComponent(storedName)
    }

    /// Ids and stored names become path components; refuse anything that
    /// could climb out of `Files/`.
    private static func requireSafe(_ component: String) throws {
        guard !component.isEmpty, component != ".", component != "..",
              !component.contains("/"), !component.contains("\0") else {
            throw LibraryError.unsafePathComponent(component)
        }
    }

    private static func safeExtension(_ raw: String) -> String {
        let cleaned = raw.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        return cleaned.isEmpty ? "bin" : String(cleaned.prefix(8))
    }
}
