// The search panel (slice Q5 part B), drawn as the page's `#search` under the header's title row: the row (the box, the count, the two arrows, List, close), the chips (This
// conversation, All conversations, then the filters), the note, and the list of matches grouped by conversation. The words and tooltips are `SearchLook`, the state `SearchModel`.
// Foundation and SwiftUI: macOS and iOS.
import SwiftUI
#if os(macOS)
import AppKit
#endif

struct SearchPanel: View {
    @ObservedObject var search: SearchModel
    /// The header's width (the scope chips shorten at 440 pt and under) and the reader's height (the list may be 58 % of it).
    let width: CGFloat
    let height: CGFloat
    @FocusState private var focused: Bool

    private var line: Color { PageTokens.swiftUI("line") }
    private var muted: Color { PageTokens.swiftUI("muted") }
    private var you: Color { PageTokens.swiftUI("you") }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            row
            chips
            if !search.note.isEmpty {
                Text(search.note).font(.system(size: 12)).foregroundStyle(muted).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("native-reader-search-note")
            }
            if search.listShown && !search.hits.isEmpty { SearchResults(search: search, maxHeight: min(height * SearchLook.listViewportShare, SearchLook.listMaxHeight)) }
        }
        .padding(.top, 2)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("native-reader-search")
        .escapeCloses { search.close() }
        .onChange(of: search.focusTick) { _, _ in
            focused = true; search.focusRequested = false
            #if os(macOS)
            // The words are selected, so the next typing replaces them (`sq("input").select()`).
            DispatchQueue.main.async { NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil) }
            #endif
        }
        .onChange(of: focused) { _, now in search.boxHasFocus = now }
        // A search that was just opened takes the keyboard; a parked one that comes back with its conversation does not take it from where the person was.
        .onAppear { if search.focusRequested { focused = true; search.focusRequested = false }; search.boxHasFocus = focused }
        .onDisappear { search.boxHasFocus = false }
    }

    private var row: some View {
        HStack(spacing: 6) {
            TextField(SearchLook.placeholder, text: $search.query)
                .textFieldStyle(.plain)
                .font(.system(size: 16))
                .padding(.leading, 9)
                .padding(.trailing, search.query.isEmpty ? 9 : 28)
                .frame(height: 32)
                .background(RoundedRectangle(cornerRadius: 8).fill(PageTokens.swiftUI("paper")))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(focused ? you : line, lineWidth: focused ? 2 : 1))
                .overlay(alignment: .trailing) {
                    // The page's box is a search field: it shows a clear button once there are words in it.
                    if !search.query.isEmpty {
                        Button { search.query = ""; focused = true } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(muted) }
                            .buttonStyle(.plain).padding(.trailing, 8)
                            .accessibilityLabel("Clear").accessibilityIdentifier("native-reader-search-clear")
                    }
                }
                .focused($focused)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
                #endif
                .onSubmit { search.submit(backwards: Self.shiftHeld) }
                .accessibilityLabel(SearchLook.toggleLabel)
                .accessibilityIdentifier("native-reader-search-input")
            Text(search.count)
                .font(.system(size: 12).monospacedDigit()).foregroundStyle(muted).lineLimit(1).fixedSize()
                .help(search.countHelp)
                .accessibilityIdentifier("native-reader-search-count")
            Button("\u{2191}") { search.step(-1) }
                .buttonStyle(SearchButtonStyle()).disabled(!search.canStep).help(SearchLook.previousHelp).accessibilityLabel(SearchLook.previousLabel)
                .accessibilityIdentifier("native-reader-search-previous")
            Button(SearchLook.nextGlyph) { search.step(1) }
                .buttonStyle(SearchButtonStyle()).disabled(!search.canStep).help(SearchLook.nextHelp).accessibilityLabel(SearchLook.nextLabel)
                .accessibilityIdentifier("native-reader-search-next")
            Button(SearchLook.listWords) { search.toggleList() }
                .buttonStyle(SearchButtonStyle(pressed: search.listShown && search.canStep)).disabled(!search.canStep).help(SearchLook.listHelp)
                .accessibilityIdentifier("native-reader-search-list")
            Button(SearchLook.closeGlyph) { search.close() }
                .buttonStyle(SearchButtonStyle()).help(SearchLook.closeHelp).accessibilityLabel(SearchLook.closeLabel)
                .accessibilityIdentifier("native-reader-search-close")
        }
        .frame(minHeight: 32)
    }

    private var chips: some View {
        // The page's second line of chips starts after a break that is a flex item of its own, so the two rows are 8 pt apart (4 pt of gap on each side of the break).
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                ForEach(SearchLook.scopes, id: \.short) { s in
                    Button(s.short + (width <= SearchLook.narrow ? "" : s.long)) { search.press(scope: s.scope) }
                        .buttonStyle(SearchChipStyle(pressed: search.scope == s.scope, dimmed: s.scope == .all && search.allChipOff))
                        .help(s.scope == .all ? search.allChipHelp : s.help)
                        .accessibilityIdentifier("native-reader-search-scope-\(s.scope == .here ? "here" : "all")")
                }
            }
            FlowLayout(spacing: 4) {
                ForEach(SearchLook.whoChips, id: \.who) { c in
                    Button(c.words) { search.set(who: c.who) }
                        .buttonStyle(SearchChipStyle(pressed: search.who == c.who))
                        .help(c.help)
                        .accessibilityIdentifier("native-reader-search-who-\(c.who.rawValue)")
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(SearchLook.groupLabel)
    }

    /// Shift held when Return was pressed (Shift+Enter goes to the previous match). The phone has no such key.
    static var shiftHeld: Bool {
        #if os(macOS)
        NSEvent.modifierFlags.contains(.shift)
        #else
        false
        #endif
    }
}

