import AppKit

/// One board's files and links: the list the sidebar shows, which file is
/// selected, and which are open as tabs in the reader.
@MainActor
final class FilesModel: ObservableObject {
    enum SortKey { case title, added }
    enum LoadState { case loading, ready, failed }

    let boardID: String
    private let library: LibraryStore

    @Published private(set) var files: [BoardFile] = []
    @Published private(set) var loadState = LoadState.loading
    @Published private(set) var isAdding = false
    /// A dismissible message about the last action (a file turned away, …).
    @Published var notice: String?
    @Published var selectedID: String?
    /// Open tabs, in the order they were opened.
    @Published private(set) var openIDs: [String] = []
    @Published private(set) var activeID: String?
    @Published var searchText = ""
    @Published private(set) var sortKey = SortKey.added
    @Published private(set) var sortAscending = false

    init(boardID: String, library: LibraryStore) {
        self.boardID = boardID
        self.library = library
    }

    // MARK: - Derived

    /// What the sidebar lists: filtered by the search box, then sorted.
    var visibleFiles: [BoardFile] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching = query.isEmpty ? files : files.filter { file in
            [file.name, file.url ?? ""].contains { $0.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
        return matching.sorted { lhs, rhs in
            let ordered: Bool
            switch sortKey {
            case .title:
                let comparison = lhs.name.localizedStandardCompare(rhs.name)
                ordered = comparison == .orderedSame ? lhs.createdAt < rhs.createdAt : comparison == .orderedAscending
            case .added:
                ordered = lhs.createdAt == rhs.createdAt
                    ? lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
                    : lhs.createdAt < rhs.createdAt
            }
            return sortAscending ? ordered : !ordered
        }
    }

    var selectedFile: BoardFile? { files.first { $0.id == selectedID } }
    var openFiles: [BoardFile] { openIDs.compactMap { id in files.first { $0.id == id } } }
    var activeFile: BoardFile? { files.first { $0.id == activeID } }
    var isReaderOpen: Bool { !openIDs.isEmpty }

    func format(of file: BoardFile) -> FileFormat? {
        file.kind == .file ? FileFormat(mimeType: file.mimeType) : nil
    }

    /// Where the file's bytes are on disk (`nil` for a link).
    func fileURL(_ file: BoardFile) -> URL? {
        try? library.storedFileURL(file)
    }

    // MARK: - Loading

    func load() async {
        do {
            files = try await library.listFiles(boardID: boardID)
            loadState = .ready
            // Drop tabs and selection for files that are gone.
            let ids = Set(files.map(\.id))
            openIDs.removeAll { !ids.contains($0) }
            if let activeID, !ids.contains(activeID) { self.activeID = openIDs.last }
            if let selectedID, !ids.contains(selectedID) { self.selectedID = nil }
        } catch {
            NSLog("Failed to load board files: \(error)")
            loadState = .failed
        }
    }

    // MARK: - Adding

    /// Adds each file that is a supported type. Files turned away are
    /// reported together in one notice; the rest are still added.
    func add(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        isAdding = true
        defer { isAdding = false }
        var problems: [String] = []
        var lastAdded: BoardFile?

        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let identified = try FileIdentifier.identify(url: url)
                lastAdded = try await library.addFile(
                    boardID: boardID,
                    name: FileIdentifier.title(fromFileName: url.lastPathComponent),
                    mimeType: identified.mimeType,
                    fileExtension: identified.fileExtension,
                    copying: url
                )
            } catch let rejection as FileRejection {
                problems.append(rejection.localizedDescription)
            } catch {
                NSLog("Failed to add file: \(error)")
                problems.append("“\(url.lastPathComponent)” couldn't be added.")
            }
        }

        await load()
        if let lastAdded { selectedID = lastAdded.id }
        notice = Self.summary(of: problems)
    }

    /// Returns `false` (and says why) when the text isn't a web address.
    @discardableResult
    func addLink(_ text: String) async -> Bool {
        guard let url = FileIdentifier.normalizedLink(text) else {
            notice = "That doesn't look like a web address. Try something like https://example.com."
            return false
        }
        do {
            let link = try await library.addLink(boardID: boardID, name: FileIdentifier.title(forLink: url), url: url.absoluteString)
            await load()
            selectedID = link.id
            notice = nil
            return true
        } catch {
            NSLog("Failed to add link: \(error)")
            notice = "The link couldn't be added."
            return false
        }
    }

    private static func summary(of problems: [String]) -> String? {
        guard let first = problems.first else { return nil }
        return problems.count == 1 ? first : first + " (and \(problems.count - 1) more couldn't be added.)"
    }

    // MARK: - Changing

    func rename(_ file: BoardFile, to rawName: String) async {
        let name = String(rawName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        guard !name.isEmpty, name != file.name else { return }
        do {
            try await library.renameFile(id: file.id, name: name)
            if let index = files.firstIndex(where: { $0.id == file.id }) { files[index].name = name }
        } catch {
            NSLog("Failed to rename file: \(error)")
            notice = "Couldn't rename “\(file.name)”."
        }
    }

    func remove(_ file: BoardFile) async {
        do {
            try await library.deleteFile(file)
            closeTab(file.id)
            files.removeAll { $0.id == file.id }
            if selectedID == file.id { selectedID = nil }
            EpubReaderModel.discardCache(forFileID: file.id)
        } catch {
            NSLog("Failed to remove file: \(error)")
            notice = "Couldn't remove “\(file.name)”. Nothing was changed."
        }
    }

    // MARK: - Opening

    /// A file opens as a reader tab; a link opens in the default browser.
    func open(_ file: BoardFile) {
        selectedID = file.id
        switch file.kind {
        case .link:
            if let text = file.url, let url = FileIdentifier.normalizedLink(text) { NSWorkspace.shared.open(url) }
        case .file:
            if !openIDs.contains(file.id) { openIDs.append(file.id) }
            activeID = file.id
        }
    }

    func activate(_ id: String) {
        guard openIDs.contains(id) else { return }
        activeID = id
        selectedID = id
    }

    /// Closing the front tab brings its neighbour forward.
    func closeTab(_ id: String) {
        guard let index = openIDs.firstIndex(of: id) else { return }
        openIDs.remove(at: index)
        if activeID == id {
            activeID = openIDs.isEmpty ? nil : openIDs[min(index, openIDs.count - 1)]
        }
    }

    func closeReader() {
        openIDs = []
        activeID = nil
    }

    func toggleSort(_ key: SortKey) {
        if sortKey == key {
            sortAscending.toggle()
        } else {
            sortKey = key
            // Names read A→Z first; dates read newest first.
            sortAscending = key == .title
        }
    }

    /// Arrow-key navigation through the visible list.
    func moveSelection(by offset: Int) {
        let visible = visibleFiles
        guard !visible.isEmpty else { return }
        guard let current = visible.firstIndex(where: { $0.id == selectedID }) else {
            selectedID = (offset > 0 ? visible.first : visible.last)?.id
            return
        }
        selectedID = visible[min(max(current + offset, 0), visible.count - 1)].id
    }
}
