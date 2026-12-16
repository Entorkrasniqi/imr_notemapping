import SwiftUI
import AppKit
import UniformTypeIdentifiers

extension FilesModel {
    /// The file types the picker offers.
    static let pickerTypes: [UTType] = ["pdf", "png", "jpg", "jpeg", "webp", "gif", "txt", "md", "markdown", "docx", "pptx", "epub"]
        .compactMap { UTType(filenameExtension: $0) }

    /// "Add Files…": the system picker, then add whatever was chosen.
    func chooseFilesToAdd() {
        let panel = NSOpenPanel()
        panel.message = "Choose files to add to this board"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = Self.pickerTypes
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        Task { await add(urls) }
    }
}

/// The left-hand list of a board's files and links.
struct FilesSidebar: View {
    @ObservedObject var model: FilesModel
    let theme: Theme
    let onCollapse: () -> Void

    @State private var isAddingLink = false
    @State private var linkText = ""
    @State private var renamingID: String?
    @State private var renameText = ""
    @State private var pendingRemoval: BoardFile?
    @State private var dropActive = false
    @FocusState private var linkFocused: Bool
    @FocusState private var renameFocused: Bool
    @FocusState private var listFocused: Bool

    static let width: CGFloat = 288

    var body: some View {
        let style = FilesStyle(theme: theme)
        VStack(spacing: 0) {
            toolbar(style)
            if isAddingLink { linkRow(style) }
            columnHeader(style)
            list(style)
            if let notice = model.notice { noticeBar(notice, style) }
            FileInfoSection(file: model.selectedFile, style: style)
            statusLine(style)
        }
        .frame(width: Self.width)
        .background(style.list)
        .overlay(
            Rectangle().strokeBorder(FilesStyle.selection, lineWidth: 2).opacity(dropActive ? 1 : 0).allowsHitTesting(false)
        )
        .onDrop(of: [.fileURL], isTargeted: $dropActive, perform: handleDrop)
        .alert(
            "Remove “\(pendingRemoval?.name ?? "")”?",
            isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } })
        ) {
            Button("Remove", role: .destructive) {
                if let file = pendingRemoval { Task { await model.remove(file) } }
                pendingRemoval = nil
            }
            Button("Cancel", role: .cancel) { pendingRemoval = nil }
        } message: {
            Text("The copy stored in ScriptumOS is deleted. The original file is not touched.")
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Board files")
    }

    // MARK: - Toolbar

    private func toolbar(_ style: FilesStyle) -> some View {
        HStack(spacing: 2) {
            SidebarToolButton(icon: "sidebar.left", help: "Hide files", style: style, action: onCollapse)
            SidebarToolButton(icon: "doc.badge.plus", help: "Add files", style: style, action: model.chooseFilesToAdd)
            SidebarToolButton(icon: "link.badge.plus", help: "Add a web link", style: style) {
                isAddingLink.toggle()
                linkText = ""
                if isAddingLink { Task { @MainActor in linkFocused = true } }
            }
            searchField(style)
        }
        .padding(.horizontal, 6)
        .frame(height: 34)
        .background(style.chrome)
        .overlay(alignment: .bottom) { style.hairline.frame(height: 1) }
    }

    private func searchField(_ style: FilesStyle) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass").font(.system(size: 10)).foregroundColor(style.dim)
            TextField("Search", text: $model.searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundColor(style.text)
                .accessibilityLabel("Search files")
            if !model.searchText.isEmpty {
                Button { model.searchText = "" } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundColor(style.dim)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear the search")
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 22)
        .background(RoundedRectangle(cornerRadius: 5).fill(style.field))
        .overlay(RoundedRectangle(cornerRadius: 5).stroke(style.fieldBorder, lineWidth: 1))
        .padding(.leading, 4)
    }

    private func linkRow(_ style: FilesStyle) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "link").font(.system(size: 11)).foregroundColor(style.dim)
            TextField("https://…", text: $linkText)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundColor(style.text)
                .focused($linkFocused)
                .onSubmit {
                    Task {
                        if await model.addLink(linkText) {
                            isAddingLink = false
                            linkText = ""
                        }
                    }
                }
                .onExitCommand { isAddingLink = false }
                .accessibilityLabel("Web address")
            Button("Add") {
                Task {
                    if await model.addLink(linkText) {
                        isAddingLink = false
                        linkText = ""
                    }
                }
            }
            .buttonStyle(.plain)
            .font(.system(size: 12, weight: .medium))
            .foregroundColor(FilesStyle.selection)
            .disabled(linkText.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(style.chrome)
        .overlay(alignment: .bottom) { style.hairline.frame(height: 1) }
    }

    // MARK: - List

    private func columnHeader(_ style: FilesStyle) -> some View {
        HStack(spacing: 0) {
            sortButton("Title", .title, style).frame(maxWidth: .infinity, alignment: .leading)
            sortButton("Added", .added, style).frame(width: 64, alignment: .trailing)
        }
        .padding(.horizontal, 8)
        .frame(height: 22)
        .background(style.chrome)
        .overlay(alignment: .bottom) { style.hairline.frame(height: 1) }
    }

    private func sortButton(_ title: String, _ key: FilesModel.SortKey, _ style: FilesStyle) -> some View {
        Button { model.toggleSort(key) } label: {
            HStack(spacing: 3) {
                Text(title)
                if model.sortKey == key {
                    Image(systemName: model.sortAscending ? "chevron.up" : "chevron.down").font(.system(size: 8, weight: .bold))
                }
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundColor(style.dim)
        }
        .buttonStyle(.plain)
        .help("Sort by \(title.lowercased())")
        .accessibilityLabel("Sort by \(title)")
    }

    @ViewBuilder
    private func list(_ style: FilesStyle) -> some View {
        switch model.loadState {
        case .loading:
            Spacer()
            ProgressView().controlSize(.small)
            Spacer()
        case .failed:
            message("Couldn't load the files.", detail: nil, style: style) {
                Button("Try again") { Task { await model.load() } }
            }
        case .ready where model.files.isEmpty:
            message("No files yet", detail: "Drop PDFs, images, documents or books here, or use the add button. Links work too.", style: style) {
                Button("Add Files…", action: model.chooseFilesToAdd)
            }
        case .ready where model.visibleFiles.isEmpty:
            message("Nothing matches “\(model.searchText)”", detail: nil, style: style) { EmptyView() }
        case .ready:
            let visible = model.visibleFiles
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(visible.enumerated()), id: \.element.id) { index, file in
                            FileRow(
                                file: file,
                                format: model.format(of: file),
                                isSelected: model.selectedID == file.id,
                                isOpen: model.openIDs.contains(file.id),
                                isStriped: index % 2 == 1,
                                isRenaming: renamingID == file.id,
                                renameText: $renameText,
                                renameFocused: $renameFocused,
                                style: style,
                                onSelect: { model.selectedID = file.id; listFocused = true },
                                onOpen: { model.open(file) },
                                onStartRename: { startRename(file) },
                                onCommitRename: commitRename,
                                onCancelRename: { renamingID = nil },
                                onRemove: { pendingRemoval = file }
                            )
                            .id(file.id)
                        }
                    }
                }
                .onChange(of: model.selectedID) { id in
                    if let id { withAnimation(.easeOut(duration: 0.1)) { proxy.scrollTo(id) } }
                }
            }
            .modifier(ListKeys(
                model: model, isFocused: $listFocused,
                onOpen: { if let file = model.selectedFile { model.open(file) } },
                onRemove: { pendingRemoval = model.selectedFile }
            ))
        }
    }

    private func message<Actions: View>(_ title: String, detail: String?, style: FilesStyle,
                                        @ViewBuilder actions: () -> Actions) -> some View {
        VStack(spacing: 8) {
            Spacer()
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundColor(style.text)
            if let detail {
                Text(detail).font(.system(size: 12)).foregroundColor(style.dim).multilineTextAlignment(.center)
            }
            actions().controlSize(.small)
            Spacer()
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity)
    }

    private func noticeBar(_ text: String, _ style: FilesStyle) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(text).font(.system(size: 11)).foregroundColor(style.warningText).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button { model.notice = nil } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundColor(style.warningText)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(style.warningBackground)
        .accessibilityElement(children: .combine)
    }

    private func statusLine(_ style: FilesStyle) -> some View {
        let total = model.files.count
        let shown = model.visibleFiles.count
        let noun = total == 1 ? "item" : "items"
        return HStack {
            Text(model.searchText.isEmpty || shown == total ? "\(total) \(noun)" : "\(shown) of \(total) \(noun)")
            Spacer()
            if model.isAdding { ProgressView().controlSize(.mini) }
        }
        .font(.system(size: 11))
        .foregroundColor(style.dim)
        .padding(.horizontal, 10)
        .frame(height: 22)
        .background(style.chrome)
        .overlay(alignment: .top) { style.hairline.frame(height: 1) }
    }

    // MARK: - Actions

    private func startRename(_ file: BoardFile) {
        renameText = file.name
        renamingID = file.id
        Task { @MainActor in renameFocused = true }
    }

    private func commitRename() {
        guard let id = renamingID, let file = model.files.first(where: { $0.id == id }) else { return }
        renamingID = nil
        let name = renameText
        Task { await model.rename(file, to: name) }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let providers = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !providers.isEmpty else { return false }
        let group = DispatchGroup()
        let collected = LockedURLs()
        for provider in providers {
            group.enter()
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    collected.append(url)
                } else if let url = item as? URL {
                    collected.append(url)
                }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            let urls = collected.urls
            Task { @MainActor in await model.add(urls) }
        }
        return true
    }
}