/// A button of the row: `.search-row button`, 30 pt tall, a line around it, blue and washed while pressed (`aria-pressed`).
struct SearchButtonStyle: ButtonStyle {
    var pressed = false

    func makeBody(configuration: Configuration) -> some View { SearchButtonBody(configuration: configuration, pressed: pressed) }
}

private struct SearchButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let pressed: Bool
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        configuration.label
            .font(.system(size: 13))
            .lineLimit(1)
            .padding(.horizontal, 8)
            .frame(height: 30)
            .foregroundStyle(pressed ? PageTokens.swiftUI("you") : PageTokens.swiftUI("ink"))
            .background(shape.fill(pressed ? PageTokens.swiftUI("you-wash") : configuration.isPressed ? Color.gray.opacity(0.16) : PageTokens.swiftUI("paper")))
            .overlay(shape.strokeBorder(pressed ? PageTokens.swiftUI("you") : PageTokens.swiftUI("line")))
            .opacity(enabled ? 1 : 0.45)
            .contentShape(shape)
    }
}

/// A chip of the panel: `.search-chips .btn`, 12 pt with 3 and 7 pt of padding.
struct SearchChipStyle: ButtonStyle {
    var pressed = false
    /// The All conversations chip while this conversation has its own search (`aria-disabled`): it stays pressable, to say why, and reads as off.
    var dimmed = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        configuration.label
            .font(.system(size: 12))
            .lineLimit(1)
            .padding(.horizontal, 7)
            .frame(height: 26)   // 12 pt on the page's 1.5 line height, 3 pt of padding and the 1 pt border, above and below
            .foregroundStyle(pressed ? PageTokens.swiftUI("you") : PageTokens.swiftUI("ink"))
            .background(shape.fill(pressed ? PageTokens.swiftUI("you-wash") : configuration.isPressed ? Color.gray.opacity(0.16) : PageTokens.swiftUI("paper")))
            .overlay(shape.strokeBorder(pressed ? PageTokens.swiftUI("you") : PageTokens.swiftUI("line")))
            .opacity(dimmed ? 0.6 : 1)
            .contentShape(shape)
    }
}

extension View {
    /// Esc in the panel closes the search (the Mac's `onExitCommand`; the phone has no Esc).
    @ViewBuilder func escapeCloses(_ close: @escaping () -> Void) -> some View {
        #if os(macOS)
        self.onExitCommand(perform: close)
        #else
        self
        #endif
    }
}

/// The list of matches: grouped by conversation across all of them, at most 300 rows, each a bold label, the time, its chips and the words around the match.
struct SearchResults: View {
    @ObservedObject var search: SearchModel
    let maxHeight: CGFloat

    /// One group of rows: a conversation's, with its head, or the whole list of a search of this conversation.
    struct Section_: Identifiable {
        let id: String
        let group: (name: String, count: Int)?
        var rows: [SearchModel.ListRow]
    }

