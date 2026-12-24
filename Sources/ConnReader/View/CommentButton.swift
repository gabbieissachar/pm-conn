// The page's "Comment on this" (`.float-comment`): the "you" blue, the paper's colour for the words, a capsule with a shadow, the keys beside them. Laid over the
// text view under the selection (`ReaderController+Comment.swift`). Mac only: the iPhone has it in the selection's edit menu.
#if os(macOS)
import SwiftUI

struct CommentButton: View {
    let act: @MainActor () -> Void
    let hover: @MainActor (Bool) -> Void

    var body: some View {
        Button(action: { act() }) {
            HStack(spacing: 8) {
                Text(CommentRules.label).font(.system(size: 13, weight: .semibold))
                Text(CommentRules.keys).font(.system(size: 11)).opacity(0.8)
            }
            .foregroundStyle(PageTokens.swiftUI("paper"))
            .padding(.horizontal, 12).padding(.vertical, 4)
            .background(Capsule().fill(PageTokens.swiftUI("you")))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .shadow(color: .black.opacity(0.2), radius: 4, y: 2)
        .fixedSize()
        .help(CommentRules.tip)
        .onHover { hover($0) }
        .accessibilityIdentifier("native-reader-comment")
    }
}
#endif
