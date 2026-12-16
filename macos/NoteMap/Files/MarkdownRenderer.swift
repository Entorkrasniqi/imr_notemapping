import AppKit

/// Turns Markdown into styled text for the reader.
///
/// Deliberately small: headings, paragraphs, bullet and numbered lists
/// (nested by indentation), block quotes, fenced code, rules, and inline
/// bold / italic / code / strikethrough / links. Tables are shown as
/// monospaced text. Raw HTML is shown as text, never rendered, and images
/// show their alt text, so opening a Markdown file never loads anything.
enum MarkdownRenderer {
    struct Palette {
        let text: NSColor
        let dim: NSColor
        let codeBackground: NSColor
        let link: NSColor
    }

    static func render(_ markdown: String, palette: Palette) -> NSAttributedString {
        var renderer = Renderer(palette: palette)
        renderer.run(markdown.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n"))
        return renderer.output
    }

    /// Only these schemes are made clickable.
    static func isSafeLink(_ url: URL) -> Bool {
        ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "")
    }

    private struct Renderer {
        let palette: Palette
        let output = NSMutableAttributedString()
        private var paragraph: [String] = []

        private let bodyFont = NSFont.systemFont(ofSize: 14)
        private let codeFont = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)

        init(palette: Palette) { self.palette = palette }