    private var sections: [Section_] {
        var out: [Section_] = []
        for r in search.listRows {
            if r.group != nil || out.isEmpty { out.append(Section_(id: r.id, group: r.group, rows: [r])) } else { out[out.count - 1].rows.append(r) }
        }
        return out
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    ForEach(sections) { section in
                        Section {
                            ForEach(section.rows) { row in SearchRow(search: search, hit: row.hit, current: row.hit.key == search.current).id(row.id) }
                        } header: {
                            if let g = section.group { SearchGroupHead(name: g.name, count: g.count) }
                        }
                    }
                    if search.hasMore {
                        Text(SearchLook.capLine(search.hits.count))
                            .font(.system(size: 12)).foregroundStyle(PageTokens.swiftUI("muted"))
                            .padding(.horizontal, 9).padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .overlay(alignment: .top) { PageTokens.swiftUI("line").frame(height: 1) }
                            .accessibilityIdentifier("native-reader-search-more")
                    }
                }
            }
            .frame(maxHeight: maxHeight)
            .fixedSize(horizontal: false, vertical: true)
            .background(RoundedRectangle(cornerRadius: 10).fill(PageTokens.swiftUI("paper")))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(PageTokens.swiftUI("line")))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .accessibilityIdentifier("native-reader-search-results")
            .onAppear { if let k = search.listRows.first(where: { $0.hit.key == search.current }) { proxy.scrollTo(k.id, anchor: .center) } }
        }
    }
}

struct SearchGroupHead: View {
    let name: String
    let count: Int

    var body: some View {
        HStack(spacing: 6) {
            Text(name).lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
            Text(String(count))
        }
        .font(.system(size: 12, weight: .bold))
        .foregroundStyle(PageTokens.swiftUI("muted"))
        .padding(.horizontal, 9).padding(.vertical, 3)
        .background(PageTokens.swiftUI("wash"))
        .overlay(alignment: .bottom) { PageTokens.swiftUI("line").frame(height: 1) }
    }
}

struct SearchRow: View {
    @ObservedObject var search: SearchModel
    let hit: FindHit
    let current: Bool

    var body: some View {
        Button { search.choose(hit) } label: {
            VStack(alignment: .leading, spacing: 0) {
                FlowLayout(spacing: 6) {
                    Text(hit.label).font(.system(size: 12, weight: .bold)).foregroundStyle(PageTokens.swiftUI("ink"))
                    Text(TurnTextMaker.when(hit.at)).font(.system(size: 12)).foregroundStyle(PageTokens.swiftUI("muted"))
                    if hit.needs { chip(SearchLook.needsYou, needs: true) }
                    if hit.folded { chip(SearchLook.foldedWake, needs: false) }
                    if search.isPinned(hit) { chip(SearchLook.pinned, needs: false) }
                    if hit.count > 1 { Text("\u{00B7} \(hit.count)x").font(.system(size: 12)).foregroundStyle(PageTokens.swiftUI("muted")) }
                }
                if let s = search.snippet(hit) { Text(Self.attributed(s)).font(.system(size: 14)).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading) }
            }
            .padding(.horizontal, 9).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(current ? PageTokens.swiftUI("you-wash") : Color.clear)
            .overlay(alignment: .top) { PageTokens.swiftUI("line").frame(height: 1) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("native-reader-search-row")
        .accessibilityAddTraits(current ? .isSelected : [])
    }

    /// `.chip.needs` (the yellow wash) and `.chip.reminder` (the grey one).
    private func chip(_ words: String, needs: Bool) -> some View {
        Text(words).font(.system(size: 11, weight: needs ? .bold : .semibold)).lineLimit(1)
            .padding(.horizontal, 7).padding(.vertical, 1)
            .foregroundStyle(PageTokens.swiftUI(needs ? "ask" : "muted"))
            .background(Capsule().fill(PageTokens.swiftUI(needs ? "ask-wash" : "code")))
    }

    /// The words around the match with every word marked, and an ellipsis at an end that was cut.
    static func attributed(_ s: FindRules.Snippet) -> AttributedString {
        var out = AttributedString(s.cutBefore ? "\u{2026} " : "")
        for p in s.pieces {
            var a = AttributedString(p.text)
            if p.hit { a.backgroundColor = SearchLook.hit.swiftUI; a.foregroundColor = SearchLook.hitText.swiftUI }
            out += a
        }
        if s.cutAfter { out += AttributedString(" \u{2026}") }
        return out
    }
}
