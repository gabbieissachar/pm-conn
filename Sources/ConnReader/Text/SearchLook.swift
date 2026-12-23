// The search panel's words, places and colours, as the page's (slice Q5 part B). The markup is `<div class="search" id="search">` in `prototype/template.html` (near line 1073) and
// the rules of `paintSearch` and `paintHitList` (near 3920 to 3990); the marks are `::highlight(find-hit)` and `::highlight(find-current)` (near 1034). The marks' colours are not
// `:root` tokens (the token check reads only those), so they are written here with the line they come from. Foundation and SwiftUI: macOS and iOS.
import Foundation
import SwiftUI

enum SearchLook {
    // MARK: Words
    static let placeholder = "Search"
    static let previousHelp = "Previous match (Shift+Enter)"
    static let nextHelp = "Next match (Enter)"
    static let listWords = "List"
    static let listHelp = "Show or hide the list of matches"
    static let closeHelp = "Close the search (Esc)"
    static let closeLabel = "Close the search"
    static let previousLabel = "Previous match"
    static let nextLabel = "Next match"
    /// The words of the next and close buttons.
    static let nextGlyph = "\u{2193}"
    static let closeGlyph = "\u{2715}"
    /// The header's magnifier (`#search-toggle`): its label and its tooltip.
    static let toggleLabel = "Search"
    static let toggleHelp = "Search this conversation or all of them (/ or Cmd/Ctrl+F)"
    static let groupLabel = "Where and whose"
    static let tooShort = "Type at least two characters."
    static let allOff = "This conversation has its own search on. Close it first to search all conversations."
    static let allChipOffHelp = "Off while this conversation has its own search. Close that search first."
    static let allChipHelp = "Every conversation on this page"
    static let needsYou = "Needs you"
    static let foldedWake = "folded wake-up"
    static let pinned = "Pinned"
    static let noMatches = "No matches"

    /// The scope chips: the words that stay at every width, the words that go at 440 pt and under, and the tooltip.
    struct Scope { let scope: SearchScope; let short: String; let long: String; let help: String }
    static let scopes: [Scope] = [
        Scope(scope: .here, short: "This", long: " conversation", help: "Only the conversation on screen"),
        Scope(scope: .all, short: "All", long: " conversations", help: allChipHelp),
    ]

    /// The whose chips, in the page's order.
    struct WhoChip { let who: FindWho; let words: String; let help: String }
    static let whoChips: [WhoChip] = [
        WhoChip(who: .any, words: "Anyone", help: "Anyone's words"),
        WhoChip(who: .you, words: "You", help: "Your own messages"),
        WhoChip(who: .replies, words: "Replies", help: "Replies and working notes"),
        WhoChip(who: .needs, words: "Needs you", help: "Replies that need you"),
        WhoChip(who: .firstmate, words: "Firstmate", help: "Firstmate's instructions"),
        WhoChip(who: .tools, words: "Tools", help: "Tool steps: what the agent ran, read, edited or asked"),
        WhoChip(who: .failed, words: "Failed", help: "Only the steps that failed"),
    ]

    /// `3 messages`, `1 message`.
    static func plural(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }

    /// The line under the list when there are more matches than rows.
    static func capLine(_ n: Int) -> String {
        "The first \(listRows) of \(n) are listed, and the arrows reach them all. Add a word, or pick Replies or You, to narrow it."
    }

    /// The note of "All conversations": what it looks in. The page says "page" where the native reader says "app" (plan Q5 part B).
    static func note(loaded: Int, listed: Int) -> String {
        loaded < listed
            ? "Looks in the conversations this app has loaded (\(loaded) of \(listed)). Open a conversation to load it."
            : "Looks in \(plural(loaded, "conversation")) on the reader."
    }

    // MARK: Numbers
    /// `LIST_ROWS`: the rows the list draws; the arrows reach every match.
    static let listRows = 300
    /// `MAX_RANGES`: the marks drawn at once.
    static let maxRanges = 3000
    /// The width at and under which the scope chips read "This" and "All" (`@media (max-width: 440px)`).
    static let narrow: CGFloat = 440
    /// `.search-results`: `max-height: min(58vh, 32rem)`.
    static let listMaxHeight: CGFloat = 512
    static let listViewportShare: CGFloat = 0.58

    // MARK: Colours (`::highlight(find-hit)` and `find-current`, `.step.found`)
    static let hit = Palette(light: 0xFFE066, dark: 0x6B5A12)
    static let hitText = Palette(light: 0x1D2433, dark: 0xFFFFFF)
    static let current = Palette(light: 0xFF9632, dark: 0xC2641A)

    struct Palette {
        let light: UInt32
        let dark: UInt32
        func hex(dark isDark: Bool) -> UInt32 { isDark ? dark : light }

        /// A colour that is the light value in the light appearance and the dark value in the dark one, decided each time it is drawn.
        var platform: PColor {
            func parts(_ h: UInt32) -> (CGFloat, CGFloat, CGFloat) { (CGFloat((h >> 16) & 0xFF) / 255, CGFloat((h >> 8) & 0xFF) / 255, CGFloat(h & 0xFF) / 255) }
            let l = parts(light), d = parts(dark)
            #if os(macOS)
            return NSColor(name: nil) { appearance in
                let v = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? d : l
                return NSColor(srgbRed: v.0, green: v.1, blue: v.2, alpha: 1)
            }
            #else
            return UIColor { trait in
                let v = trait.userInterfaceStyle == .dark ? d : l
                return UIColor(red: v.0, green: v.1, blue: v.2, alpha: 1)
            }
            #endif
        }

        var swiftUI: Color {
            #if os(macOS)
            Color(nsColor: platform)
            #else
            Color(uiColor: platform)
            #endif
        }
    }
}
