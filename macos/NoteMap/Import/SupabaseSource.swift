import Foundation

// One-time import from the hosted Supabase project the web app used. The
// whole `Import/` folder exists only to move existing boards into the local
// library; once that's done it can be deleted (nothing else depends on it).

/// A board as Supabase has it.
struct RemoteBoard: Equatable {
    let id: String
    let name: String
    let createdAt: Date
    let updatedAt: Date
}

/// A file or link attached to a remote board.
struct RemoteFile: Equatable {
    let id: String
    let boardID: String
    let kind: BoardFile.Kind
    let name: String
    let mimeType: String?
    let sizeBytes: Int
    let storagePath: String?
    let url: String?
    let createdAt: Date
}

enum SupabaseSourceError: LocalizedError {
    case auth(String)
    case http(status: Int, code: String?, message: String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .auth(let message): return message
        case .http(_, _, let message): return message
        case .invalidResponse: return "Unexpected response from Supabase."
        }
    }
}

/// A **read-only** client for the old backend: sign in, read rows, download
/// stored files. It never writes, and keeps its session in memory only
/// (nothing is left in the Keychain). Plain HTTP, like the rest of the app.
final class SupabaseSource {
    static let boardFilesBucket = "board-files"

    private let baseURL: URL
    private let anonKey: String
    private let pageSize: Int
    private let http: URLSession
    private var accessToken: String?
    private var refreshToken: String?

    /// `protocolClasses` and `pageSize` are test seams.
    init(baseURL: URL, anonKey: String, pageSize: Int = 500, protocolClasses: [AnyClass] = []) {
        self.baseURL = baseURL
        self.anonKey = anonKey
        self.pageSize = pageSize
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        if !protocolClasses.isEmpty { configuration.protocolClasses = protocolClasses }
        http = URLSession(configuration: configuration)
    }

    // MARK: - Session

    func signIn(email: String, password: String) async throws {
        let data = try await authRequest("token", query: [URLQueryItem(name: "grant_type", value: "password")],
                                         body: ["email": email, "password": password])
        try store(tokens: data)
    }

    private func refresh() async throws {
        guard let refreshToken else { throw SupabaseSourceError.auth("You're signed out.") }
        let data = try await authRequest("token", query: [URLQueryItem(name: "grant_type", value: "refresh_token")],
                                         body: ["refresh_token": refreshToken])
        try store(tokens: data)
    }

    /// Ends this session only (`scope=local`), so the web app's own
    /// sessions stay signed in. Best effort.
    func signOut() async {
        if let accessToken {
            var request = URLRequest(url: endpoint("auth/v1/logout", query: [URLQueryItem(name: "scope", value: "local")]))
            request.httpMethod = "POST"
            request.setValue(anonKey, forHTTPHeaderField: "apikey")
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
            _ = try? await http.data(for: request)
        }
        accessToken = nil
        refreshToken = nil
    }

    private func store(tokens data: Data) throws {
        struct Tokens: Decodable { let access_token: String?; let refresh_token: String? }
        let tokens = try JSONDecoder().decode(Tokens.self, from: data)
        guard let access = tokens.access_token, let refresh = tokens.refresh_token else {
            throw SupabaseSourceError.auth("Supabase didn't return a session. If the account needs email confirmation, confirm it first.")
        }
        accessToken = access
        refreshToken = refresh
    }

