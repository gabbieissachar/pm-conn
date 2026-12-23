// The "New reply \u{2193}" pill (slice Q5): the page's `#new-reply`, centred above the message bar while a reply waits below. SwiftUI only: macOS and iOS.
import SwiftUI

struct NewReplyPill: View {
    let action: () -> Void

    var body: some View {
        // The page's measures: 13 pt semibold, 4 by 13 of padding, fully rounded, in the "you" blue (slice Q2 brings the page's own colour).
        Button(action: action) {
            Text("New reply \u{2193}")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.vertical, 4)
                .padding(.horizontal, 13)
                .background(Color.blue, in: Capsule())
                .shadow(color: .black.opacity(0.2), radius: 4, y: 2)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("native-reader-new-reply")
    }
}
