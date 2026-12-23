// The live badge after the header's title (slice Q1; the page's `renderLive` and `.live`, `template.html`): one word that says whether the reader can send, in the page's own words.
// `live` in green when it can write and read, `read-only` when it cannot (writes are off), `offline` when reading the reader's files fails, `connecting` before the first answer.
// The rule is pure so it has unit tests; the view is small. The header places it after the picker and the star, as the page does. Compiles for macOS and iOS.
import SwiftUI

public enum ReaderBadge {
    /// The page's order: a reader that cannot write is `read-only` whatever else is true; then `offline`, then `connecting`; otherwise `live`.
    public static func word(canWrite: Bool, syncFailing: Bool, connecting: Bool) -> String {
        if !canWrite { return "read-only" }
        if syncFailing { return "offline" }
        if connecting { return "connecting" }
        return "live"
    }

    /// Green (`--ok`) only for `live`; the other three words are muted, as the page's `.live` and `.live.on`.
    public static func isOn(_ word: String) -> Bool { word == "live" }

    /// The page's tooltip: for a reader that can write, "Refreshes itself, follows Herdr and can send replies"; for `read-only`, the reason.
    public static func tooltip(canWrite: Bool) -> String { canWrite ? WritesWords.liveTip : WritesWords.readOnlyTip }
}

struct ReaderBadgeView: View {
    @ObservedObject var model: ReaderModel
    /// The page's `.live` is 11 px, weight 600.
    static let size: CGFloat = 11

    var body: some View {
        let word = ReaderBadge.word(canWrite: model.canWrite, syncFailing: model.badgeOffline, connecting: model.connecting)
        Text(word)
            .font(.system(size: Self.size, weight: .semibold))
            .foregroundStyle(PageTokens.swiftUI(ReaderBadge.isOn(word) ? "ok" : "muted"))
            .lineLimit(1).fixedSize()
            .help(ReaderBadge.tooltip(canWrite: model.canWrite))
            .accessibilityIdentifier("native-reader-badge")
    }
}
