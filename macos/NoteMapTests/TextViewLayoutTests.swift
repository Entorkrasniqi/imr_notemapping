import XCTest
import SwiftUI
@testable import NoteMap

/// Regression: the text view used to end up wider than its pane (960 pt in a
/// 560 pt window), so lines ran off the edge and the left margin vanished.
///
/// What must hold is that the text view is exactly as wide as the *visible*
/// area. That is the pane, minus the scroll bar when macOS shows classic
/// always-visible bars (a Mac with a mouse, or a CI runner) — so the test
/// sets the style itself and checks both, instead of depending on the
/// machine's setting.
@MainActor
final class TextViewLayoutTests: XCTestCase {
    private func measure(
        columnWidth: CGFloat?, paneWidth: CGFloat, scrollerStyle: NSScroller.Style
    ) async throws -> (text: NSView, clip: NSClipView, container: CGSize, inset: CGFloat) {
        // Long enough to overflow the pane at every width tested; if it fit, a
        // classic scroll bar would auto-hide and take no space, and the
        // expected visible width below would be wrong.
        let long = NSAttributedString(string: String(repeating: "word ", count: 6000), attributes: [.font: NSFont.systemFont(ofSize: 14)])
        let presented = Snapshot.present(ReadOnlyTextView(text: long, background: .white, columnWidth: columnWidth), size: CGSize(width: paneWidth, height: 600), visible: true)
        defer { presented.close() }
        await Snapshot.wait(upTo: 0.8)
        let scroll = try XCTUnwrap(Snapshot.allSubviews(of: presented.host).compactMap { $0 as? NSScrollView }.first)
        scroll.scrollerStyle = scrollerStyle
        await Snapshot.wait(upTo: 0.5)
        let textView = try XCTUnwrap(scroll.documentView as? ReaderTextView)
        return (textView, scroll.contentView, textView.textContainer?.size ?? .zero, textView.textContainerInset.width)
    }

    func testTextIsExactlyAsWideAsTheVisibleArea() async throws {
        for style in [NSScroller.Style.overlay, .legacy] {
            let bar = style == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
            let kind = style == .legacy ? "classic" : "overlay"
            for pane in [320, 560, 900, 1400] as [CGFloat] {
                let label = "pane \(pane), \(kind) scroll bars"
                let visible = pane - bar

                let plain = try await measure(columnWidth: nil, paneWidth: pane, scrollerStyle: style)
                XCTAssertEqual(plain.clip.bounds.width, visible, accuracy: 1, "\(label): visible width")
                XCTAssertEqual(plain.text.frame.width, visible, accuracy: 1, "\(label): text view width")
                XCTAssertEqual(plain.clip.bounds.origin.x, 0, "\(label): never scrolled sideways")
                XCTAssertEqual(plain.inset, 24, "\(label): a fixed margin when there is no column")
                XCTAssertLessThanOrEqual(plain.container.width + 2 * plain.inset, visible + 1, "\(label): lines wrap inside the pane")

                let column = try await measure(columnWidth: 760, paneWidth: pane, scrollerStyle: style)
                XCTAssertEqual(column.text.frame.width, visible, accuracy: 1, "\(label): column text view width")
                XCTAssertLessThanOrEqual(column.container.width, 760 + 1, "\(label): the column never gets wider than asked")
                XCTAssertLessThanOrEqual(column.container.width + 2 * column.inset, visible + 1, "\(label): the column fits the pane")
                if visible > 800 { XCTAssertGreaterThan(column.inset, 24, "\(label): a wide pane centres the column") }
            }
        }
    }
}
