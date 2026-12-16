import XCTest
@testable import NoteMap

/// The one-time copy from the hosted project, against a stubbed Supabase.
final class SupabaseImporterTests: XCTestCase {
    private var directory: URL!
    private var library: LibraryStore!
    private var source: SupabaseSource!

    override func setUpWithError() throws {
        StubURLProtocol.reset()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("ImporterTests-\(UUID().uuidString)")
        library = try LibraryStore(directory: directory)
        source = SupabaseSource(baseURL: URL(string: "https://example.supabase.test")!, anonKey: "anon-key",
                                pageSize: 2, protocolClasses: [StubURLProtocol.self])
    }

    override func tearDownWithError() throws {
        StubURLProtocol.reset()
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: Fake backend

    private static let boardsJSON = #"""
    [{"id":"b1","name":"Research","created_at":"2026-09-10T12:00:00.123456+00:00","updated_at":"2026-10-01T08:30:00+00:00"}]
    """#

    /// Five notes, so a page size of 2 needs three requests.
    private static func nodesJSON(range: Range<Int>) -> String {
        let rows = range.map { index -> String in
            let content = index == 0 ? #"{}"# : #"{"type":"doc","content":[{"type":"paragraph","content":[{"type":"text","text":"note \#(index)"}]}]}"#
            return #"{"id":"n\#(index)","board_id":"b1","type":"note","position_x":\#(index * 10),"position_y":5.5,"width":240,"height":56,"content":\#(content),"expanded_height":null}"#
        }
        return "[" + rows.joined(separator: ",") + "]"
    }

    private static let edgesJSON = #"""
    [{"id":"e1","board_id":"b1","source_node_id":"n1","target_node_id":"n2","source_handle":"right-0.5","target_handle":null}]
    """#

    private static let filesJSON = #"""
    [{"id":"f1","board_id":"b1","name":"Paper.pdf","mime_type":"application/pdf","size_bytes":4,"storage_path":"b1/f1.pdf","created_at":"2026-10-02T10:00:00+00:00","kind":"file","url":null},
     {"id":"f2","board_id":"b1","name":"Docs","mime_type":null,"size_bytes":0,"storage_path":null,"created_at":"2026-10-03T10:00:00+00:00","kind":"link","url":"https://example.com/docs"}]
    """#

    private func installBackend(failDownload: Bool = false, legacyFilesTable: Bool = false, noFilesTable: Bool = false) {
        StubURLProtocol.respond = { call in
            switch call.url.path {
            case "/auth/v1/token": return (200, #"{"access_token":"at","refresh_token":"rt","expires_in":3600,"user":{"id":"u1"}}"#)
            case "/auth/v1/logout": return (204, "")
            case "/rest/v1/boards": return (200, (Int(call.query["offset"] ?? "0") ?? 0) > 0 ? "[]" : Self.boardsJSON)
            case "/rest/v1/nodes":
                let offset = Int(call.query["offset"] ?? "0") ?? 0
                return (200, Self.nodesJSON(range: offset..<min(offset + 2, 5)))
            case "/rest/v1/edges": return (200, (Int(call.query["offset"] ?? "0") ?? 0) > 0 ? "[]" : Self.edgesJSON)
            case "/rest/v1/board_files":
                if noFilesTable { return (404, #"{"code":"42P01","message":"relation does not exist"}"#) }
                if legacyFilesTable && (call.query["select"] ?? "").contains("kind") {
                    return (400, #"{"code":"42703","message":"column board_files.kind does not exist"}"#)
                }
                // Like PostgREST, answer only the page asked for.
                if (Int(call.query["offset"] ?? "0") ?? 0) > 0 { return (200, "[]") }
                return (200, legacyFilesTable ? #"[{"id":"f1","board_id":"b1","name":"Paper.pdf","mime_type":"application/pdf","size_bytes":4,"storage_path":"b1/f1.pdf","created_at":"2026-10-02T10:00:00+00:00"}]"# : Self.filesJSON)
            case "/storage/v1/object/authenticated/board-files/b1/f1.pdf":
                return failDownload ? (500, #"{"message":"storage is down"}"#) : (200, "%PDF")
            default: return (404, #"{"message":"unexpected \#(call.url.path)"}"#)
            }
        }
    }

    private func runImport() async throws -> ImportSummary {
        try await source.signIn(email: "me@example.com", password: "pw")
        return try await SupabaseImporter.run(source: source, library: library) { _ in }
    }

    // MARK: Tests

    func testImportsEverythingAndVerifiesIt() async throws {
        installBackend()
        let summary = try await runImport()

        XCTAssertEqual(summary.boardsImported, 1)
        XCTAssertEqual(summary.notes, 5, "all three pages of notes, not just the first")
        XCTAssertEqual(summary.arrows, 1)
        XCTAssertEqual(summary.filesImported, 2)
        XCTAssertTrue(summary.isClean)

        let boards = try await library.listBoards()
        XCTAssertEqual(boards.map(\.name), ["Research"])
        XCTAssertEqual(boards[0].noteCount, 5)
        XCTAssertEqual(boards[0].updatedAt, ISO8601DateFormatter().date(from: "2026-10-01T08:30:00Z"))

        let contents = try await library.loadBoardContents(boardID: "b1")
        XCTAssertNil(contents.nodes.first { $0.id == "n0" }?.content, "{} in Postgres means an empty note")
        XCTAssertEqual(contents.nodes.first { $0.id == "n3" }?.position, CGPoint(x: 30, y: 5.5))
        XCTAssertEqual(contents.edges.first?.sourceHandle, "right-0.5")
        XCTAssertNil(contents.edges.first?.targetHandle)

        let files = try await library.listFiles(boardID: "b1")
        XCTAssertEqual(files.map(\.name), ["Paper.pdf", "Docs"])
        let pdf = try XCTUnwrap(files.first { $0.id == "f1" })
        XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(try library.storedFileURL(pdf))), Data("%PDF".utf8))
        XCTAssertEqual(files.first { $0.id == "f2" }?.url, "https://example.com/docs")
    }

    func testNeverWritesToSupabase() async throws {
        installBackend()
        _ = try await runImport()
        let writes = StubURLProtocol.requests.filter { $0.method != "GET" && !$0.url.path.hasPrefix("/auth/") }
        XCTAssertTrue(writes.isEmpty, "the import must be read-only, but sent: \(writes.map(\.summary))")
    }

    func testRunningTwiceSkipsWhatIsAlreadyHere() async throws {
        installBackend()
        _ = try await runImport()
        let again = try await SupabaseImporter.run(source: source, library: library) { _ in }
        XCTAssertEqual(again.boardsImported, 0)
        XCTAssertEqual(again.boardsSkipped, 1)
        XCTAssertEqual(again.filesImported, 0)
        XCTAssertEqual(again.filesAlreadyThere, 2)
        let files = try await library.listFiles(boardID: "b1")
        XCTAssertEqual(files.count, 2)
    }

    func testAFailedFileDownloadIsReportedAndTheRestStillImports() async throws {
        installBackend(failDownload: true)
        let summary = try await runImport()
        XCTAssertEqual(summary.boardsImported, 1)
        XCTAssertEqual(summary.filesImported, 1, "the link still comes across")
        XCTAssertEqual(summary.fileProblems.count, 1)
        XCTAssertTrue(summary.fileProblems[0].contains("Paper.pdf"))
        XCTAssertFalse(summary.isClean)

        // Running again picks up the file that failed.
        installBackend()
        let retry = try await SupabaseImporter.run(source: source, library: library) { _ in }
        XCTAssertEqual(retry.filesImported, 1)
        XCTAssertTrue(retry.fileProblems.isEmpty)
    }

    func testCopesWithAFilesTableFromBeforeLinksExisted() async throws {
        installBackend(legacyFilesTable: true)
        let summary = try await runImport()
        XCTAssertEqual(summary.filesImported, 1)
        let files = try await library.listFiles(boardID: "b1")
        XCTAssertEqual(files.first?.kind, .file)
    }

    func testCopesWithNoFilesTableAtAll() async throws {
        installBackend(noFilesTable: true)
        let summary = try await runImport()
        XCTAssertEqual(summary.boardsImported, 1)
        XCTAssertEqual(summary.filesImported, 0)
        XCTAssertTrue(summary.isClean)
    }

    func testWrongPasswordSurfacesSupabasesMessage() async throws {
        StubURLProtocol.respond = { _ in (400, #"{"error_description":"Invalid login credentials"}"#) }
        do {
            try await source.signIn(email: "me@example.com", password: "wrong")
            XCTFail("expected sign-in to fail")
        } catch SupabaseSourceError.auth(let message) {
            XCTAssertEqual(message, "Invalid login credentials")
        }
    }

    func testRequestsCarryTheSessionAndAreScopedToTheBoard() async throws {
        installBackend()
        _ = try await runImport()
        let nodeRequests = StubURLProtocol.requests.filter { $0.url.path == "/rest/v1/nodes" }
        XCTAssertEqual(nodeRequests.count, 3)
        XCTAssertEqual(nodeRequests.first?.headers["Authorization"], "Bearer at")
        XCTAssertEqual(nodeRequests.first?.headers["apikey"], "anon-key")
        XCTAssertEqual(nodeRequests.first?.query["board_id"], "eq.b1")
    }

    func testSigningOutOnlyEndsThisSession() async throws {
        installBackend()
        try await source.signIn(email: "me@example.com", password: "pw")
        await source.signOut()
        let logout = try XCTUnwrap(StubURLProtocol.requests.first { $0.url.path == "/auth/v1/logout" })
        XCTAssertEqual(logout.query["scope"], "local")
    }

    func testEnvFileParsing() {
        let values = EnvFile.parse("""
        # comment
        NEXT_PUBLIC_SUPABASE_URL=https://abc.supabase.co
        NEXT_PUBLIC_SUPABASE_ANON_KEY="quoted-key"
        STRIPE_SECRET_KEY = 'sk_test_x'

        BROKEN LINE
        """)
        XCTAssertEqual(values["NEXT_PUBLIC_SUPABASE_URL"], "https://abc.supabase.co")
        XCTAssertEqual(values["NEXT_PUBLIC_SUPABASE_ANON_KEY"], "quoted-key")
        XCTAssertEqual(values["STRIPE_SECRET_KEY"], "sk_test_x")
        XCTAssertNil(values["BROKEN LINE"])
    }
}
