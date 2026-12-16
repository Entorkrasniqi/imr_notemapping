import XCTest
import SwiftUI
@testable import NoteMap

/// Regression: the text view used to end up wider than its pane (960 pt in a
/// 560 pt window), so lines ran off the edge and the left margin vanished.
@MainActor
final class TextViewLayoutTests: XCTestCase {
    private func measure(columnWidth: CGFloat?, paneWidth: CGFloat) async throws -> (text: NSView, clip: NSClipView, container: CGSize, inset: CGFloat) {
        let long = NSAttributedString(string: String(repeating: "word ", count: 400), attributes: [.font: NSFont.systemFont(ofSize: 14)])
        let presented = Snapshot.present(ReadOnlyTextView(text: long, background: .white, columnWidth: columnWidth), size: CGSize(width: paneWidth, height: 600), visible: true)
        defer { presented.close() }
        await Snapshot.wait(upTo: 0.8)
        let scroll = try XCTUnwrap(Snapshot.allSubviews(of: presented.host).compactMap { $0 as? NSScrollView }.first)
        let textView = try XCTUnwrap(scroll.documentView as? ReaderTextView)
        return (textView, scroll.contentView, textView.textContainer?.size ?? .zero, textView.textContainerInset.width)
    }

    func testTextIsExactlyAsWideAsThePane() async throws {
        for pane in [320, 560, 900, 1400] as [CGFloat] {
            let plain = try await measure(columnWidth: nil, paneWidth: pane)
            XCTAssertEqual(plain.text.frame.width, pane, accuracy: 1, "pane \(pane): text view width")
            XCTAssertEqual(plain.clip.bounds.origin.x, 0, "pane \(pane): never scrolled sideways")
            XCTAssertEqual(plain.inset, 24, "pane \(pane): a fixed margin when there is no column")
            XCTAssertLessThanOrEqual(plain.container.width + 2 * plain.inset, pane + 1, "pane \(pane): lines wrap inside the pane")

            let column = try await measure(columnWidth: 760, paneWidth: pane)
            XCTAssertEqual(column.text.frame.width, pane, accuracy: 1)
            XCTAssertLessThanOrEqual(column.container.width, 760 + 1, "the column never gets wider than asked")
            XCTAssertLessThanOrEqual(column.container.width + 2 * column.inset, pane + 1, "pane \(pane): the column fits the pane")
            if pane > 800 { XCTAssertGreaterThan(column.inset, 24, "a wide pane centres the column") }
        }
    }
}