    private func authRequest(_ path: String, query: [URLQueryItem], body: [String: String]) async throws -> Data {
        var request = URLRequest(url: endpoint("auth/v1/\(path)", query: query))
        request.httpMethod = "POST"
        request.setValue(anonKey, forHTTPHeaderField: "apikey")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        let (data, response) = try await http.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw SupabaseSourceError.invalidResponse }
        guard (200..<300).contains(status) else {
            throw SupabaseSourceError.auth(Self.errorMessage(from: data) ?? "Sign-in failed (HTTP \(status)).")
        }
        return data
    }

    // MARK: - Reading

    func listBoards() async throws -> [RemoteBoard] {
        struct Row: Decodable { let id: String; let name: String; let created_at: String; let updated_at: String }
        let rows: [Row] = try await fetchAll("boards", select: "id,name,created_at,updated_at")
        return rows.map {
            RemoteBoard(
                id: $0.id, name: $0.name,
                createdAt: PostgresDate.parse($0.created_at) ?? Date(),
                updatedAt: PostgresDate.parse($0.updated_at) ?? Date()
            )
        }.sorted { $0.createdAt < $1.createdAt }
    }

    func contents(boardID: String) async throws -> (nodes: [NoteNode], edges: [BoardEdge]) {
        struct NodeRow: Decodable {
            let id: String
            let position_x: Double
            let position_y: Double
            let width: Double
            let height: Double
            let content: JSONValue?
        }
        struct EdgeRow: Decodable {
            let id: String
            let source_node_id: String
            let target_node_id: String
            let source_handle: String?
            let target_handle: String?
        }
        let filter = [URLQueryItem(name: "board_id", value: "eq.\(boardID)")]
        let nodeRows: [NodeRow] = try await fetchAll("nodes", select: "id,position_x,position_y,width,height,content", filters: filter)
        let edgeRows: [EdgeRow] = try await fetchAll("edges", select: "id,source_node_id,target_node_id,source_handle,target_handle", filters: filter)

        let nodes = nodeRows.map { row in
            NoteNode(
                id: row.id,
                position: CGPoint(x: row.position_x, y: row.position_y),
                width: row.width > 0 ? CGFloat(row.width) : 240,
                height: row.height > 0 ? CGFloat(row.height) : 160,
                content: Self.isEmpty(row.content) ? nil : row.content
            )
        }
        let edges = edgeRows.map {
            BoardEdge(id: $0.id, source: $0.source_node_id, target: $0.target_node_id,
                      sourceHandle: $0.source_handle, targetHandle: $0.target_handle)
        }
        return (nodes, edges)
    }

    /// `content` is `{}` in Postgres where a note has nothing typed yet.
    private static func isEmpty(_ content: JSONValue?) -> Bool {
        switch content {
        case .none, .some(.null): return true
        case .some(.object(let object)): return object.isEmpty
        default: return false
        }
    }

    /// The files and links of a board. Copes with a project where the
    /// files migrations were never applied: no table means no files, and a
    /// table from before links existed has no `kind`/`url` columns.
    func files(boardID: String) async throws -> [RemoteFile] {
        struct Row: Decodable {
            let id: String
            let board_id: String
            let name: String
            let mime_type: String?
            let size_bytes: Int?
            let storage_path: String?
            let created_at: String
            let kind: String?
            let url: String?
        }
        let filter = [URLQueryItem(name: "board_id", value: "eq.\(boardID)")]
        let legacy = "id,board_id,name,mime_type,size_bytes,storage_path,created_at"
        var rows: [Row] = []
        do {
            rows = try await fetchAll("board_files", select: legacy + ",kind,url", filters: filter)
        } catch SupabaseSourceError.http(let status, _, _) where status == 400 || status == 404 {
            do {
                rows = try await fetchAll("board_files", select: legacy, filters: filter)
            } catch SupabaseSourceError.http(let status, _, _) where status == 400 || status == 404 {
                rows = []
            }
        }
        return rows.map {
            RemoteFile(
                id: $0.id, boardID: $0.board_id,
                kind: $0.kind == "link" ? .link : .file,
                name: $0.name, mimeType: $0.mime_type, sizeBytes: $0.size_bytes ?? 0,
                storagePath: $0.storage_path, url: $0.url,
                createdAt: PostgresDate.parse($0.created_at) ?? Date()
            )
        }.sorted { $0.createdAt < $1.createdAt }
    }

    func download(storagePath: String) async throws -> Data {
        try await send("storage/v1/object/authenticated/\(Self.boardFilesBucket)/\(storagePath)", query: [])
    }

    // MARK: - HTTP

    /// Every page of a table, in a stable order. Supabase caps one response
    /// at 1,000 rows by default; reading in pages means a big board is
    /// never silently cut short.
    private func fetchAll<T: Decodable>(_ table: String, select: String, filters: [URLQueryItem] = []) async throws -> [T] {
        var all: [T] = []
        var offset = 0
        while true {
            let query = [URLQueryItem(name: "select", value: select)] + filters + [
                URLQueryItem(name: "order", value: "id"),
                URLQueryItem(name: "limit", value: String(pageSize)),
                URLQueryItem(name: "offset", value: String(offset)),
            ]
            let page = try JSONDecoder().decode([T].self, from: try await send("rest/v1/\(table)", query: query))
            all += page
            if page.count < pageSize { return all }
            offset += pageSize
        }
    }

    /// A GET as the signed-in user. A 401 (expired token) is retried once
    /// after refreshing.
    private func send(_ path: String, query: [URLQueryItem], retried: Bool = false) async throws -> Data {
        guard let accessToken else { throw SupabaseSourceError.auth("You're signed out.") }
        var request = URLRequest(url: endpoint(path, query: query))
        request.setValue(anonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await http.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw SupabaseSourceError.invalidResponse }
        if status == 401 && !retried {
            try await refresh()
            return try await send(path, query: query, retried: true)
        }
        guard (200..<300).contains(status) else {
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            throw SupabaseSourceError.http(
                status: status, code: object?["code"] as? String,
                message: Self.errorMessage(from: data) ?? "Request failed (HTTP \(status))."
            )
        }
        return data
    }

    private func endpoint(_ path: String, query: [URLQueryItem]) -> URL {
        var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        return components.url!
    }

    private static func errorMessage(from data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        for key in ["msg", "error_description", "message", "error"] {
            if let message = object[key] as? String, !message.isEmpty { return message }
        }
        return nil
    }
}

/// Postgres `timestamptz` values arrive with microseconds
/// (`2026-09-10T12:34:56.123456+00:00`), which `ISO8601DateFormatter`
/// doesn't reliably accept — trim the fraction to milliseconds first.
enum PostgresDate {
    static func parse(_ string: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: normalizedFraction(string)) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: string)
    }

    private static func normalizedFraction(_ string: String) -> String {
        guard let dot = string.firstIndex(of: "."), string[..<dot].contains("T") else { return string }
        let afterDot = string[string.index(after: dot)...]
        let digits = afterDot.prefix { $0.isNumber }
        let rest = afterDot.dropFirst(digits.count)
        let millis = String(digits.prefix(3)).padding(toLength: 3, withPad: "0", startingAt: 0)
        return String(string[...dot]) + millis + rest
    }
}
