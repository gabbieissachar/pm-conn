// The native answer sheet (slice D4, ROADMAP N138): what the reader's lite page shows as its own page (`questionnaire.html`), drawn over the reader's column. A card for
// each question with its choices (the recommended one starred), "Write my own", the notes, what a typed ask adds, what the session already answered (locked until
// "Answer again"), and under the cards a dock with the exact line Send types, the count, Fill recommended, Clear, Copy and Send. "Original reply" floats over the lower part
// of the sheet. A card over the column on the Mac, the whole column on the iPhone. It draws `AnswerSheetModel` and calls it for every change; it holds no rule of its own.
import SwiftUI

/// The height of the cards' content, so the sheet is as tall as what it shows (up to the column) instead of always filling it.
private struct ContentHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct AnswerSheetView: View {
    @ObservedObject var sheet: AnswerSheetModel
    @State private var contentHeight: CGFloat = 0

    private var mac: Bool {
        #if os(macOS)
        true
        #else
        false
        #endif
    }
    /// Every control is at least 44 pt tall on the iPhone.
    private var minTap: CGFloat? { mac ? nil : 44 }
    /// On the iPhone the original reply takes the whole sheet under the title (a floating card would be too small to read), and the dock waits.
    private var readingReply: Bool { !mac && sheet.replyOpen }

    var body: some View {
        if sheet.isOpen {
            ZStack {
                if mac { Color.black.opacity(0.28).contentShape(Rectangle()).onTapGesture { sheet.close() }.accessibilityHidden(true) }
                card
            }
            .transition(.opacity)
            .accessibilityIdentifier("native-reader-answer-sheet")
        }
    }

