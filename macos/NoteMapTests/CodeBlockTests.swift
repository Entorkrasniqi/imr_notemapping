import XCTest
import SwiftUI
@testable import NoteMap

private enum Sample {
    static let java = """
    public class Main {
        public static void main(String[] args) {
            System.out.println("Hi"); // greet
        }
    }
    """
    static let python = """
    def total(items):
        result = 0
        for item in items:
            result += item
        return result
    """
    static let javascript = """
    const sum = (a, b) => a + b;
    console.log(sum(1, 2));
    """
    static let typescript = """
    interface User {
      name: string;
      age: number;
    }
    """
    static let swift = """
    func greet(name: String) -> String {
        guard !name.isEmpty else { return "?" }
        return "Hi \\(name)"
    }
    """
    static let cpp = """
    #include <iostream>
    int main() {
        std::cout << "Hi" << std::endl;
    }
    """
    static let c = """
    #include <stdio.h>
    int main(void) {
        printf("Hi\\n");
        return 0;
    }
    """
}

final class CodeDetectorTests: XCTestCase {
    func testRecognisesSnippetsAndTheirLanguage() {
        let cases: [(String, CodeLanguage)] = [
            (Sample.java, .java), (Sample.python, .python), (Sample.javascript, .javascript),
            (Sample.typescript, .typescript), (Sample.swift, .swift), (Sample.cpp, .cpp), (Sample.c, .c),
        ]
        for (code, language) in cases {
            XCTAssertTrue(CodeDetector.looksLikeCode(code), "not seen as code:\n\(code)")
            XCTAssertEqual(CodeDetector.language(of: code), language, code)
        }
    }

    func testRecognisesShortSnippets() {
        for code in [
            #"System.out.println("hi");"#, "const x = 5", "def f(a):", "#include <vector>", "int count = 0;",
            "items.sort();", "i++;", "for x in items:\n    total += x", "{\n  \"a\": 1\n}",
        ] {
            XCTAssertTrue(CodeDetector.looksLikeCode(code), code)
        }
    }

    /// Ordinary notes must stay ordinary notes.
    func testLeavesProseAlone() {
        for text in [
            "Remember to buy milk, eggs and bread.\nCall the dentist on Monday.",
            "Remember: buy milk;",
            "Fruit, e.g. apples;",
            "See the second section (3);",
            "More demand => higher price",
            "for the meeting:\n  bring laptop",
            "# Week 1\n# Week 2",
            "- first point\n- second point\n  - nested point",
            "https://example.com/path?a=1&b=2",
            "Hi Sam,\nThanks (again) for your help.\nBest regards",
            "private lessons (Tuesday)",
            "import duties",
            "Price = 5",
            "1. Intro\n2. Methods (see notes)\n3. Results",
            "Definition: a class is a blueprint; an object is an instance.",
            "",
        ] {
            XCTAssertFalse(CodeDetector.looksLikeCode(text), text)
        }
    }

    private func tokens(_ code: String, _ language: CodeLanguage?) -> [String] {
        CodeHighlighter.tokens(in: code, language: language).map {
            "\($0.token) \((code as NSString).substring(with: $0.range))"
        }
    }

