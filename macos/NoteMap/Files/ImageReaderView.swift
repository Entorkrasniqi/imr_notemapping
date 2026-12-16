import SwiftUI
import AppKit

/// An image, fitted to the pane by default, with zoom buttons.
struct ImageReaderView: View {
    let url: URL
    let style: FilesStyle
    @State private var image: NSImage?
    @State private var failed = false
    /// `nil` means "fit to the pane".
    @State private var zoom: CGFloat?

    var body: some View {
        if failed {
            ReaderMessage(title: "This image can't be opened", detail: "The file may be damaged.", url: url, style: style)
        } else if let image {
            let size = Self.pixelSize(of: image)
            VStack(spacing: 0) {
                GeometryReader { geometry in
                    let fit = Self.fitScale(content: size, container: geometry.size)
                    let scale = zoom ?? fit
                    VStack(spacing: 0) {
                        toolbar(scale: scale, fit: fit)
                        ScrollView([.horizontal, .vertical]) {
                            Image(nsImage: image)
                                .resizable()
                                .interpolation(.high)
                                .frame(width: size.width * scale, height: size.height * scale)
                                .frame(minWidth: geometry.size.width, minHeight: geometry.size.height - 30)
                                .accessibilityLabel(url.deletingPathExtension().lastPathComponent)
                        }
                    }
                }
            }
        } else {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity).task { load() }
        }
    }

    private func toolbar(scale: CGFloat, fit: CGFloat) -> some View {
        ReaderToolbar(style: style) {
            Text("\(Int((scale * 100).rounded()))%").font(.system(size: 12).monospacedDigit()).foregroundColor(style.dim)
            Spacer()
            ReaderToolButton(icon: "minus.magnifyingglass", help: "Zoom out", style: style) { zoom = max(scale / 1.25, 0.05) }
            ReaderToolButton(icon: "plus.magnifyingglass", help: "Zoom in", style: style) { zoom = min(scale * 1.25, 8) }
            ReaderToolButton(icon: "arrow.up.left.and.arrow.down.right", help: "Fit to pane", style: style) { zoom = nil }
            ReaderToolButton(icon: "1.magnifyingglass", help: "Actual size", style: style) { zoom = 1 }
        }
    }

    private func load() {
        if let loaded = NSImage(contentsOf: url), loaded.isValid { image = loaded } else { failed = true }
    }

    /// The image's size in pixels — `NSImage.size` is in points, which a
    /// photo's DPI setting can shrink or stretch.
    static func pixelSize(of image: NSImage) -> CGSize {
        if let rep = image.representations.max(by: { $0.pixelsWide < $1.pixelsWide }), rep.pixelsWide > 0, rep.pixelsHigh > 0 {
            return CGSize(width: rep.pixelsWide, height: rep.pixelsHigh)
        }
        return image.size
    }

    /// Never scales *up* when fitting: a small icon stays small.
    static func fitScale(content: CGSize, container: CGSize) -> CGFloat {
        guard content.width > 0, content.height > 0 else { return 1 }
        let available = CGSize(width: max(container.width - 2, 1), height: max(container.height - 32, 1))
        return min(available.width / content.width, available.height / content.height, 1)
    }
}