    private var card: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
            if sheet.phase == .ready, sheet.current != nil, !sheet.isFinished, !readingReply {
                Divider()
                Dock(sheet: sheet)
            }
        }
        .frame(maxWidth: mac ? 560 : .infinity, maxHeight: mac ? nil : .infinity)
        .background(SheetColors.page)
        .clipShape(RoundedRectangle(cornerRadius: mac ? 12 : 0, style: .continuous))
        .overlay { if mac { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.gray.opacity(0.3), lineWidth: 0.5) } }
        .shadow(color: .black.opacity(mac ? 0.25 : 0), radius: 16, y: 4)
        .padding(mac ? 24 : 0)
    }

    // MARK: The header

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("Answer sheet").font(.system(size: 15, weight: .bold)).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                if let q = sheet.current, !q.reply.isEmpty {
                    Button { sheet.replyOpen.toggle() } label: { Text("Original reply").font(.system(size: 12, weight: .semibold)).padding(.horizontal, 8).padding(.vertical, 4).frame(minHeight: minTap) }
                        .buttonStyle(.borderless)
                        .background(sheet.replyOpen ? Color.accentColor.opacity(0.16) : Color.clear, in: Capsule())
                        .help("The reply this sheet was made from, over the sheet")
                        .accessibilityIdentifier("native-reader-answer-sheet-reply-button")
                }
                close
            }
            if sheet.sheets.count > 1, let q = sheet.current { picker(q) }
            // The picker's line says the same (the agent and the time), so the line under the title is for a conversation with one sheet only, and for a kept copy
            // of another machine's, which it alone says.
            if sheet.current != nil && (sheet.sheets.count <= 1 || sheet.isKeptCopy) { Text(sheet.meta).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1) }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
    }

    /// The conversation's sheets, newest first. A pop-up button on the Mac; on the iPhone a menu whose label is one line, since the system's own wraps.
    @ViewBuilder private func picker(_ q: AnswerSheet) -> some View {
        #if os(macOS)
        Picker("Answer sheet", selection: Binding(get: { sheet.openID ?? "" }, set: { sheet.select($0) })) {
            ForEach(sheet.sheets) { other in Text(sheet.choiceLabel(other)).tag(other.id) }
        }
        .pickerStyle(.menu).labelsHidden().accessibilityIdentifier("native-reader-answer-sheet-picker")
        #else
        Menu {
            ForEach(sheet.sheets) { other in
                Button { sheet.select(other.id) } label: {
                    if other.id == q.id { Label(sheet.choiceLabel(other), systemImage: "checkmark") } else { Text(sheet.choiceLabel(other)) }
                }
            }
        } label: {
            HStack(spacing: 8) {
                Text(sheet.choiceLabel(q)).font(.system(size: 13)).foregroundStyle(.primary).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 44)
            .background(Color.gray.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .accessibilityLabel("Answer sheet").accessibilityValue(sheet.choiceLabel(q)).accessibilityIdentifier("native-reader-answer-sheet-picker")
        #endif
    }

    /// Escape closes the original reply first, then the sheet (the page's order).
    @ViewBuilder private var close: some View {
        if sheet.replyOpen {
            Button { sheet.close() } label: { Text("Close").frame(minHeight: minTap) }.buttonStyle(.borderless).accessibilityIdentifier("native-reader-answer-sheet-close")
        } else {
            Button { sheet.close() } label: { Text("Close").frame(minHeight: minTap) }.buttonStyle(.borderless).keyboardShortcut(.cancelAction).accessibilityIdentifier("native-reader-answer-sheet-close")
        }
    }

    // MARK: What the sheet holds

    @ViewBuilder private var content: some View {
        switch sheet.phase {
        case .closed: EmptyView()
        case .loading: ProgressView().frame(maxWidth: .infinity).padding(40)
        case .missing(let why): notice(why)
        case .failed(let why): VStack(spacing: 8) { notice(why); Button("Try Again") { sheet.retry() }.padding(.bottom, 24) }
        case .ready: if let q = sheet.current { if readingReply { ReplyPanel(sheet: sheet, q: q, full: true) } else { cards(q) } }
        }
    }

    private func notice(_ words: String) -> some View {
        Text(words).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(24)
            .accessibilityIdentifier("native-reader-answer-sheet-notice")
    }

    private func cards(_ q: AnswerSheet) -> some View {
        let replyHeight: CGFloat = sheet.replyOpen ? 320 : 96
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if let b = sheet.banner { SentBannerView(sheet: sheet, banner: b) }
                if let t = q.typed { TypedRow(typed: t) }
                Context(sheet: sheet, q: q)
                ForEach(Array(q.cards.enumerated()), id: \.offset) { i, c in
                    if let g = c.group, g < q.groups.count, i == 0 || q.cards[i - 1].group != g { GroupHead(group: q.groups[g]) }
                    CardView(sheet: sheet, card: c)
                }
                ForEach(sheet.corrections) { c in CorrectionCard(sheet: sheet, key: c.key, resolved: c.resolved, readOnly: c.readOnly) }
                Aside(sheet: sheet, q: q)
            }
            .padding(16)
            .background(GeometryReader { Color.clear.preference(key: ContentHeight.self, value: $0.size.height) })
        }
        .background(SheetColors.wash)
        .frame(minHeight: mac && sheet.replyOpen ? replyHeight : nil, maxHeight: mac ? max(contentHeight, replyHeight) : .infinity)
        .onPreferenceChange(ContentHeight.self) { contentHeight = $0 }
        .overlay(alignment: .bottom) { if sheet.replyOpen { ReplyPanel(sheet: sheet, q: q) } }
        .accessibilityIdentifier("native-reader-answer-sheet-cards")
    }
}

// MARK: The rows above and between the cards

private struct SentBannerView: View {
    @ObservedObject var sheet: AnswerSheetModel
    let banner: AnswerSheetModel.SentBanner

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            (Text(banner.text) + Text(banner.line).font(.system(size: 12, design: .monospaced))).font(.system(size: 13)).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            if banner.canReopen { Button("Answer again") { sheet.answerAgain() }.accessibilityIdentifier("native-reader-answer-sheet-again") }
        }
        .padding(8).background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityIdentifier("native-reader-answer-sheet-sent")
    }
}

private struct TypedRow: View {
    let typed: TypedAsk

