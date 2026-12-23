// The @ list (slice D2): a short list of registered sessions above the box, the matched stretch of each name in bold, a dot and a tag that say whether
// it is live, the keys on the foot line on a Mac, and the count. A row picks on a click (the box keeps the keyboard: this view never takes focus). With
// no row it says why (loading, nothing registered, no match, the reader could not read them). Compiles for macOS and iOS.
import SwiftUI

struct MentionListView: View {
    @ObservedObject var mention: MentionExtension
    static let rowHeight: CGFloat = 32

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if mention.rows.isEmpty {
                Text(mention.emptyLine).font(.system(size: BarStyle.chip)).foregroundStyle(BarStyle.color(BarStyle.muted)).padding(.horizontal, 12).padding(.vertical, 8)
                    .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("native-reader-mention-empty")
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(mention.rows.enumerated()), id: \.offset) { i, row in
                                line(row, selected: i == mention.active).id(i).onTapGesture { mention.pick(i) }
                            }
                        }
                    }
                    .frame(height: min(CGFloat(mention.rows.count), 8) * Self.rowHeight)
                    .padding(4)
                    .onChange(of: mention.active) { i in proxy.scrollTo(i) }
                }
                Rectangle().fill(BarStyle.color(BarStyle.line)).frame(height: 1)
                HStack {
                    #if os(macOS)
                    Text("\u{2191}\u{2193} choose \u{00B7} Enter inserts \u{00B7} Esc closes").font(.system(size: BarStyle.label)).foregroundStyle(BarStyle.color(BarStyle.dim))
                    #endif
                    Spacer(minLength: 8)
                    Text(mention.rows.count == mention.total ? "\(mention.total) \(mention.total == 1 ? "session" : "sessions")" : "\(mention.rows.count) of \(mention.total)")
                        .font(.system(size: BarStyle.label)).foregroundStyle(BarStyle.color(BarStyle.dim)).monospacedDigit()
                }
                .padding(.horizontal, 12).padding(.vertical, 4)
            }
        }
        .frame(maxWidth: 480, alignment: .leading)
        .background(BarStyle.color(BarStyle.paper), in: RoundedRectangle(cornerRadius: BarStyle.buttonRadius))
        .overlay(RoundedRectangle(cornerRadius: BarStyle.buttonRadius).strokeBorder(BarStyle.color(BarStyle.line), lineWidth: 1))
        .shadow(color: Color.black.opacity(0.18), radius: 12, y: 8)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Registered sessions")
        .accessibilityIdentifier("native-reader-mention")
    }

    private func line(_ row: MentionRow, selected: Bool) -> some View {
        HStack(spacing: 8) {
            // A live session has a green dot and dark words; one that is not live has a ring and grey words.
            Circle().fill(row.live ? BarStyle.color(BarStyle.ok) : Color.clear)
                .overlay(Circle().strokeBorder(BarStyle.color(row.live ? BarStyle.ok : BarStyle.faint), lineWidth: 1.5))
                .frame(width: 8, height: 8)
            name(row).font(.system(size: 14)).foregroundStyle(BarStyle.color(row.live ? BarStyle.ink : BarStyle.muted)).lineLimit(1)
            Spacer(minLength: 8)
            Text((row.harness.isEmpty ? "" : row.harness + " \u{00B7} ") + (row.live ? "live" : "not live")).font(.system(size: BarStyle.small))
                .foregroundStyle(BarStyle.color(row.live ? BarStyle.ok : BarStyle.dim))
        }
        .padding(.horizontal, 8).frame(height: Self.rowHeight)
        .background(selected ? BarStyle.color(BarStyle.youWash) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(selected ? BarStyle.color(BarStyle.you, 0.4) : Color.clear, lineWidth: 1))
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Mention.describe(row))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// The name with the matched stretch in bold.
    private func name(_ row: MentionRow) -> Text {
        let u = Array(row.name.utf16)
        guard row.to > row.from, row.to <= u.count else { return Text(row.name) }
        func s(_ a: Int, _ b: Int) -> String { String(utf16CodeUnits: Array(u[a..<b]), count: b - a) }
        return Text(s(0, row.from)) + Text(s(row.from, row.to)).bold() + Text(s(row.to, u.count))
    }
}