/// Drop providers answer on background threads; this gathers their URLs.
private final class LockedURLs: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [URL] = []
    func append(_ url: URL) { lock.lock(); storage.append(url); lock.unlock() }
    var urls: [URL] { lock.lock(); defer { lock.unlock() }; return storage }
}

/// Arrow keys move through the list; Return opens; Delete removes (after
/// the confirmation alert).
private struct ListKeys: ViewModifier {
    let model: FilesModel
    var isFocused: FocusState<Bool>.Binding
    let onOpen: () -> Void
    let onRemove: () -> Void

    func body(content: Content) -> some View {
        if #available(macOS 14.0, *) {
            content
                .focusable()
                .focusEffectDisabled()
                .focused(isFocused)
                .onMoveCommand { direction in
                    switch direction {
                    case .up: model.moveSelection(by: -1)
                    case .down: model.moveSelection(by: 1)
                    default: break
                    }
                }
                .onKeyPress(.return) { onOpen(); return .handled }
                .onKeyPress(.delete) { onRemove(); return .handled }
                .onKeyPress(.deleteForward) { onRemove(); return .handled }
        } else {
            content
                .focusable()
                .focused(isFocused)
                .onMoveCommand { direction in
                    switch direction {
                    case .up: model.moveSelection(by: -1)
                    case .down: model.moveSelection(by: 1)
                    default: break
                    }
                }
        }
    }
}