        mutating func run(_ text: String) {
            let lines = text.components(separatedBy: "\n")
            var index = 0
            while index < lines.count {
                let line = lines[index]
                let trimmed = line.trimmingCharacters(in: .whitespaces)

                if let fence = Self.fence(of: trimmed) {
                    flushParagraph()
                    var code: [String] = []
                    index += 1
                    while index < lines.count, !lines[index].trimmingCharacters(in: .whitespaces).hasPrefix(fence) {
                        code.append(lines[index])
                        index += 1
                    }
                    appendCode(code.joined(separator: "\n"))
                } else if trimmed.isEmpty {
                    flushParagraph()
                } else if let heading = Self.heading(trimmed) {
                    flushParagraph()
                    appendHeading(level: heading.level, text: heading.text)
                } else if Self.isRule(trimmed) {
                    flushParagraph()
                    appendRule()
                } else if trimmed.hasPrefix(">") {
                    flushParagraph()
                    var quoted: [String] = []
                    while index < lines.count, lines[index].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                        var inner = lines[index].trimmingCharacters(in: .whitespaces).dropFirst()
                        if inner.first == " " { inner = inner.dropFirst() }
                        quoted.append(String(inner))
                        index += 1
                    }
                    index -= 1
                    appendQuote(quoted.joined(separator: " "))
                } else if let item = Self.listItem(line) {
                    flushParagraph()
                    appendListItem(item)
                } else if line.contains("|"), index + 1 < lines.count, Self.isTableSeparator(lines[index + 1]) {
                    flushParagraph()
                    var rows: [String] = []
                    while index < lines.count, lines[index].contains("|") {
                        rows.append(lines[index])
                        index += 1
                    }
                    index -= 1
                    appendCode(rows.joined(separator: "\n"))
                } else {
                    paragraph.append(trimmed)
                }
                index += 1
            }
            flushParagraph()
        }

        // MARK: Block parsing

        private static func fence(of trimmed: String) -> String? {
            if trimmed.hasPrefix("```") { return "```" }
            if trimmed.hasPrefix("~~~") { return "~~~" }
            return nil
        }

        private static func heading(_ trimmed: String) -> (level: Int, text: String)? {
            let hashes = trimmed.prefix { $0 == "#" }.count
            guard (1...6).contains(hashes) else { return nil }
            let rest = trimmed.dropFirst(hashes)
            guard rest.first == " " || rest.first == "\t" else { return nil }
            var text = rest.trimmingCharacters(in: .whitespaces)
            while text.hasSuffix("#") { text.removeLast() }
            return (hashes, text.trimmingCharacters(in: .whitespaces))
        }

        private static func isRule(_ trimmed: String) -> Bool {
            let compact = trimmed.filter { !$0.isWhitespace }
            guard compact.count >= 3, let first = compact.first, "-*_".contains(first) else { return false }
            return compact.allSatisfy { $0 == first }
        }

        private static func listItem(_ line: String) -> (level: Int, marker: String, text: String)? {
            var spaces = 0
            var rest = Substring(line)
            while let first = rest.first, first == " " || first == "\t" {
                spaces += first == "\t" ? 4 : 1
                rest = rest.dropFirst()
            }
            if let first = rest.first, "-*+".contains(first), rest.dropFirst().first == " " {
                return (spaces / 2, "•", String(rest.dropFirst(2)).trimmingCharacters(in: .whitespaces))
            }
            let digits = rest.prefix { $0.isNumber }
            if !digits.isEmpty, digits.count <= 9 {
                let after = rest.dropFirst(digits.count)
                if let mark = after.first, mark == "." || mark == ")", after.dropFirst().first == " " {
                    return (spaces / 2, "\(digits).", String(after.dropFirst(2)).trimmingCharacters(in: .whitespaces))
                }
            }
            return nil
        }

        private static func isTableSeparator(_ line: String) -> Bool {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return trimmed.contains("-") && trimmed.contains("|") && trimmed.allSatisfy { "|-: ".contains($0) }
        }

        // MARK: Output

        private mutating func flushParagraph() {
            guard !paragraph.isEmpty else { return }
            let style = paragraphStyle(spacing: 10)
            append(inline(paragraph.joined(separator: " "), font: bodyFont, color: palette.text), style: style)
            paragraph = []
        }

        private func appendHeading(level: Int, text: String) {
            let sizes: [CGFloat] = [28, 23, 19, 17, 15, 14]
            let font = NSFont.systemFont(ofSize: sizes[level - 1], weight: level <= 2 ? .bold : .semibold)
            let style = paragraphStyle(spacing: 8, before: level <= 2 ? 14 : 8)
            append(inline(text, font: font, color: palette.text), style: style)
        }

        private func appendRule() {
            let style = paragraphStyle(spacing: 10)
            let rule = NSAttributedString(string: String(repeating: "─", count: 40), attributes: [.font: bodyFont, .foregroundColor: palette.dim])
            append(rule, style: style)
        }

        private func appendQuote(_ text: String) {
            let style = paragraphStyle(spacing: 10, indent: 18)
            append(inline(text, font: NSFont.systemFont(ofSize: 14), color: palette.dim), style: style)
        }

        private func appendListItem(_ item: (level: Int, marker: String, text: String)) {
            let indent = CGFloat(item.level) * 18
            let style = paragraphStyle(spacing: 3)
            style.firstLineHeadIndent = indent + 4
            style.headIndent = indent + 26
            style.tabStops = [NSTextTab(textAlignment: .left, location: indent + 26)]
            let text = NSMutableAttributedString(string: "\(item.marker)\t", attributes: [.font: bodyFont, .foregroundColor: palette.dim])
            text.append(inline(item.text, font: bodyFont, color: palette.text))
            append(text, style: style)
        }

        /// A block of code or table rows. Every line is its own paragraph to
        /// the text system, so only the last one gets space after it (and the
        /// first some before) — otherwise the lines drift apart.
        private func appendCode(_ code: String) {
            let lines = code.components(separatedBy: "\n")
            for (index, line) in lines.enumerated() {
                let style = paragraphStyle(spacing: index == lines.count - 1 ? 10 : 0, before: index == 0 ? 6 : 0, indent: 8)
                let text = NSAttributedString(string: line.isEmpty ? " " : line, attributes: [
                    .font: codeFont, .foregroundColor: palette.text, .backgroundColor: palette.codeBackground,
                ])
                append(text, style: style)
            }
        }

        private func append(_ text: NSAttributedString, style: NSParagraphStyle) {
            let block = NSMutableAttributedString(attributedString: text)
            block.append(NSAttributedString(string: "\n"))
            block.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: block.length))
            output.append(block)
        }

        private func paragraphStyle(spacing: CGFloat, before: CGFloat = 0, indent: CGFloat = 0) -> NSMutableParagraphStyle {
            let style = NSMutableParagraphStyle()
            style.paragraphSpacing = spacing
            style.paragraphSpacingBefore = before
            style.firstLineHeadIndent = indent
            style.headIndent = indent
            style.lineSpacing = 2
            return style
        }

        // MARK: Inline

        /// Bold, italic, code, strikethrough and links, via Foundation's
        /// inline Markdown parser. Fonts are applied by hand because the
        /// parser only records *intent* (strong, emphasized, …).
        private func inline(_ text: String, font: NSFont, color: NSColor) -> NSAttributedString {
            let options = AttributedString.MarkdownParsingOptions(
                allowsExtendedAttributes: false,
                interpretedSyntax: .inlineOnlyPreservingWhitespace,
                failurePolicy: .returnPartiallyParsedIfPossible
            )
            guard let parsed = try? AttributedString(markdown: text, options: options) else {
                return NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
            }
            let result = NSMutableAttributedString()
            for run in parsed.runs {
                let piece = String(parsed[run.range].characters)
                var attributes: [NSAttributedString.Key: Any] = [.foregroundColor: color]
                let intent = run.inlinePresentationIntent ?? []
                var runFont = font
                if intent.contains(.code) {
                    runFont = NSFont.monospacedSystemFont(ofSize: font.pointSize * 0.92, weight: .regular)
                    attributes[.backgroundColor] = palette.codeBackground
                }
                var traits: NSFontTraitMask = []
                if intent.contains(.stronglyEmphasized) { traits.insert(.boldFontMask) }
                if intent.contains(.emphasized) { traits.insert(.italicFontMask) }
                if !traits.isEmpty { runFont = NSFontManager.shared.convert(runFont, toHaveTrait: traits) }
                if intent.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
                if let link = run.link, MarkdownRenderer.isSafeLink(link) {
                    attributes[.link] = link
                    attributes[.foregroundColor] = palette.link
                    attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
                }
                attributes[.font] = runFont
                result.append(NSAttributedString(string: piece, attributes: attributes))
            }
            return result
        }
    }
}
