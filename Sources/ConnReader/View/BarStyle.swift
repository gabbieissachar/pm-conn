// The message bar's colours and sizes, the page's own (`:root`, `.dock` and `.input.pending` in `prototype/template.html`), in one place. The colours,
// the body and name-line sizes and the column are slice Q2's tokens (`Text/PageTokens.swift`); the rest are the dock's own rules, which have no token.
// The page's CSS pixels are points here. macOS and iOS.
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

enum BarStyle {
    /// One page colour by its name in `PageTokens`, with its light and dark values from there (so an alpha can be baked into the dynamic colour).
    struct Token {
        let light: UInt32, dark: UInt32
        init(_ name: String) {
            guard let l = PageTokens.hex(name, dark: false), let d = PageTokens.hex(name, dark: true) else { preconditionFailure("PageTokens has no colour named \(name)") }
            light = l; dark = d
        }
    }

    static let ink = Token("ink")
    static let muted = Token("muted")
    static let faint = Token("faint")
    static let line = Token("line")
    static let paper = Token("paper")
    static let wash = Token("wash")
    static let code = Token("code")
    static let you = Token("you")
    static let youWash = Token("you-wash")
    static let askWords = Token("ask")
    static let askLine = Token("ask-line")
    static let bad = Token("open")
    static let ok = Token("ok")
    static let dim = Token("dim")

    // MARK: The bar's sizes

    /// The status line, the count, the small buttons, the exact text and the worker note.
    static let small: CGFloat = 12
    /// The chip's title and passage, and the @ list's line when it has no row.
    static let chip: CGFloat = 13
    /// "Sends exactly:".
    static let label: CGFloat = 11
    /// The box.
    static let box = CGFloat(PageTokens.Size.body)
    /// Send, Add and the buttons beside them.
    static let button: CGFloat = 14
    static let buttonPadY: CGFloat = 7
    static let sendPad: CGFloat = 14
    static let addPad: CGFloat = 10
    /// The photo and mic buttons (the page's `.dock-row button.icon`).
    static let iconWidth: CGFloat = 38, iconHeight: CGFloat = 36
    static let buttonRadius: CGFloat = 10
    static let chipRadius: CGFloat = 8
    static let lineRadius: CGFloat = 6
    /// The page's column: the bar's parts are no wider.
    static let column = PageTokens.Width.column
    static let disabled: Double = 0.45

    // MARK: The faded copy's sizes

    /// The words are the page's body text, the line with "You" its name line.
    static let sentText = CGFloat(PageTokens.Size.body)
    static let sentSmall = CGFloat(PageTokens.Size.who)
    /// The page's `margin-left: 2.2rem`.
    static let sentIndent: CGFloat = 35
    static let sentPadX: CGFloat = 11
    static let sentPadY: CGFloat = 8
    static let sentGapAbove: CGFloat = 18
    static let sentGapBelow: CGFloat = 6
    static let sentRadius: CGFloat = 12

    // MARK: Colours

    /// A token as the platform's colour, which follows the appearance it is drawn in.
    static func platform(_ t: Token, _ alpha: Double = 1) -> PColor {
        #if os(macOS)
        return NSColor(name: nil) { appearance in rgb(appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? t.dark : t.light, alpha) }
        #else
        return UIColor { traits in rgb(traits.userInterfaceStyle == .dark ? t.dark : t.light, alpha) }
        #endif
    }

    static func color(_ t: Token, _ alpha: Double = 1) -> Color {
        #if os(macOS)
        return Color(nsColor: platform(t, alpha))
        #else
        return Color(uiColor: platform(t, alpha))
        #endif
    }

    private static func rgb(_ v: UInt32, _ alpha: Double) -> PColor {
        let r = CGFloat((v >> 16) & 0xff) / 255, g = CGFloat((v >> 8) & 0xff) / 255, b = CGFloat(v & 0xff) / 255
        #if os(macOS)
        return NSColor(srgbRed: r, green: g, blue: b, alpha: CGFloat(alpha))
        #else
        return UIColor(red: r, green: g, blue: b, alpha: CGFloat(alpha))
        #endif
    }
}

/// The row's buttons as the page draws them: Send and Confirm filled, the others outlined.
struct BarButtonStyle: ButtonStyle {
    var filled: Bool

    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, filled: filled) }

    private struct Face: View {
        let configuration: ButtonStyle.Configuration
        let filled: Bool
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            configuration.label
                .font(.system(size: BarStyle.button, weight: .semibold)).lineLimit(1).fixedSize()
                .foregroundStyle(BarStyle.color(filled ? BarStyle.paper : BarStyle.you))
                .padding(.horizontal, filled ? BarStyle.sendPad : BarStyle.addPad).padding(.vertical, BarStyle.buttonPadY)
                #if os(iOS)
                .frame(minWidth: 44, minHeight: 44)
                #endif
                .background(BarStyle.color(filled ? BarStyle.you : BarStyle.paper), in: RoundedRectangle(cornerRadius: BarStyle.buttonRadius))
                .overlay(RoundedRectangle(cornerRadius: BarStyle.buttonRadius).strokeBorder(BarStyle.color(BarStyle.you), lineWidth: 1))
                .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : BarStyle.disabled)
                .contentShape(Rectangle())
        }
    }
}