// MARK: - Pieces

private struct SidebarToolButton: View {
    let icon: String
    let help: String
    let style: FilesStyle
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13))
                .foregroundColor(style.text)
                .frame(width: 26, height: 24)
                .background(RoundedRectangle(cornerRadius: 5).fill(hovering ? style.hover : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

private struct FileRow: View {
    let file: BoardFile
    let format: FileFormat?
    let isSelected: Bool
    let isOpen: Bool
    let isStriped: Bool
    let isRenaming: Bool
    @Binding var renameText: String
    var renameFocused: FocusState<Bool>.Binding
    let style: FilesStyle
    let onSelect: () -> Void
    let onOpen: () -> Void
    let onStartRename: () -> Void
    let onCommitRename: () -> Void
    let onCancelRename: () -> Void
    let onRemove: () -> Void

    @State private var hovering = false

    private var icon: String { file.kind == .link ? "link" : (format?.systemImage ?? "doc") }
    private var foreground: Color { isSelected ? .white : style.text }
    private var secondary: Color { isSelected ? .white.opacity(0.8) : style.dim }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 12))
                .foregroundColor(isSelected ? .white : (isOpen ? FilesStyle.selection : style.dim))
                .frame(width: 16)
            if isRenaming {
                TextField("Name", text: $renameText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .padding(.horizontal, 4)
                    .background(RoundedRectangle(cornerRadius: 3).fill(Color.white))
                    .foregroundColor(.black)
                    .focused(renameFocused)
                    .onSubmit(onCommitRename)
                    .onExitCommand(perform: onCancelRename)
                    .onChange(of: renameFocused.wrappedValue) { focused in if !focused { onCommitRename() } }
                    .accessibilityLabel("Rename \(file.name)")
            } else {
                Text(file.name)
                    .font(.system(size: 12))
                    .foregroundColor(foreground)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            trailing
        }
        .padding(.horizontal, 8)
        .frame(height: 26)
        .background(isSelected ? FilesStyle.selection : (isStriped ? style.stripe : style.list))
        .contentShape(Rectangle())
        .onTapGesture(count: 2, perform: onOpen)
        .onTapGesture(perform: onSelect)
        .onHover { hovering = $0 }
        .help(file.kind == .link ? "\(file.name) · \(file.url ?? "")" : file.name)
        .contextMenu {
            Button(file.kind == .link ? "Open in Browser" : "Open", action: onOpen)
            Button("Rename…", action: onStartRename)
            Divider()
            Button("Remove…", role: .destructive, action: onRemove)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityLabel(file.kind == .link ? "\(file.name), web link" : "\(file.name), \(format?.label ?? "file")")
        .accessibilityAction(named: "Open", onOpen)
        .accessibilityAction(named: "Rename", onStartRename)
        .accessibilityAction(named: "Remove", onRemove)
    }

    /// The date, swapped for the row's actions while the pointer is over it.
    @ViewBuilder
    private var trailing: some View {
        if isRenaming {
            EmptyView()
        } else if hovering {
            HStack(spacing: 2) {
                rowAction("pencil", "Rename", onStartRename)
                rowAction("trash", "Remove", onRemove)
            }
        } else {
            Text(Self.dateText(file.createdAt))
                .font(.system(size: 11))
                .foregroundColor(secondary)
                .frame(width: 56, alignment: .trailing)
        }
    }

    private func rowAction(_ icon: String, _ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 11)).foregroundColor(foreground).frame(width: 22, height: 20)
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel("\(title) \(file.name)")
    }

    static func dateText(_ date: Date, now: Date = Date()) -> String {
        let sameYear = Calendar.current.isDate(date, equalTo: now, toGranularity: .year)
        return sameYear
            ? date.formatted(.dateTime.month(.abbreviated).day())
            : date.formatted(.dateTime.month(.abbreviated).day().year(.twoDigits))
    }
}