    private var who: String {
        let w = typed.writer
        return [w.role.isEmpty ? "" : (w.captainDriven ? "a worker you drive" : w.role), typed.home.isEmpty ? "" : "in " + typed.home,
                w.session.isEmpty ? "" : "session " + w.session, w.task.isEmpty ? "" : "task " + w.task].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    private func check(_ ok: Bool, _ label: String) -> Text { Text((ok ? "\u{2713} " : "\u{2717} ") + label).foregroundColor(ok ? nil : SheetColors.open).fontWeight(ok ? .regular : .semibold) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Typed ask").fontWeight(.semibold).foregroundColor(.primary) + Text(" \u{00B7} written by \(who.isEmpty ? "Firstmate" : who)\(typed.createdAt.map { " \u{00B7} " + BarPointer.when($0) } ?? "") \u{00B7} record \(typed.sha)\(typed.kind.isEmpty || typed.kind == "decision" ? "" : " \u{00B7} " + typed.kind)")
            (check(typed.linked, "linked to its turn") + Text(" \u{00B7} ") + check(typed.unmodified, "file unmodified") + Text(" \u{00B7} ") + check(typed.writtenHere, "written by this conversation"))
            if !typed.chat.isEmpty {
                Text(typed.lag.isEmpty
                     ? "You answered \(SheetRules.listKeys(typed.chat)) in chat. The record is not told yet; it counts as answered here."
                     : "You answered \(SheetRules.listKeys(typed.chat)) in chat and the record was not told (\(SheetRules.listKeys(typed.lag)) over an hour ago): the leader has not run its answered call.")
                    .foregroundStyle(SheetColors.ask)
            }
        }
        .font(.system(size: 12)).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        .padding(8).background(SheetColors.card, in: RoundedRectangle(cornerRadius: 8))
        .overlay(alignment: .leading) { Rectangle().fill(Color.accentColor).frame(width: 4) }.clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityIdentifier("native-reader-answer-sheet-typed")
    }
}

private struct Context: View {
    @ObservedObject var sheet: AnswerSheetModel
    let q: AnswerSheet

