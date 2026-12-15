import AppKit
import SwiftTerm

/// Snazzy colour scheme, taken from ~/Downloads/Snazzy.itermcolors.
enum Theme {
    static let ansiHex: [UInt32] = [
        0x000000, 0xff5c57, 0x5af78e, 0xf3f99d, 0x57c7ff, 0xff6ac1, 0x9aedfe, 0xf1f1f0,
        0x686868, 0xff5c57, 0x5af78e, 0xf3f99d, 0x57c7ff, 0xff6ac1, 0x9aedfe, 0xf1f1f0,
    ]
    static let background = ns(0x282a36)
    static let foreground = ns(0xeff0eb)
    static let cursor = ns(0xeaeaea)
    static let cursorText = ns(0x282a36)
    static let selection = ns(0x92bcd0).withAlphaComponent(0.45)

    // Chrome around the terminal
    static let sidebarBackground = ns(0x1e1f29)
    static let chromeBackground = ns(0x21222c)
    static let itemBorder = ns(0x44475a)
    static let itemSelected = ns(0x3a3c4e)
    static let accent = ns(0x57c7ff)
    static let dimText = ns(0x9ea1b2)

    static let fontName = "Monaco"
    static let defaultFontSize: CGFloat = 12

    static func ns(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255,
                green: CGFloat((hex >> 8) & 0xff) / 255,
                blue: CGFloat(hex & 0xff) / 255,
                alpha: 1)
    }

    static var ansi: [SwiftTerm.Color] {
        ansiHex.map {
            SwiftTerm.Color(red8: UInt16(($0 >> 16) & 0xff),
                            green8: UInt16(($0 >> 8) & 0xff),
                            blue8: UInt16($0 & 0xff))
        }
    }

    static func font(size: CGFloat) -> NSFont {
        NSFont(name: fontName, size: size) ?? NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }

    static func apply(to view: TerminalView, fontSize: CGFloat) {
        view.font = font(size: fontSize)
        view.installColors(ansi)
        view.nativeForegroundColor = foreground
        view.nativeBackgroundColor = background
        view.caretColor = cursor
        view.caretTextColor = cursorText
        view.selectedTextBackgroundColor = selection
    }
}
