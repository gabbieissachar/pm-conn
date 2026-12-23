// The batch's two views (slice D2): the Add button beside the box and the list of comments above the pointer chip. The list says how many comments
// will go together, folds by default, shows a file or reply once for the comments in a row about it (as the sent message names it once), and offers
// Clear all (which asks once, then removes) and, for each comment, Edit and a remove button. While a message is in its Undo window nothing in it can change.
// Compiles for macOS and iOS.
import SwiftUI

struct BatchAddButton: View {
    @ObservedObject var batch: BatchExtension
    @ObservedObject var bar: MessageBarModel

    var body: some View {
        let _ = bar.tick
        Button("Add") { batch.add() }
            .buttonStyle(BarButtonStyle(filled: false))
            .disabled(!batch.canAdd)
            .help("Add to the batch and write the next comment (Cmd+Enter or Ctrl+Enter)")
            .accessibilityLabel("Add to the batch and write the next comment")
            .accessibilityIdentifier("native-reader-bar-add")
    }
}

struct BatchListView: View {
    @ObservedObject var batch: BatchExtension
    @ObservedObject var bar: MessageBarModel
    /// A list longer than this scrolls in a fixed height, so a long batch does not take the conversation's room (the page's `max-height: 28vh`).
    static let shownRows = 5
    static let listHeight: CGFloat = 240

    var body: some View {
        let _ = bar.tick
        let count = batch.items.count
        let locked = bar.isHeld
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Button { batch.open.toggle() } label: {
                    Text("\(batch.open ? "\u{25BE}" : "\u{25B8}") Batch \u{00B7} \(count) comment\(count == 1 ? "" : "s") to send together")
                        .font(.system(size: BarStyle.small, weight: .semibold)).foregroundStyle(BarStyle.color(BarStyle.ink))
                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("native-reader-batch-toggle")
                Button(batch.clearArmed ? "Remove \(count == 1 ? "it" : "all \(count)")?" : "Clear all") { batch.clear() }
                    .buttonStyle(.plain).font(.system(size: BarStyle.small, weight: batch.clearArmed ? .semibold : .regular))
                    .foregroundStyle(BarStyle.color(batch.clearArmed ? BarStyle.bad : BarStyle.muted))
                    .disabled(locked)
                    .help("Remove every comment from the batch")
                    .accessibilityIdentifier("native-reader-batch-clear")
                if batch.clearArmed {
                    Button("Keep") { batch.disarm() }.buttonStyle(.plain).font(.system(size: BarStyle.small)).foregroundStyle(BarStyle.color(BarStyle.muted))
                        .accessibilityIdentifier("native-reader-batch-keep")
                }
            }
            if batch.open {
                if count > Self.shownRows { ScrollView { list(locked: locked) }.frame(height: Self.listHeight) }
                else { list(locked: locked) }
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .overlay(RoundedRectangle(cornerRadius: BarStyle.chipRadius).strokeBorder(BarStyle.color(BarStyle.line), lineWidth: 1))
        .padding(.bottom, 4)
        .accessibilityIdentifier("native-reader-batch")
    }

    private func list(locked: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(batch.rows(), id: \.index) { row in
                // A run's heading stands for the line above its first comment.
                if let heading = row.heading {
                    line
                    Text(heading).font(.system(size: BarStyle.small)).foregroundStyle(BarStyle.color(BarStyle.muted)).lineLimit(1).help(row.headingTitle)
                        .padding(.top, 4)
                } else {
                    line
                }
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text("\(row.index + 1).").font(.system(size: BarStyle.chip)).monospacedDigit().foregroundStyle(BarStyle.color(BarStyle.faint))
                        .frame(minWidth: 18, alignment: .trailing)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(row.about).font(.system(size: BarStyle.small)).foregroundStyle(BarStyle.color(BarStyle.muted)).lineLimit(1)
                        Text(row.typed).font(.system(size: BarStyle.chip)).foregroundStyle(BarStyle.color(BarStyle.ink)).lineLimit(2)
                    }
                    Spacer(minLength: 4)
                    Button("Edit") { batch.edit(at: row.index) }
                        .buttonStyle(.plain).font(.system(size: BarStyle.small)).foregroundStyle(BarStyle.color(BarStyle.muted)).disabled(!batch.canEdit)
                        .help("Put this comment back in the box")
                        .accessibilityIdentifier("native-reader-batch-edit-\(row.index + 1)")
                    Button { batch.remove(at: row.index) } label: { Text("\u{2715}").font(.system(size: BarStyle.small)) }
                        .buttonStyle(.plain).foregroundStyle(BarStyle.color(BarStyle.muted)).disabled(locked)
                        .help("Remove comment \(row.index + 1)")
                        .accessibilityLabel("Remove comment \(row.index + 1)")
                }
                .padding(.vertical, 4)
            }
        }
        .accessibilityIdentifier("native-reader-batch-list")
    }

    private var line: some View { Rectangle().fill(BarStyle.color(BarStyle.line)).frame(height: 1) }
}