    var body: some View {
        let open = sheet.contextOpen.contains(q.storeKey)
        VStack(alignment: .leading, spacing: 8) {
            Button { if open { sheet.contextOpen.remove(q.storeKey) } else { sheet.contextOpen.insert(q.storeKey) } } label: {
                HStack(spacing: 8) {
                    Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).frame(width: 12)
                    Text("What this is about").font(.system(size: 14, weight: .semibold))
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityAddTraits(.isButton).accessibilityValue(open ? "open" : "closed")
            if open { SheetMarkdownView(q.intro.isEmpty ? q.title : q.intro).equatable() }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(SheetColors.card, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(SheetColors.line, lineWidth: 0.5))
        .accessibilityIdentifier("native-reader-answer-sheet-context")
    }
}

private struct GroupHead: View {
    let group: SheetGroup

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            (Text("Review group \(group.label)").fontWeight(.bold) + Text(group.title.isEmpty ? "" : " \u{00B7} " + group.title).foregroundColor(.secondary)).font(.system(size: 14))
            if !group.text.isEmpty { SheetMarkdownView(group.text, size: 13).equatable().foregroundStyle(.secondary) }
        }
        .padding(.top, 8).frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A card's key, amber while it is open and green once it is answered.
private struct KeyChip: View {
    let key: String
    var done = false
    var body: some View {
        Text(key).font(.system(size: 12, weight: .bold, design: .monospaced)).foregroundColor(done ? SheetColors.ok : SheetColors.ask)
            .padding(.horizontal, 8).padding(.vertical, 1).background(done ? SheetColors.okWash : SheetColors.askWash, in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct CardView: View {
    @ObservedObject var sheet: AnswerSheetModel
    let card: AnswerCard
    @FocusState private var ownFocused: Bool

    private var touch: Bool {
        #if os(iOS)
        true
        #else
        false
        #endif
    }

    var body: some View {
        let sent = sheet.isSent(card), answered = sheet.isAnswered(card)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                KeyChip(key: card.key)
                SheetText.text(card.question).fontWeight(.semibold).fixedSize(horizontal: false, vertical: true)
            }
            if !card.recommended.isEmpty {
                (Text("Recommended: ").fontWeight(.semibold).foregroundColor(.primary) + SheetText.text(card.recommended, size: 13)).font(.system(size: 13)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let g = card.gate { GateLine(gate: g) }
            if let c = card.chat { Text("You answered \(card.key) in chat (\(c.value)). The record has not been told.").font(.system(size: 12)).foregroundStyle(.secondary) }
            if !sent, case let missing = sheet.missingDependencies(card), !missing.isEmpty {
                Text("Depends on \(missing.joined(separator: ", ")), not answered yet").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            FlowLayout(spacing: 8) {
                ForEach(Array(card.options.enumerated()), id: \.offset) { _, o in optionChip(o, sent: sent) }
                if sheet.showsOwnButton(card) { ownChip(sent: sent) }
            }
            if sheet.ownBoxOpen(card) {
                TextField("Your answer for \(card.key)", text: Binding(get: { sheet.ownText(card) }, set: { sheet.setOwn(card.key, $0) }), axis: .vertical)
                    .lineLimit(1...4).textFieldStyle(.plain).font(.system(size: 14)).focused($ownFocused).disabled(sent)
                    .padding(8).background(sent ? SheetColors.code : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(SheetColors.line, lineWidth: 0.5))
                    .accessibilityIdentifier("native-reader-answer-sheet-own-\(card.key)")
            }
            ForEach(Array(sheet.notes(card).enumerated()), id: \.offset) { _, o in
                (Text(o.value).font(.system(size: 12, design: .monospaced)) + Text(" ") + SheetText.text(o.note, size: 12)).font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(SheetColors.card, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(SheetColors.line, lineWidth: 0.5))
        .overlay(alignment: .leading) { if answered { Rectangle().fill(SheetColors.ok).frame(width: 4) } }
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .contain).accessibilityIdentifier("native-reader-answer-sheet-card-\(card.key)")
    }

    private func optionChip(_ o: SheetOption, sent: Bool) -> some View {
        let pressed = sheet.shown(card) == o.value
        return Button { sheet.pick(card.key, o.value) } label: {
            HStack(spacing: 4) {
                if pressed { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Color.accentColor) }
                Text(o.value).font(.system(size: 14, weight: pressed ? .semibold : .regular))
                if o.recommended { Text("\u{2605} recommended").font(.system(size: 12)).foregroundStyle(SheetColors.ask) }
            }
            .padding(.horizontal, 12).padding(.vertical, 4).frame(minHeight: touch ? 44 : 32)
            .background(pressed ? Color.accentColor.opacity(0.16) : Color.gray.opacity(0.12), in: Capsule())
            .overlay(Capsule().strokeBorder(pressed ? Color.accentColor : SheetColors.line, lineWidth: pressed ? 1.5 : 0.5))
            .opacity(sent && !pressed ? 0.55 : 1)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain).disabled(sent)
        .accessibilityLabel(o.value + (o.recommended ? ", recommended" : "")).accessibilityAddTraits(pressed ? .isSelected : [])
    }

    private func ownChip(sent: Bool) -> some View {
        let pressed = sheet.isCustom(card)
        return Button {
            sheet.openOwn(card.key)
            DispatchQueue.main.async { ownFocused = true }
        } label: {
            Text("Write my own").font(.system(size: 14, weight: pressed ? .semibold : .regular))
                .padding(.horizontal, 12).padding(.vertical, 4).frame(minHeight: touch ? 44 : 32)
                .background(pressed ? Color.accentColor.opacity(0.16) : Color.gray.opacity(0.12), in: Capsule())
                .overlay(Capsule().strokeBorder(pressed ? Color.accentColor : SheetColors.line, lineWidth: pressed ? 1.5 : 0.5))
                .opacity(sent && !pressed ? 0.55 : 1)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain).disabled(sent)
        .accessibilityAddTraits(pressed ? .isSelected : [])
    }
}

private struct GateLine: View {
    let gate: AnswerCard.Gate
    private static let says = [
        "open": "held for you in the backlog",
        "stale": "held again since this was asked, so it is a different call now",
        "closed": "no longer a call held for you (closed elsewhere)",
        "unknown": "the backlog could not be read",
    ]

    var body: some View {
        let late = gate.state == "stale" || gate.state == "closed"
        VStack(alignment: .leading, spacing: 0) {
            (Text("Backlog: \(gate.task)").fontWeight(.semibold) + Text(" - " + (Self.says[gate.state] ?? gate.state) + (gate.mode == "release" ? " (answering frees held work)" : "")))
            if !gate.reason.isEmpty { Text("Hold reason: " + gate.reason) }
        }
        .font(.system(size: 12)).foregroundStyle(late ? SheetColors.ask : Color.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// An optional correction of a call that was answered already: "You sent" and "Read as", and a box that is empty to keep the call as read.
private struct CorrectionCard: View {
    @ObservedObject var sheet: AnswerSheetModel
    let key: String
    let resolved: ResolvedCall?
    let readOnly: Bool

    var body: some View {
        let text = sheet.correctionValue(key)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                KeyChip(key: key, done: true)
                Text("Already answered. Correct it? (optional)").font(.system(size: 14, weight: .semibold))
            }
            if let r = resolved {
                (Text("You sent: ").fontWeight(.semibold).foregroundColor(.primary) + SheetText.text(r.submitted, size: 13) + Text("\n") + Text("Read as: ").fontWeight(.semibold).foregroundColor(.primary) + SheetText.text(r.decision, size: 13))
                    .font(.system(size: 13)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            TextField("Leave empty to keep \(key) as read", text: Binding(get: { text }, set: { sheet.setOwn(key, $0) }), axis: .vertical)
                .lineLimit(1...4).textFieldStyle(.plain).font(.system(size: 14)).disabled(readOnly)
                .padding(8).background(readOnly ? SheetColors.code : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(SheetColors.line, lineWidth: 0.5))
                .accessibilityIdentifier("native-reader-answer-sheet-correction-\(key)")
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(SheetColors.card, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(SheetColors.line, lineWidth: 0.5))
        .overlay(alignment: .leading) { if readOnly || !text.trimmingCharacters(in: .whitespaces).isEmpty { Rectangle().fill(SheetColors.ok).frame(width: 4) } }
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

/// What the sheet does not ask: calls the log answers already, calls that open after these, calls a typed ask no longer asks, and calls of another group.
private struct Aside: View {
    @ObservedObject var sheet: AnswerSheetModel
    let q: AnswerSheet

    private func section(_ title: String) -> some View { Text(title).font(.system(size: 13, weight: .bold)).foregroundStyle(.secondary).padding(.top, 8) }

    private func row(key: String?, _ main: Text, small: Text? = nil) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let key { KeyChip(key: key, done: true) }
                VStack(alignment: .leading, spacing: 0) { main.font(.system(size: 14)); if let small { small.font(.system(size: 12)).foregroundStyle(.secondary) } }
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 8)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !q.resolved.isEmpty {
                section("Already answered")
                ForEach(Array(q.resolved.enumerated()), id: \.offset) { _, r in row(key: r.key, SheetText.text(r.submitted), small: SheetText.text(r.decision, size: 12)) }
            }
            if !q.locked.isEmpty {
                section("Opens after these answers")
                ForEach(Array(q.locked.enumerated()), id: \.offset) { _, l in row(key: l.key, SheetText.text(l.text)).foregroundStyle(.secondary) }
            }
            if let t = q.typed, !t.closed.isEmpty {
                section("Not asked any more")
                ForEach(Array(t.closed.enumerated()), id: \.offset) { _, c in row(key: c.key, Text(c.state.replacingOccurrences(of: "-", with: " "))).foregroundStyle(.secondary) }
            }
            if !q.leftOut.isEmpty {
                section("Not on this sheet")
                row(key: nil, Text("\(q.leftOut.joined(separator: ", ")): calls of another group that this reply mentions. They are not asked here.")).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: The original reply

private struct ReplyPanel: View {
    @ObservedObject var sheet: AnswerSheetModel
    let q: AnswerSheet
    /// Filling the whole sheet under its title (the iPhone), not floating over the lower part of it.
    var full = false

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Text("Original reply").font(.system(size: 14, weight: .bold))
                    Text("asked \(BarPointer.when(q.at))").font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 4)
                    Button { sheet.replyOpen = false } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless).keyboardShortcut(.cancelAction).help("Close (Esc)").accessibilityLabel("Close the original reply")
                        .accessibilityIdentifier("native-reader-answer-sheet-reply-close")
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                Divider()
                ScrollView { SheetMarkdownView(q.reply).equatable().padding(12) }
            }
            .frame(height: full ? geo.size.height : max(160, geo.size.height * 0.62))
            .background(SheetColors.page)
            .clipShape(RoundedRectangle(cornerRadius: full ? 0 : 12, style: .continuous))
            .overlay { if !full { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.gray.opacity(0.3), lineWidth: 0.5) } }
            .shadow(color: .black.opacity(full ? 0 : 0.22), radius: 12, y: 4)
            .padding(full ? 0 : 8)
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .accessibilityIdentifier("native-reader-answer-sheet-reply")
    }
}

// MARK: The dock

/// The dock's buttons: a wash with the accent's words, and Send filled with it. Drawn here and not by the system's bordered styles so they read the same whether the
/// window is the active one or not, and so each is at least 44 pt tall on the iPhone.
private struct DockButtonStyle: ButtonStyle {
    let touch: Bool
    var prominent = false
    /// As wide as the dock (Send on a row of its own).
    var fill = false

    func makeBody(configuration: Configuration) -> some View { DockButtonLabel(configuration: configuration, touch: touch, prominent: prominent, fill: fill) }
}

private struct DockButtonLabel: View {
    let configuration: ButtonStyleConfiguration
    let touch: Bool
    let prominent: Bool
    let fill: Bool
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        configuration.label
            .font(.system(size: 14, weight: prominent ? .semibold : .regular)).lineLimit(1).fixedSize(horizontal: !fill, vertical: false)
            .padding(.horizontal, 12).frame(maxWidth: fill ? .infinity : nil).frame(minHeight: touch ? 44 : 32)
            .foregroundColor(prominent ? .white : .accentColor)
            .background(prominent ? Color.accentColor : Color.gray.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
            .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
            .contentShape(RoundedRectangle(cornerRadius: 8))
    }
}

private struct Dock: View {
    @ObservedObject var sheet: AnswerSheetModel

    private var touch: Bool {
        #if os(iOS)
        true
        #else
        false
        #endif
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            line
            Text(sheet.countText).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("native-reader-answer-sheet-count")
            // On the iPhone Send has a row of its own, as wide as the sheet, so a thumb finds it and its word never wraps.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    secondary
                    Spacer(minLength: 4)
                    sendButton(fill: false)
                }
                VStack(spacing: 8) {
                    HStack(spacing: 8) { secondary; Spacer(minLength: 0) }
                    sendButton(fill: true)
                }
            }
            // The reason Send is off, or what became of the last send; a line is always kept for it so the dock does not jump.
            Text(sheet.why?.text ?? " ").font(.system(size: 12)).foregroundStyle(sheet.why?.bad == true ? SheetColors.open : Color.secondary)
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading).accessibilityIdentifier("native-reader-answer-sheet-why")
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(SheetColors.page)
    }

    @ViewBuilder private var secondary: some View {
        Button("Fill recommended") { sheet.fill() }.buttonStyle(DockButtonStyle(touch: touch)).disabled(sheet.fillKeys.isEmpty).help(sheet.fillHelp).accessibilityIdentifier("native-reader-answer-sheet-fill")
        Button("Clear") { sheet.clear() }.buttonStyle(DockButtonStyle(touch: touch)).accessibilityIdentifier("native-reader-answer-sheet-clear")
        Button(sheet.copied == true ? "Copied" : "Copy") { sheet.copy() }.buttonStyle(DockButtonStyle(touch: touch)).disabled(sheet.message.isEmpty).accessibilityIdentifier("native-reader-answer-sheet-copy")
    }

    private func sendButton(fill: Bool) -> some View {
        Button(sheet.sendLabel) { sheet.send() }.buttonStyle(DockButtonStyle(touch: touch, prominent: true, fill: fill)).disabled(!sheet.canSend)
            .help("Send this exact text to the agent's pane").accessibilityIdentifier("native-reader-answer-sheet-send")
    }

    /// What Send types, character for character, with the pointer to the reply dimmed; the cards it leaves out are named under it.
    @ViewBuilder private var line: some View {
        let text = sheet.message
        Group {
            if text.isEmpty {
                Text("Pick an answer and the line Send types shows here.").font(.system(size: 13)).foregroundStyle(.secondary)
            } else {
                ScrollView { (Text(sheet.pointer).foregroundColor(.secondary) + Text(sheet.answers)).font(.system(size: 12.5, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(maxHeight: 80).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        .background(SheetColors.code, in: RoundedRectangle(cornerRadius: 8))
        .accessibilityIdentifier("native-reader-answer-sheet-line")
    }
}
