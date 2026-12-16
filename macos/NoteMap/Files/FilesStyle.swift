import SwiftUI
import AppKit

/// Colors for the files sidebar and reader — a list-and-tabs look (grey
/// chrome, white list, striped rows, blue selection) in each of the three
/// themes.
struct FilesStyle {
    /// Toolbar, column header and tab strip.
    let chrome: Color
    /// The list and the reader's background.
    let list: Color
    let stripe: Color
    let hairline: Color
    let text: Color
    let dim: Color
    let field: Color
    let fieldBorder: Color
    let hover: Color
    let warningBackground: Color
    let warningText: Color
    let theme: Theme

    /// The selected row, whatever the theme.
    static let selection = Color(nsColor: NSColor(hex: 0x005eda))

    init(theme: Theme) {
        self.theme = theme
        warningBackground = Color(nsColor: NSColor(hex: 0xf59e0b, alpha: 0.16))
        switch theme {
        case .light:
            chrome = Color(nsColor: NSColor(hex: 0xf4f4f5))
            list = .white
            stripe = Color(nsColor: NSColor(hex: 0xf9f9fa))
            hairline = Color(nsColor: NSColor(hex: 0xe4e4e7))
            text = Color(nsColor: NSColor(hex: 0x18181b))
            dim = Color(nsColor: NSColor(hex: 0x71717a))
            field = .white
            fieldBorder = Color(nsColor: NSColor(hex: 0xd4d4d8))
            hover = Color(nsColor: NSColor(hex: 0xe4e4e7))
            warningText = Color(nsColor: NSColor(hex: 0x92400e))
        case .dark:
            chrome = Color(nsColor: NSColor(hex: 0x18181b))
            list = Color(nsColor: NSColor(hex: 0x0c0c0e))
            stripe = Color(nsColor: NSColor(hex: 0x131316))
            hairline = Color(nsColor: NSColor(hex: 0x27272a))
            text = Color(nsColor: NSColor(hex: 0xf4f4f5))
            dim = Color(nsColor: NSColor(hex: 0xa1a1aa))
            field = Color(nsColor: NSColor(hex: 0x27272a))
            fieldBorder = Color(nsColor: NSColor(hex: 0x3f3f46))
            hover = Color(nsColor: NSColor(hex: 0x27272a))
            warningText = Color(nsColor: NSColor(hex: 0xfcd34d))
        case .blueprint:
            chrome = Color(nsColor: NSColor(hex: 0x0b2547))
            list = Color(nsColor: ThemePalette.blueprintBlue)
            stripe = Color.white.opacity(0.04)
            hairline = Color.white.opacity(0.2)
            text = .white
            dim = Color.white.opacity(0.7)
            field = Color.white.opacity(0.1)
            fieldBorder = Color.white.opacity(0.25)
            hover = Color.white.opacity(0.14)
            warningText = Color(nsColor: NSColor(hex: 0xfcd34d))
        }
    }
}
