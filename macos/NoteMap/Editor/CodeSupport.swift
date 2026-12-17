import AppKit

// Code blocks in notes: which language a snippet is, whether pasted text is
// code at all, and how to colour it. A note only ever stores the plain text
// and the language name (Tiptap's `codeBlock`); colours are display-only.

/// The languages a code block can be labelled with. The raw value is what's
/// stored in the note's `language` attribute.
enum CodeLanguage: String, CaseIterable {
    case java, python, javascript, typescript, swift, cpp, c

    var label: String {
        switch self {
        case .java: return "Java"
        case .python: return "Python"
        case .javascript: return "JavaScript"
        case .typescript: return "TypeScript"
        case .swift: return "Swift"
        case .cpp: return "C++"
        case .c: return "C"
        }
    }

    /// Accepts a stored value or a common short name, as typed after ```.
    init?(name: String?) {
        switch name?.lowercased() {
        case "java": self = .java
        case "python", "py": self = .python
        case "javascript", "js", "jsx": self = .javascript
        case "typescript", "ts", "tsx": self = .typescript
        case "swift": self = .swift
        case "cpp", "c++", "cc", "cxx": self = .cpp
        case "c", "h": self = .c
        default: return nil
        }
    }
}

private struct Pattern {
    private let regex: NSRegularExpression

    init(_ pattern: String) {
        // The patterns are literals below; a bad one is a programming error.
        regex = try! NSRegularExpression(pattern: pattern)
    }

    func matches(_ string: String) -> Bool {
        regex.firstMatch(in: string, range: NSRange(location: 0, length: string.utf16.count)) != nil
    }
}

/// Guesses whether pasted text is code, and in which language. Deliberately
/// wary: boxing ordinary prose is more annoying than missing a snippet,
/// which takes one click to fix.
enum CodeDetector {
    /// Text longer than this is left alone rather than scanned on paste.
    private static let maxLength = 200_000