    func testHighlighterFindsTheParts() {
        let java = tokens(Sample.java, .java)
        XCTAssertTrue(java.contains("keyword public"))
        XCTAssertTrue(java.contains("type String"))
        XCTAssertTrue(java.contains("string \"Hi\""))
        XCTAssertTrue(java.contains("comment // greet"))

        XCTAssertEqual(tokens(#"u = "http://x" # a "note""#, .python), [#"string "http://x""#, #"comment # a "note""#])
        XCTAssertEqual(tokens(#""a // b" 42"#, .javascript), [#"string "a // b""#, "number 42"])
        XCTAssertTrue(tokens("#include <stdio.h>", .c).contains("annotation #include"))
        XCTAssertEqual(tokens("\"open\nreturn", .java), ["string \"open", "keyword return"],
                       "an unclosed string stops at the end of its line")
        XCTAssertEqual(tokens("/* never closed", .java), ["comment /* never closed"])
    }
}

/// Drives the editor the way paste and the keyboard do.
@MainActor
final class CodeEditorTests: XCTestCase {
    private var store: BoardStore!
    private var noteID: String!
    private var controller: EditorController!
    private var textView: NoteTextView!
    private var layoutManager: NoteLayoutManager!
    private var window: NSWindow!

    /// Opens a note with the title "Title" and `body` (Tiptap blocks).
    private func open(_ body: [JSONValue] = [NoteContent.emptyParagraph]) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("CodeEditorTests-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let library = try LibraryStore(directory: directory)
        store = BoardStore(board: BoardSummary(id: "board", name: "Test", updatedAt: Date(), noteCount: 0), library: library)
        noteID = store.addNote(centeredAt: .zero)
        store.updateContent(noteID, NoteContent.document(title: "Title", body: .node("doc", content: body)))

        controller = EditorController(note: store.node(noteID)!, store: store, theme: .light)
        let storage = NSTextStorage()
        layoutManager = NoteLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: 600, height: 10_000))
        layoutManager.addTextContainer(container)
        textView = NoteTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 400), textContainer: container)
        textView.isRichText = true
        textView.allowsUndo = true
        // A window gives the text view its undo manager.
        window = NSWindow(contentRect: textView.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = textView
        controller.attach(textView, layoutManager: layoutManager)
    }

    private func paragraph(_ text: String) -> JSONValue {
        .node("paragraph", attrs: ["textAlign": .null],
              content: text.isEmpty ? [] : [.object(["type": .string("text"), "text": .string(text)])])
    }

    private func code(_ text: String, _ language: String) -> JSONValue {
        .node("codeBlock", attrs: ["language": .string(language)],
              content: [.object(["type": .string("text"), "text": .string(text)])])
    }

    private var saved: [JSONValue] { Array(store.node(noteID)!.content!.children.dropFirst()) }
    private var types: [String] { saved.compactMap(\.nodeType) }
    private func text(_ block: JSONValue) -> String { block.children.compactMap { $0["text"]?.stringValue }.joined() }

    /// Runs `action` as one event, with its own undo step, as the app's event
    /// loop would. The test host's run loop never closes a step by itself.
    private func event(_ action: () -> Void) {
        let undo = textView.undoManager!
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        action()
        undo.endUndoGrouping()
    }
    private func press(_ command: Selector) {
        if !controller.textView(textView, doCommandBy: command) { textView.doCommand(by: command) }
    }
    private func pressReturn() { press(#selector(NSResponder.insertNewline(_:))) }
    private func type(_ string: String) { textView.insertText(string, replacementRange: textView.selectedRange()) }
    private func caret(_ location: Int) { textView.setSelectedRange(NSRange(location: location, length: 0)) }

    // MARK: Paste

    func testPastedCodeBecomesACodeBlockAndUndoGivesPlainTextBack() throws {
        try open()
        caret(0)
        event { XCTAssertTrue(controller.pastePlainText(Sample.java)) }
        XCTAssertEqual(types, ["codeBlock"])
        XCTAssertEqual(saved[0].attrs["language"], .string("java"))
        XCTAssertEqual(text(saved[0]), Sample.java, "every space of the indentation is kept")

        textView.undoManager?.undo()
        XCTAssertEqual(Set(types), ["paragraph"], "one undo removes the box, not the pasted text")
        XCTAssertEqual(textView.string, Sample.java)

        textView.undoManager?.undo()
        XCTAssertEqual(textView.string, "", "a second undo removes the paste itself")
    }

    func testUndoAfterAPasteTakesOneStepAtATime() throws {
        try open()
        caret(0)
        event { XCTAssertTrue(controller.pastePlainText(Sample.python)) }
        caret(textView.string.utf16.count)
        event { type("  # done") }

        textView.undoManager?.undo()
        XCTAssertEqual(types, ["codeBlock"], "typing is undone apart from the box")
        XCTAssertEqual(textView.string, Sample.python)
    }

    func testPastedProseStaysText() throws {
        try open()
        caret(0)
        XCTAssertTrue(controller.pastePlainText("Call the dentist.\nBuy milk."))
        XCTAssertEqual(types, ["paragraph", "paragraph"])
    }

    func testAShortSnippetPastedIntoASentenceStaysInIt() throws {
        try open([paragraph("Use  to print")])
        caret(4)
        XCTAssertTrue(controller.pastePlainText("printf(x);"))
        XCTAssertEqual(types, ["paragraph"])
        XCTAssertEqual(text(saved[0]), "Use printf(x); to print")
    }

    func testSeveralLinesPastedMidParagraphGetTheirOwnBlock() throws {
        try open([paragraph("beforeafter")])
        caret(6)
        XCTAssertTrue(controller.pastePlainText(Sample.javascript + "\n"))
        XCTAssertEqual(types, ["paragraph", "codeBlock", "paragraph"])
        XCTAssertEqual(saved.map(text), ["before", Sample.javascript, "after"])
    }

    func testRichPasteFromACodeEditorKeepsTheExactText() throws {
        try open()
        caret(0)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("CodeEditorTests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString(Sample.python, forType: .string)
        pasteboard.setString("<pre style=\"font-family: Menlo\"><b>def</b> total(items): ...</pre>", forType: .html)
        XCTAssertTrue(controller.pasteRichText(from: pasteboard, type: .html))
        XCTAssertEqual(types, ["codeBlock"])
        XCTAssertEqual(text(saved[0]), Sample.python)
        XCTAssertEqual(saved[0].attrs["language"], .string("python"))
    }

    func testPastingIntoCodeAddsLinesToThatBlock() throws {
        try open([code("a = 1", "python")])
        caret(5)
        XCTAssertTrue(controller.pastePlainText("\nb = 2"))
        XCTAssertEqual(types, ["codeBlock"])
        XCTAssertEqual(text(saved[0]), "a = 1\nb = 2")
    }

    // MARK: By hand

    func testTypingAFenceStartsACodeBlock() async throws {
        try open()
        caret(0)
        type("```")
        type(" ")
        // The Markdown shortcuts run just after the keystroke.
        await Snapshot.wait(upTo: 0.3)
        type("x")
        XCTAssertEqual(types, ["codeBlock"])
        XCTAssertEqual(text(saved[0]), "x")
    }

    func testFenceWithLanguageThenReturn() throws {
        try open()
        caret(0)
        type("```java")
        pressReturn()
        type("int x;")
        XCTAssertEqual(types, ["codeBlock"])
        XCTAssertEqual(saved[0].attrs["language"], .string("java"))
        XCTAssertEqual(text(saved[0]), "int x;")
    }

    func testToggleMakesAndRemovesACodeBlock() throws {
        try open([paragraph("alpha"), paragraph("beta")])
        textView.setSelectedRange(NSRange(location: 0, length: textView.string.utf16.count))
        controller.toggleCodeBlock()
        XCTAssertEqual(types, ["codeBlock"])
        XCTAssertEqual(text(saved[0]), "alpha\nbeta")
        XCTAssertTrue(controller.toolbar.codeBlock)
        controller.toggleCodeBlock()
        XCTAssertEqual(types, ["paragraph", "paragraph"])
        XCTAssertFalse(controller.toolbar.codeBlock)
    }

    func testAnImageIsNeverTurnedIntoCode() throws {
        let image = JSONValue.node("image", attrs: ["src": .string("data:image/jpeg;base64,AAAA")])
        try open([paragraph("alpha"), image, paragraph("beta")])
        textView.setSelectedRange(NSRange(location: 0, length: textView.string.utf16.count))
        controller.toggleCodeBlock()
        XCTAssertEqual(types, ["codeBlock", "image", "codeBlock"])
    }

    func testReturnKeepsIndentationAndAThirdReturnLeavesTheBlock() throws {
        try open([code("if x {\n    y()", "swift")])
        caret(textView.string.utf16.count)
        pressReturn()
        type("z()")
        XCTAssertEqual(text(saved[0]), "if x {\n    y()\n    z()")

        // The blank lines carry the indentation; they still count as empty.
        caret(textView.string.utf16.count)
        pressReturn()
        pressReturn()
        pressReturn()
        type("prose")
        XCTAssertEqual(types, ["codeBlock", "paragraph"])
        XCTAssertEqual(text(saved[0]), "if x {\n    y()\n    z()")
        XCTAssertEqual(text(saved[1]), "prose", "no spaces are left in front")
    }

    func testDownArrowAtTheEndAddsAnOrdinaryLine() throws {
        try open([code("a = 1", "python")])
        caret(5)
        press(#selector(NSResponder.moveDown(_:)))
        type("after")
        XCTAssertEqual(types, ["codeBlock", "paragraph"])
        XCTAssertEqual(saved.map(text), ["a = 1", "after"])
    }

    func testTabAndShiftTabIndentByFourSpaces() throws {
        try open([code("a\nb", "swift")])
        textView.setSelectedRange(NSRange(location: 0, length: 3))
        press(#selector(NSResponder.insertTab(_:)))
        XCTAssertEqual(text(saved[0]), "    a\n    b")
        textView.setSelectedRange(NSRange(location: 0, length: textView.string.utf16.count))
        press(#selector(NSResponder.insertBacktab(_:)))
        XCTAssertEqual(text(saved[0]), "a\nb")
    }

    func testTabAtTheEndOfPastedCodeLeavesTheBox() throws {
        try open()
        caret(0)
        XCTAssertTrue(controller.pastePlainText(Sample.java))
        press(#selector(NSResponder.insertTab(_:)))
        type("after")
        XCTAssertEqual(types, ["codeBlock", "paragraph"])
        XCTAssertEqual(saved.map(text), [Sample.java, "after"])
        XCTAssertFalse(controller.toolbar.codeBlock)
    }

    func testTabLeavingABoxGetsALineOfItsOwnAboveTheTextBelow() throws {
        try open([code("a = 1", "python"), paragraph("Done.")])
        caret(5)
        press(#selector(NSResponder.insertTab(_:)))
        type("x")
        XCTAssertEqual(types, ["codeBlock", "paragraph", "paragraph"])
        XCTAssertEqual(saved.map(text), ["a = 1", "x", "Done."])
    }

    func testTabLeavingABoxUsesTheEmptyLineAlreadyThere() throws {
        try open([code("a = 1", "python"), paragraph("")])
        caret(5)
        press(#selector(NSResponder.insertTab(_:)))
        type("x")
        XCTAssertEqual(types, ["codeBlock", "paragraph"])
        XCTAssertEqual(saved.map(text), ["a = 1", "x"])
    }

    func testTabStillIndentsElsewhereInABox() throws {
        // A blank last line, the end of an earlier line, and mid-line.
        try open([code("if x:\n    ", "python")])
        caret(10)
        press(#selector(NSResponder.insertTab(_:)))
        XCTAssertEqual(text(saved[0]), "if x:\n        ")
        caret(5)
        press(#selector(NSResponder.insertTab(_:)))
        XCTAssertEqual(text(saved[0]), "if x:    \n        ")
        caret(0)
        press(#selector(NSResponder.insertTab(_:)))
        XCTAssertEqual(text(saved[0]), "    if x:    \n        ")
        XCTAssertEqual(types, ["codeBlock"])
    }

    func testBackspaceRemovesAnEmptyCodeBlock() throws {
        try open([paragraph("a")])
        caret(1)
        pressReturn()
        controller.toggleCodeBlock()
        XCTAssertEqual(types, ["paragraph", "codeBlock"])
        press(#selector(NSResponder.deleteBackward(_:)))
        XCTAssertEqual(types, ["paragraph", "paragraph"])
    }

    func testFormattingDoesNotApplyInsideCode() throws {
        try open([paragraph("plain"), code("x = 1", "python")])
        textView.setSelectedRange(NSRange(location: 0, length: textView.string.utf16.count))
        controller.toggleBold()
        XCTAssertNotNil(saved[0].children[0]["marks"])
        XCTAssertNil(saved[1].children[0]["marks"])
    }

    func testChangingTheLanguageAndKeepingItOnSave() throws {
        try open([code("x = 1", "python")])
        caret(0)
        XCTAssertEqual(controller.toolbar.codeLanguage, .python)
        controller.setCodeLanguage(.swift)
        XCTAssertEqual(saved[0].attrs["language"], .string("swift"))
        controller.setCodeLanguage(nil)
        XCTAssertEqual(saved[0].attrs["language"], .null)
    }

    // MARK: Layout

    /// The box holds the code and leaves the text around it outside.
    func testBoxSurroundsTheCodeOnly() throws {
        try open([paragraph("Before the code"), code(Sample.java, "java"), paragraph("After the code")])
        layoutManager.ensureLayout(for: textView.textContainer!)
        let boxes = layoutManager.codeBoxes()
        XCTAssertEqual(boxes.count, 1)
        let box = try XCTUnwrap(boxes.first)

        func letters(of word: String) -> (top: CGFloat, bottom: CGFloat) {
            let character = (textView.string as NSString).range(of: word).location
            let glyph = layoutManager.glyphIndexForCharacter(at: character)
            let line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let baseline = line.minY + layoutManager.location(forGlyphAt: glyph).y
            let font = textView.textStorage!.attribute(.font, at: character, effectiveRange: nil) as! NSFont
            return (baseline - font.ascender, baseline - font.descender)
        }
        XCTAssertLessThan(letters(of: "Before").bottom, box.minY, "the line above is outside the box")
        XCTAssertGreaterThan(letters(of: "public class").top, box.minY)
        XCTAssertGreaterThan(letters(of: "After").top, box.maxY, "the line below is outside the box")
        XCTAssertGreaterThan(box.width, 500)
    }

    // MARK: Pictures

    /// Draws a note with code in every theme; the PNGs are worth a look.
    func testCodeDrawsInEveryTheme() async throws {
        for theme in Theme.allCases {
            try open([paragraph("A loop in Java:"), code(Sample.java, "java"), paragraph("And in Python:"),
                      code(Sample.python, "python"), paragraph("Done.")])
            let drawing = EditorController(note: store.node(noteID)!, store: store, theme: theme)
            let view = RichTextEditorView(controller: drawing).background(theme.palette.editorBackground.swiftUI)
            let rep = await Snapshot.render(view, size: CGSize(width: 640, height: 520), name: "code-\(theme.rawValue)",
                                            theme: theme, settle: 1)
            let seen = Snapshot.recognizedText(in: rep)
            XCTAssertTrue(seen.contains("System.out.println"), "\(theme): saw \(seen)")
            XCTAssertTrue(seen.contains("And in Python"), "\(theme): saw \(seen)")

            // The syntax colors really reach the screen: every theme draws
            // keywords purple or pink — red and blue well above green. (Exact
            // values shift with color management.)
            var matches = 0
            for y in 0..<rep.pixelsHigh {
                for x in 0..<rep.pixelsWide {
                    guard let pixel = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    if pixel.redComponent - pixel.greenComponent > 0.15,
                       pixel.blueComponent - pixel.greenComponent > 0.08 { matches += 1 }
                }
            }
            XCTAssertGreaterThan(matches, 20, "\(theme): no syntax color on screen")
        }
    }
}