/// Title, type, size or address, and date added of the selected item.
struct FileInfoSection: View {
    let file: BoardFile?
    let style: FilesStyle

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Info")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(style.dim)
                .padding(.horizontal, 10)
                .frame(height: 22, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(style.chrome)
            if let file {
                VStack(alignment: .leading, spacing: 5) {
                    row("Title", file.name)
                    row("Item Type", file.kind == .link ? "Web Link" : (FileFormat(mimeType: file.mimeType)?.label ?? "File"))
                    if file.kind == .link {
                        row("URL", file.url ?? "")
                    } else {
                        row("File Size", FileIdentifier.formatSize(file.sizeBytes))
                    }
                    row("Added", file.createdAt.formatted(date: .abbreviated, time: .shortened))
                }
                .padding(10)
            } else {
                Text("Select an item to see its details.")
                    .font(.system(size: 12))
                    .foregroundColor(style.dim)
                    .padding(10)
            }
        }
        .overlay(alignment: .top) { style.hairline.frame(height: 1) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Item info")
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.system(size: 11))
                .foregroundColor(style.dim)
                .frame(width: 66, alignment: .trailing)
            Text(value)
                .font(.system(size: 12))
                .foregroundColor(style.text)
                .lineLimit(3)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// The thin strip left behind when the sidebar is hidden.
struct FilesRail: View {
    @ObservedObject var model: FilesModel
    let theme: Theme
    let onExpand: () -> Void

    var body: some View {
        let style = FilesStyle(theme: theme)
        VStack(spacing: 4) {
            SidebarToolButton(icon: "sidebar.left", help: "Show files (\(model.files.count))", style: style, action: onExpand)
            SidebarToolButton(icon: "doc.badge.plus", help: "Add files", style: style, action: model.chooseFilesToAdd)
            Spacer()
        }
        .padding(.top, 5)
        .frame(width: 36)
        .background(style.chrome)
        .overlay(alignment: .trailing) { style.hairline.frame(width: 1) }
    }
}