    /// Something only code does; one of these has to be present.
    private static let strong: [Pattern] = [
        // Ends a statement and assigns, calls `name(…)`, indexes or counts —
        // "e.g. apples;" and "section (3);" do none of those.
        Pattern(#"(=|\w\(.*\)|\w\[.*\]|\+\+|--).*;\s*(//.*)?$"#),
        Pattern(#"^\s*(int|long|float|double|char|boolean|bool|void|String|return|import|package|break|continue|var|let|const)\b[^;]*;\s*(//.*)?$"#),
        Pattern(#"\{\s*(//.*)?$"#),
        Pattern(#"^\s*[}\])]+[;,)]?\s*$"#),
        Pattern(#"^\s*(public|private|protected|internal|fileprivate)\s+(static\s+|final\s+|abstract\s+|override\s+)*(class|struct|interface|enum|record|void|int|long|double|boolean|String|func|var|let)\b"#),
        Pattern(#"^\s*def\s+\w+\s*\(.*\)\s*(->\s*[\w\[\], .]+)?:\s*(#.*)?$"#),
        Pattern(#"^\s*class\s+\w+\s*(\([\w., ]*\))?\s*:\s*$"#),
        Pattern(#"^\s*from\s+[\w.]+\s+import\s+[\w*, ()]+$"#),
        Pattern(#"^\s*import\s+([A-Za-z_]\w*(\.[\w*]+)+;?|\w+;|(os|sys|re|json|math|random|time|datetime|numpy|pandas|SwiftUI|Foundation|AppKit|UIKit|XCTest)(\s+as\s+\w+)?)\s*$"#),
        Pattern(#"^\s*import\s+.+\s+from\s+['"].+['"];?\s*$"#),
        Pattern(##"^\s*#include\s*[<"].+[>"]"##),
        Pattern(#"^\s*(export\s+)?(async\s+)?function\s*\*?\s*\w*\s*\("#),
        Pattern(#"^\s*(override\s+|static\s+|private\s+|public\s+)?func\s+\w+.*\("#),
        Pattern(#"^\s*(const|let|var)\s+[\w\[\]{}, ]+(\s*:\s*[\w<>\[\]?.]+)?\s*=\s*\S"#),
        Pattern(#"^\s*(System\.(out|err)\.\w+\s*\(|console\.\w+\s*\(|printf\s*\(|std::\w+|cout\s*<<|print\(.*\)\s*$)"#),
        Pattern(#"^\s*(\}\s*)?(if|while|for|switch|else if)\s*\(.*\)\s*\{?\s*$"#),
        Pattern(#"\)\s*=>"#),
        Pattern(##"^#!\s*/"##),
    ]

    /// Common in code but also in ordinary notes; these only add weight.
    private static let weak: [Pattern] = [
        Pattern(#"^(\t| {2,})\S"#),
        Pattern(##"^\s*(//|/\*|\*/|\*\s|#)"##),
        Pattern(#"^\s*@\w+(\(.*\))?\s*$"#),
        Pattern(#"^\s*[\w.\[\]]+\s*[+\-*/]?=\s*[^=\s].*$"#),
        Pattern(#"^\s*[\w.]+\([^)]*\)\s*$"#),
        Pattern(#"^\s*(return|break|continue|pass|raise|else)\b"#),
        Pattern(#"^\s*(if|for|while|def|class|elif|else|try|except|with)\b.*:\s*$"#),
        Pattern(#"[;{}]\s*$"#),
    ]

    private static let pythonHeader = Pattern(
        #"^\s*(for\s+\w+(\s*,\s*\w+)*\s+in\s+.+|while\s+.+|if\s+.+|elif\s+.+|else|try|except\b.*|finally|with\s+.+\s+as\s+\w+)\s*:\s*(#.*)?$"#)
    private static let pythonBody = Pattern(#"[=()\[\]]|^\s*(return|break|continue|pass|raise|yield)\b"#)

    static func looksLikeCode(_ text: String) -> Bool {
        guard text.utf16.count <= maxLength else { return false }
        let lines = text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !lines.isEmpty else { return false }

        var strongLines = 0
        var codeLines = 0
        for (index, line) in lines.enumerated() {
            let next = index + 1 < lines.count ? lines[index + 1] : nil
            if strong.contains(where: { $0.matches(line) }) || opensPythonBlock(line, next: next) {
                strongLines += 1
                codeLines += 1
            } else if weak.contains(where: { $0.matches(line) }) {
                codeLines += 1
            }
        }
        if lines.count == 1 { return strongLines == 1 }
        return strongLines > 0 && Double(codeLines) >= 0.6 * Double(lines.count)
    }

    /// `for x in items:` followed by an indented statement.
    private static func opensPythonBlock(_ line: String, next: String?) -> Bool {
        guard let next, pythonHeader.matches(line), pythonBody.matches(next) else { return false }
        func indent(_ string: String) -> Int { string.prefix { $0 == " " || $0 == "\t" }.count }
        return indent(next) > indent(line)
    }

    /// Telling signs per language, with how much each one says.
    private static let signs: [CodeLanguage: [(Pattern, Int)]] = [
        .java: [
            (Pattern(#"\bpublic\s+(static\s+)?(final\s+)?(class|void|interface|enum|record)\b"#), 3),
            (Pattern(#"\bSystem\.(out|err)\."#), 4), (Pattern(#"@Override"#), 3),
            (Pattern(#"\bString(\[\])?\s+\w+"#), 2), (Pattern(#"\bimport\s+java[x]?\."#), 5),
            (Pattern(#"\b(private|protected)\s+(static\s+)?(final\s+)?[A-Z]\w*"#), 2),
            (Pattern(#"\bthrows\s+\w+"#), 3), (Pattern(#"\bnew\s+[A-Z]\w*(<.*>)?\s*\("#), 1),
        ],
        .python: [
            (Pattern(#"^\s*def\s+\w+\s*\("#), 4), (Pattern(#"^\s*(from\s+[\w.]+\s+import\b|import\s+\w+\s*$)"#), 2),
            (Pattern(#"\belif\b"#), 4), (Pattern(#"\bself\b"#), 3), (Pattern(#"__\w+__"#), 3),
            (Pattern(#"^\s*print\("#), 2), (Pattern(#"^\s*(if|for|while|else|try|except|with)\b[^{]*:\s*$"#), 2),
            (Pattern(#"\b(None|True|False)\b"#), 2),
        ],
        .javascript: [
            (Pattern(#"\bconsole\."#), 4), (Pattern(#"\bfunction\b"#), 2), (Pattern(#"===|!=="#), 3),
            (Pattern(#"=>"#), 2), (Pattern(#"\b(const|let)\s+[\w\[{]"#), 2), (Pattern(#"\brequire\("#), 3),
            (Pattern(#"\bexport\s+(default|const|function)\b"#), 3), (Pattern(#"\bimport\s+.*\bfrom\s+['"]"#), 3),
            (Pattern(#"\bdocument\."#), 3),
        ],
        .swift: [
            (Pattern(#"\bfunc\s+\w+"#), 4), (Pattern(#"\bguard\b.*\belse\b"#), 4), (Pattern(#"\bif\s+let\b"#), 4),
            (Pattern(#"^\s*import\s+(SwiftUI|Foundation|AppKit|UIKit|XCTest)\b"#), 5),
            (Pattern(#"->\s*[A-Z\[]"#), 2), (Pattern(#"@(State|Published|MainActor|Binding|objc)\b"#), 4),
            (Pattern(#"\bvar\s+\w+\s*:\s*[A-Z\[]"#), 3), (Pattern(#"\blet\s+\w+\s*:\s*[A-Z\[]"#), 3),
        ],
        .cpp: [
            (Pattern(##"#include\s*<\w+>"##), 3), (Pattern(#"\bstd::"#), 5), (Pattern(#"\b(cout|cin)\b"#), 4),
            (Pattern(#"\btemplate\s*<"#), 4), (Pattern(#"^\s*(public|private|protected):\s*$"#), 3),
            (Pattern(#"\bnullptr\b"#), 4), (Pattern(#"\busing\s+namespace\b"#), 5),
        ],
        .c: [
            (Pattern(##"#include\s*[<"]\w+\.h[>"]"##), 4), (Pattern(#"\bprintf\s*\("#), 2),
            (Pattern(#"\bscanf\s*\("#), 4), (Pattern(#"\bmalloc\s*\("#), 4),
            (Pattern(#"\bint\s+main\s*\((void)?\)"#), 2), (Pattern(#"\btypedef\b"#), 3),
        ],
    ]

    /// Only TypeScript has these; with them, JavaScript-looking code is TypeScript.
    private static let typeScriptSigns: [(Pattern, Int)] = [
        (Pattern(#"[\w)?]\s*:\s*(string|number|boolean|void)\b"#), 3),
        (Pattern(#"^\s*(export\s+)?type\s+\w+(<.*>)?\s*="#), 3),
        (Pattern(#"^\s*(export\s+)?interface\s+\w+.*\{"#), 1),
    ]

    /// `nil` when nothing points clearly at one language.
    static func language(of text: String) -> CodeLanguage? {
        let lines = String(text.prefix(maxLength)).components(separatedBy: "\n")
        func score(_ signs: [(Pattern, Int)]) -> Int {
            signs.reduce(0) { total, sign in
                lines.contains(where: { sign.0.matches($0) }) ? total + sign.1 : total
            }
        }
        var scores = signs.mapValues(score)
        let typed = score(typeScriptSigns)
        if typed > 0 { scores[.typescript] = typed + (scores[.javascript] ?? 0) }

        // Ties go to the earlier case, so the answer never depends on
        // dictionary order.
        var best: (CodeLanguage, Int)?
        for language in CodeLanguage.allCases {
            let value = scores[language] ?? 0
            if value >= 2, value > (best?.1 ?? 0) { best = (language, value) }
        }
        return best?.0
    }
}

enum CodeToken {
    case keyword, type, string, comment, number, annotation
}

/// A small scanner, enough to make code readable: comments, strings,
/// numbers, keywords, type names and annotations. Not a parser.
enum CodeHighlighter {
    private static func words(_ list: String) -> Set<String> { Set(list.split(separator: " ").map(String.init)) }

    private static let javaScriptKeywords = words("async await break case catch class const continue debugger default delete do else export extends false finally for from function get if import in instanceof let new null of return set static super switch this throw true try typeof undefined var void while yield as")

    private static let keywords: [CodeLanguage: Set<String>] = [
        .java: words("abstract assert boolean break byte case catch char class continue default do double else enum extends false final finally float for if implements import instanceof int interface long native new null package permits private protected public record return sealed short static super switch synchronized this throw throws transient true try var void volatile while yield"),
        .python: words("False None True and as assert async await break case class continue def del elif else except finally for from global if import in is lambda match nonlocal not or pass raise return self try while with yield"),
        .javascript: javaScriptKeywords,
        .typescript: javaScriptKeywords.union(words("abstract any boolean declare enum implements infer interface is keyof namespace never number private protected public readonly string type unknown")),
        .swift: words("Self actor any as associatedtype async await break case catch class continue convenience default defer deinit do else enum extension false fileprivate final for func guard if import in indirect init inout internal is lazy let mutating nil nonisolated open operator override private protocol public repeat required rethrows return self some static struct subscript super switch throw throws true try typealias unowned var weak where while"),
        .cpp: words("alignas alignof and auto bool break case catch char class concept const const_cast consteval constexpr constinit continue decltype default delete do double dynamic_cast else enum explicit export extern false final float for friend goto if inline int long mutable namespace new noexcept not nullptr operator or override private protected public reinterpret_cast requires return short signed sizeof static static_assert static_cast struct switch template this throw true try typedef typeid typename union unsigned using virtual void volatile while"),
        .c: words("NULL auto break case char const continue default do double else enum extern float for goto if inline int long register restrict return short signed sizeof static struct switch typedef union unsigned void volatile while"),
    ]

    private static let genericKeywords = words("break class const continue def else false for function if let new nil null return true var void while")

    /// Ranges are UTF-16 offsets into `code`.
    static func tokens(in code: String, language: CodeLanguage?) -> [(range: NSRange, token: CodeToken)] {
        let text = Array(code.utf16)
        var result: [(NSRange, CodeToken)] = []
        let reserved = language.flatMap { keywords[$0] } ?? genericKeywords
        let hashComments = language == .python
        let slashComments = language != .python
        let preprocessor = language == .c || language == .cpp
        let tripleQuotes = language == .python || language == .java || language == .swift
        let templates = language == .javascript || language == .typescript
        let singleQuotes = language != nil && language != .swift
        let capitalizedTypes = language == .java || language == .swift || language == .typescript || language == .cpp

        func ascii(_ character: Character) -> UInt16 { UInt16(character.asciiValue!) }
        let newline = ascii("\n"), slash = ascii("/"), star = ascii("*"), hash = ascii("#"), at = ascii("@")
        let double = ascii("\""), single = ascii("'"), tick = ascii("`"), backslash = ascii("\\"), dot = ascii(".")

        func character(_ index: Int) -> UInt16 { index < text.count ? text[index] : 0 }
        func isDigit(_ unit: UInt16) -> Bool { unit >= 48 && unit <= 57 }
        func isLetter(_ unit: UInt16) -> Bool {
            (unit >= 65 && unit <= 90) || (unit >= 97 && unit <= 122) || unit == 95 || unit == 36 || unit > 127
        }
        func isWord(_ unit: UInt16) -> Bool { isLetter(unit) || isDigit(unit) }
        func endOfLine(from index: Int) -> Int {
            var end = index
            while end < text.count, text[end] != newline { end += 1 }
            return end
        }
        func startsLine(_ index: Int) -> Bool {
            var back = index - 1
            while back >= 0, text[back] == 32 || text[back] == 9 { back -= 1 }
            return back < 0 || text[back] == newline
        }

        var index = 0
        func add(upTo end: Int, _ token: CodeToken) {
            result.append((NSRange(location: index, length: end - index), token))
            index = end
        }

        while index < text.count {
            let unit = text[index]

            if slashComments, unit == slash, character(index + 1) == slash {
                add(upTo: endOfLine(from: index), .comment)
            } else if slashComments, unit == slash, character(index + 1) == star {
                var end = index + 2
                while end < text.count, !(text[end] == star && character(end + 1) == slash) { end += 1 }
                add(upTo: min(end + 2, text.count), .comment)
            } else if hashComments, unit == hash {
                add(upTo: endOfLine(from: index), .comment)
            } else if preprocessor, unit == hash, startsLine(index) {
                var end = index + 1
                while isWord(character(end)) { end += 1 }
                add(upTo: end, .annotation)
            } else if tripleQuotes, unit == double || unit == single,
                      character(index + 1) == unit, character(index + 2) == unit {
                var end = index + 3
                while end < text.count,
                      !(text[end] == unit && character(end + 1) == unit && character(end + 2) == unit) { end += 1 }
                add(upTo: min(end + 3, text.count), .string)
            } else if unit == double || (singleQuotes && unit == single) || (templates && unit == tick) {
                var end = index + 1
                while end < text.count, text[end] != unit, unit == tick || text[end] != newline {
                    end += text[end] == backslash ? 2 : 1
                }
                add(upTo: min(character(end) == unit ? end + 1 : end, text.count), .string)
            } else if isDigit(unit), index == 0 || !isWord(text[index - 1]) {
                var end = index + 1
                // `1.5`, `0xFF`, `10L` — but not the dots of a range like `1..<5`.
                while isWord(character(end)) || (character(end) == dot && isDigit(character(end + 1))) { end += 1 }
                add(upTo: end, .number)
            } else if unit == at, isLetter(character(index + 1)) {
                var end = index + 1
                while isWord(character(end)) { end += 1 }
                add(upTo: end, .annotation)
            } else if isLetter(unit) {
                var end = index + 1
                while isWord(character(end)) { end += 1 }
                let word = String(decoding: text[index..<end], as: UTF16.self)
                if reserved.contains(word) {
                    add(upTo: end, .keyword)
                } else if capitalizedTypes, word.count > 1, word.first?.isUppercase == true,
                          word.contains(where: \.isLowercase) {
                    add(upTo: end, .type)
                } else {
                    index = end
                }
            } else {
                index += 1
            }
        }
        return result
    }
}

/// How code looks on each theme.
struct CodeColors {
    let fill: NSColor
    let border: NSColor
    private let keyword, type, string, comment, number, annotation: NSColor

    func color(for token: CodeToken) -> NSColor {
        switch token {
        case .keyword: return keyword
        case .type: return type
        case .string: return string
        case .comment: return comment
        case .number: return number
        case .annotation: return annotation
        }
    }

    static func of(_ theme: Theme) -> CodeColors {
        switch theme {
        case .light:
            return CodeColors(
                fill: NSColor(hex: 0xf4f4f5), border: NSColor(hex: 0xe4e4e7),
                keyword: NSColor(hex: 0x9b2393), type: NSColor(hex: 0x0b6e99), string: NSColor(hex: 0xc41a16),
                comment: NSColor(hex: 0x5d6c79), number: NSColor(hex: 0x1c00cf), annotation: NSColor(hex: 0x8a5a00))
        case .dark:
            return CodeColors(
                fill: NSColor(white: 1, alpha: 0.06), border: NSColor(white: 1, alpha: 0.1),
                keyword: NSColor(hex: 0xff7ab2), type: NSColor(hex: 0x6bdfff), string: NSColor(hex: 0xff8170),
                comment: NSColor(hex: 0x8b98a5), number: NSColor(hex: 0xd9c97c), annotation: NSColor(hex: 0xffa14f))
        case .blueprint:
            return CodeColors(
                fill: NSColor(white: 0, alpha: 0.22), border: NSColor(white: 1, alpha: 0.18),
                keyword: NSColor(hex: 0xff9ecb), type: NSColor(hex: 0x9ef0e0), string: NSColor(hex: 0xffb3a7),
                comment: NSColor(hex: 0xa5bbd2), number: NSColor(hex: 0xffe08a), annotation: NSColor(hex: 0xffc285))
        }
    }
}

/// A run of code lines that belong to one block, as laid out in the editor.
struct CodeRun {
    let kind: BlockStyle.Kind
    let block: BlockStyle
    /// Every line including its newline. An empty last line isn't in here —
    /// it has no characters.
    var lines: [NSRange]

    var range: NSRange {
        NSRange(location: lines[0].location, length: NSMaxRange(lines[lines.count - 1]) - lines[0].location)
    }

    var language: CodeLanguage? { CodeLanguage(name: block.attrs["language"]?.stringValue) }

    static func all(in text: NSAttributedString) -> [CodeRun] {
        let string = text.string as NSString
        var runs: [CodeRun] = []
        var location = 0
        var previous: BlockStyle.Kind?
        while location < string.length {
            let line = string.paragraphRange(for: NSRange(location: location, length: 0))
            let block = text.attribute(.noteBlock, at: location, effectiveRange: nil) as? BlockStyle
            if let block, block.isCode {
                if previous == block.kind {
                    runs[runs.count - 1].lines.append(line)
                } else {
                    runs.append(CodeRun(kind: block.kind, block: block, lines: [line]))
                }
            }
            previous = block?.kind
            location = NSMaxRange(line)
        }
        return runs
    }
}
