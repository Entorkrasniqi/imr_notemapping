import SwiftUI
import AppKit

/// Reads `KEY=value` lines from a `.env.local`-style file.
enum EnvFile {
    static func parse(_ text: String) -> [String: String] {
        var values: [String: String] = [:]
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#"), let equals = line.firstIndex(of: "=") else { continue }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces)
            var value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, let first = value.first, first == "\"" || first == "'", value.last == first {
                value = String(value.dropFirst().dropLast())
            }
            values[key] = value
        }
        return values
    }
}

@MainActor
final class ImportModel: ObservableObject {
    @Published var url = ""
    @Published var anonKey = ""
    @Published var email = ""
    @Published var password = ""
    @Published private(set) var log: [String] = []
    @Published private(set) var isRunning = false
    @Published private(set) var summary: ImportSummary?
    @Published private(set) var errorMessage: String?

    private let library: LibraryStore
    private let onFinished: () -> Void
    private var task: Task<Void, Never>?

    init(library: LibraryStore, onFinished: @escaping () -> Void) {
        self.library = library
        self.onFinished = onFinished
    }

    var canStart: Bool {
        !isRunning && baseURL != nil && !anonKey.trimmed.isEmpty && !email.trimmed.isEmpty && !password.isEmpty
    }

    private var baseURL: URL? {
        guard let url = URL(string: self.url.trimmed), ["http", "https"].contains(url.scheme), url.host != nil else { return nil }
        return url
    }

    func loadEnvFile(at fileURL: URL) {
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else {
            errorMessage = "Couldn't read that file."
            return
        }
        let values = EnvFile.parse(text)
        guard let url = values["NEXT_PUBLIC_SUPABASE_URL"], let key = values["NEXT_PUBLIC_SUPABASE_ANON_KEY"] else {
            errorMessage = "That file doesn't contain NEXT_PUBLIC_SUPABASE_URL and NEXT_PUBLIC_SUPABASE_ANON_KEY."
            return
        }
        self.url = url
        anonKey = key
        errorMessage = nil
    }

    func start() {
        guard canStart, let baseURL else { return }
        let source = SupabaseSource(baseURL: baseURL, anonKey: anonKey.trimmed)
        let email = self.email.trimmed
        let password = self.password
        isRunning = true
        errorMessage = nil
        summary = nil
        log = []
        let library = self.library
        task = Task {
            do {
                log.append("Signing in…")
                try await source.signIn(email: email, password: password)
                let result = try await SupabaseImporter.run(source: source, library: library) { line in
                    Task { @MainActor in self.log.append(line) }
                }
                summary = result
            } catch is CancellationError {
                errorMessage = "Cancelled. What was copied so far is kept; run the import again to continue."
            } catch {
                errorMessage = error.localizedDescription
            }
            await source.signOut()
            self.password = ""
            isRunning = false
            onFinished()
        }
    }

    func cancel() {
        task?.cancel()
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// "Import from Supabase…" — a one-time copy of the boards you made in the
/// old web app into this Mac.
struct ImportView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model: ImportModel

    init(library: LibraryStore, onFinished: @escaping () -> Void = {}) {
        _model = StateObject(wrappedValue: ImportModel(library: library, onFinished: onFinished))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Import from Supabase")
                .font(.headline)
            Text("Copies the boards, notes, arrows and files from your old online account onto this Mac. Nothing online is changed or deleted, and it's safe to run again: boards already here are skipped.")
                .font(.callout)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 8) {
                Button("Fill in from the web app's .env.local…", action: chooseEnvFile)
                    .disabled(model.isRunning)
                TextField("Supabase URL", text: $model.url)
                TextField("Anon (public) key", text: $model.anonKey)
                TextField("Email", text: $model.email)
                SecureField("Password", text: $model.password)
            }
            .textFieldStyle(.roundedBorder)
            .disabled(model.isRunning)

            if !model.log.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView {
                        Text(model.log.joined(separator: "\n"))
                            .font(.system(size: 11, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                            .id("end")
                    }
                    .frame(height: 140)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.05)))
                    .onChange(of: model.log.count) { _ in proxy.scrollTo("end", anchor: .bottom) }
                }
            }

            if let summary = model.summary { SummaryView(summary: summary) }
            if let message = model.errorMessage {
                Text(message).font(.callout).foregroundColor(.red).fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                if model.isRunning {
                    Button("Cancel") { model.cancel() }
                } else {
                    Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button(model.summary == nil ? "Import" : "Import again") { model.start() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!model.canStart)
                }
            }
        }
        .padding(20)
        .frame(width: 520)
    }

    private func chooseEnvFile() {
        let panel = NSOpenPanel()
        panel.message = "Choose the web app's .env.local"
        panel.showsHiddenFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { model.loadEnvFile(at: url) }
    }
}

private struct SummaryView: View {
    let summary: ImportSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(headline, systemImage: summary.isClean ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundColor(summary.isClean ? .green : .orange)
                .font(.callout.weight(.semibold))
            Text("\(summary.boardsImported) boards, \(summary.notes) notes, \(summary.arrows) arrows, \(summary.filesImported) files and links copied"
                 + (summary.boardsSkipped > 0 ? "; \(summary.boardsSkipped) already here." : "."))
                .font(.callout)
            ForEach(summary.mismatches, id: \.self) { Text("Counts differ for “\($0)”.").font(.callout).foregroundColor(.orange) }
            ForEach(summary.fileProblems, id: \.self) { Text($0).font(.callout).foregroundColor(.orange) }
        }
    }

    private var headline: String {
        summary.isClean ? "Import finished — everything was copied and checked." : "Import finished with problems."
    }
}
