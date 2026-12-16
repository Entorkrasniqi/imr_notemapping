import SwiftUI
import AppKit

/// The pane beside the board where open files are read: a strip of tabs
/// over the viewer for the front one.
///
/// Every open tab stays alive (the hidden ones are just invisible), so a PDF
/// keeps its page and zoom when you switch away and back.
struct ReaderPane: View {
    @ObservedObject var model: FilesModel
    let theme: Theme

    var body: some View {
        let style = FilesStyle(theme: theme)
        VStack(spacing: 0) {
            tabStrip(style)
            ZStack {
                ForEach(model.openFiles) { file in
                    let isFront = file.id == model.activeID
                    ReaderContent(file: file, url: model.fileURL(file), format: model.format(of: file), style: style)
                        .opacity(isFront ? 1 : 0)
                        .allowsHitTesting(isFront)
                        .accessibilityHidden(!isFront)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(style.list)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Reader")
    }

    private func tabStrip(_ style: FilesStyle) -> some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(model.openFiles) { file in
                        ReaderTab(
                            file: file, format: model.format(of: file), isFront: file.id == model.activeID, style: style,
                            onSelect: { model.activate(file.id) }, onClose: { model.closeTab(file.id) }
                        )
                    }
                }
            }
            Spacer(minLength: 0)
            Button { model.closeReader() } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundColor(style.dim).frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .help("Close the reader")
            .accessibilityLabel("Close the reader")
        }
        .frame(height: 34)
        .background(style.chrome)
        .overlay(alignment: .bottom) { style.hairline.frame(height: 1) }
    }
}

private struct ReaderTab: View {
    let file: BoardFile
    let format: FileFormat?
    let isFront: Bool
    let style: FilesStyle
    let onSelect: () -> Void
    let onClose: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: format?.systemImage ?? "doc").font(.system(size: 11)).foregroundColor(style.dim)
            Text(file.name).font(.system(size: 12)).foregroundColor(style.text).lineLimit(1).frame(maxWidth: 150, alignment: .leading)
            Button(action: onClose) {
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundColor(style.dim)
                    .frame(width: 16, height: 16)
                    .background(Circle().fill(hovering ? style.hover : .clear))
            }
            .buttonStyle(.plain)
            .help("Close tab")
            .accessibilityLabel("Close \(file.name)")
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(isFront ? style.list : .clear)
        .overlay(alignment: .top) { (isFront ? FilesStyle.selection : .clear).frame(height: 2) }
        .overlay(alignment: .trailing) { style.hairline.frame(width: 1) }
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isFront ? [.isButton, .isSelected] : .isButton)
        .accessibilityLabel(file.name)
        .accessibilityAction(named: "Close", onClose)
    }
}

/// Picks the viewer for a file's format.
struct ReaderContent: View {
    let file: BoardFile
    let url: URL?
    let format: FileFormat?
    let style: FilesStyle

    var body: some View {
        if let url, let format, FileManager.default.fileExists(atPath: url.path) {
            switch format {
            case .pdf: PDFReaderView(url: url, style: style)
            case .image: ImageReaderView(url: url, style: style)
            case .text: TextReaderView(url: url, isMarkdown: false, style: style)
            case .markdown: TextReaderView(url: url, isMarkdown: true, style: style)
            case .word: WordReaderView(url: url, style: style)
            case .powerpoint: PowerPointReaderView(url: url, style: style)
            case .epub: EpubReaderView(fileID: file.id, url: url, style: style)
            }
        } else {
            ReaderMessage(
                title: "This file is missing",
                detail: "ScriptumOS can't find its stored copy of “\(file.name)”. Remove it from the list and add it again.",
                url: nil, style: style
            )
        }
    }
}

/// A centered message in the reader, with an escape hatch to the default app.
struct ReaderMessage: View {
    let title: String
    let detail: String
    let url: URL?
    let style: FilesStyle

    var body: some View {
        VStack(spacing: 8) {
            Text(title).font(.system(size: 14, weight: .semibold)).foregroundColor(style.text)
            Text(detail).font(.system(size: 12)).foregroundColor(style.dim).multilineTextAlignment(.center).frame(maxWidth: 360)
            if let url {
                Button("Open in Default App") { NSWorkspace.shared.open(url) }.controlSize(.small)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(style.list)
    }
}

/// A thin row of controls above a viewer.
struct ReaderToolbar<Content: View>: View {
    let style: FilesStyle
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: 6) { content() }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .frame(maxWidth: .infinity)
            .background(style.chrome)
            .overlay(alignment: .bottom) { style.hairline.frame(height: 1) }
    }
}

struct ReaderToolButton: View {
    let icon: String
    let help: String
    let style: FilesStyle
    var isDisabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 12)).foregroundColor(style.text).frame(width: 24, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isDisabled ? 0.35 : 1)
        .disabled(isDisabled)
        .help(help)
        .accessibilityLabel(help)
    }
}
