// The reader's header (parity slice Q4, decision E14; the picker, star and jumps are slice C2's, ROADMAP N133): the page's header, open or folded.
//   Folded: the picker, the star and the live badge (slice Q1), the Tasks and Queue icons, find and the chevron; under them your previous message, your next, the next ask, the icons
//   for the files, the answer sheet and the marks, then Follow. Above 640 pt the two are one line, with the Synced line under it.
//   A Watch column has the title in the picker's place, keeps the Tasks and Queue icons with the others, and has no Follow.
//   Open: the title row, then `ReaderHeaderOpen.swift` (the Synced line, the tabs, the pills, the origin and count lines).
// Open above 440 pt and folded at or below it, until the chevron is pressed; the choice then wins. `ReaderView.swift`'s bottom half belongs to the message
// bar's slice, so the two never meet. Foundation and SwiftUI: macOS and iOS.
import SwiftUI

struct ReaderHeader: View {
    @ObservedObject var model: ReaderModel
    @ObservedObject var choice: HeaderChoice
    /// The search panel's state (slice Q5 part B): while it is on, the header is the folded one.
    @ObservedObject var search: SearchModel
    /// The header's own width, 0 until it has been laid out once.
    @State private var width: CGFloat = 0
    /// The reader's height, for the list of matches (58 % of it).
    var height: CGFloat = 800

    init(model: ReaderModel, height: CGFloat = 800) {
        self.model = model
        self.choice = model.headerChoice
        self.search = model.search
        self.height = height
    }

    /// The page's `paintBar`: the tabs and controls fold away while searching, so the row and its list have the screen. The chevron's own choice is not changed.
    private var open: Bool { HeaderRules.open(width: Double(width), chosen: choice.open) && !search.isOpen }
    private var oneLine: Bool { Double(width) > HeaderRules.oneLineWidth }
    private var title: String { model.title.isEmpty ? "Reader" : model.title }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            titleRow.frame(minHeight: 28)
            if open {
                ReaderHeaderOpen(model: model, marks: model.marks, copy: model.copyOnSelect)
            } else {
                // While searching at 640 pt or less the second line (the jumps and the icons) is out, and from 440 pt down the Synced line (`.bar.searching`).
                if !oneLine && !search.isOpen { HeaderQuickRow(model: model, marks: model.marks) }
                // On a narrow column the folded header keeps the Synced line out, unless it has a warning.
                if (oneLine || model.syncFailing) && !(search.isOpen && Double(width) <= 440) { HeaderSyncLine(model: model) }
            }
            if model.showsMachineLines && !search.isOpen { HeaderMachineLines(machines: model.machines) }
            if search.isOpen { SearchPanel(search: search, width: width, height: height) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(GeometryReader { g in
            Color.clear
                .onAppear { width = g.size.width }
                .onChange(of: g.size.width) { _, new in width = new }
        })
    }

    private var titleRow: some View {
        HStack(spacing: 8) {
            // On the Documents view the file picker stands where the session picker is: a session is chosen from the Conversation.
            if model.documentsOpen {
                DocumentPicker(model: model)
            } else if model.hasPicker {
                ConversationPicker(model: model, title: title)
                machineChip
                StarButton(model: model)
            } else {
                machineChip
                Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
            }
            // The page's `#live` (slice Q1): after the star at every width; the picker is what gives way.
            ReaderBadgeView(model: model)
            Spacer(minLength: 4)
            // The buttons keep their size: at the narrowest column the title is what gives way.
            HStack(spacing: 4) {
                if !open && oneLine { HeaderQuickItems(model: model, marks: model.marks, tasksAndQueue: true) }
                // Narrower, as on the page: the Tasks and Queue icons go up beside find, so a queue does not cost the header a third line.
                if !open && !oneLine && model.hasPicker && !search.isOpen {
                    HeaderTasksButton(model: model)
                    HeaderByTaskButton(model: model)
                    if !model.documentsOpen { MarksHeaderButton(model: model, marks: model.marks, panel: .queue, onlyCounted: true) }
                }
                if open && model.hasAnswerSheet { HeaderSheetLink(model: model) }
                if !model.documentsOpen {
                    // The page's `#search-toggle`: it opens the search panel, and closes it again; lit while the search is on.
                    Button { if search.isOpen { search.close() } else { search.open() } } label: { Image(systemName: "magnifyingglass") }
                        .buttonStyle(.borderless)
                        .foregroundStyle(search.isOpen ? PageTokens.swiftUI("you") : Color.primary)
                        // `.search-toggle[aria-expanded="true"]`: the blue wash and the blue line, drawn outside the icon so the title row keeps its size.
                        .background(RoundedRectangle(cornerRadius: 8).fill(search.isOpen ? PageTokens.swiftUI("you-wash") : Color.clear).padding(EdgeInsets(top: -5, leading: -3, bottom: -5, trailing: -3)))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(search.isOpen ? PageTokens.swiftUI("you") : Color.clear).padding(EdgeInsets(top: -5, leading: -3, bottom: -5, trailing: -3)))
                        .help(SearchLook.toggleHelp)
                        .accessibilityLabel(SearchLook.toggleLabel)
                        .accessibilityAddTraits(search.isOpen ? .isSelected : [])
                        .accessibilityIdentifier("native-reader-find")
                        .disabled(model.phase != .ready)
                }
                chevron
            }
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    /// Which machine the conversation is on, when it is not this one; in a Watch column too. It sits by the conversation's name and away from
    /// `live`, since side by side they would read as that machine being live: after the picker, with the star between, and before the name in a
    /// Watch column, which has no star.
    @ViewBuilder private var machineChip: some View {
        if let machine = model.farMachine, !model.documentsOpen { MachineChip(machine: machine, machines: model.machines) }
    }

    private var chevron: some View {
        // While searching the chevron closes the search (`bar-toggle`'s handler); the saved choice is not touched.
        let words = search.isOpen ? SearchLook.closeLabel : open ? "Hide the tabs and controls" : "Show the tabs and controls"
        return Button { if search.isOpen { search.close() } else { choice.choose(!open) } } label: { Image(systemName: open ? "chevron.up" : "chevron.down").frame(width: 16, height: 16) }
            .buttonStyle(HeaderPillStyle())
            .help(words)
            .accessibilityLabel(words)
            .accessibilityIdentifier("native-reader-header-toggle")
    }
}

/// The page's `.mchip`: the name of the machine a conversation is on, muted and dashed while that machine does not answer.
struct MachineChip: View {
    let machine: String
    let machines: [MachineStatus]

    var body: some View {
        let up = FarRules.isUp(machine, in: machines)
        Text(FarRules.label(of: machine, in: machines))
            .font(.system(size: 11, weight: .semibold))
            .lineLimit(1).truncationMode(.middle)
            .foregroundStyle(PageTokens.swiftUI(up ? "ink" : "muted"))
            .padding(.horizontal, 8).padding(.vertical, 2)
            .background(PageTokens.swiftUI("wash"), in: Capsule())
            .overlay(Capsule().strokeBorder(PageTokens.swiftUI("line"), style: StrokeStyle(lineWidth: 1, dash: up ? [] : [3, 2])))
            .frame(maxWidth: 160)
            .fixedSize(horizontal: true, vertical: false)
            .help(FarRules.chipHelp(machine, in: machines))
            .accessibilityLabel(FarRules.chipHelp(machine, in: machines))
            .accessibilityIdentifier("native-reader-machine-chip")
    }
}

/// The page's `#machines`: one line for each linked machine, with a dot for how it is. Nothing on a node with no links.
struct HeaderMachineLines: View {
    let machines: [MachineStatus]

    var body: some View {
        let lines = MachineLine.lines(machines)
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(lines, id: \.id) { line in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Circle().fill(PageTokens.swiftUI(line.tone == .ok ? "ok" : "open")).frame(width: 8, height: 8).accessibilityHidden(true)
                        Text(line.text)
                            .font(.system(size: 12, weight: line.tone == .bad ? .semibold : .regular))
                            .foregroundStyle(PageTokens.swiftUI(line.tone == .ok ? "muted" : line.tone == .warn ? "ink" : "open"))
                            .fixedSize(horizontal: false, vertical: true)
                            .help(line.title)
                    }
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("native-reader-machine-lines")
        }
    }
}

/// The folded header's second line: it wraps rather than cut a button short.
struct HeaderQuickRow: View {
    @ObservedObject var model: ReaderModel
    @ObservedObject var marks: MarksModel

    var body: some View {
        FlowLayout(spacing: 4, centered: true) { HeaderQuickItems(model: model, marks: marks, tasksAndQueue: !model.hasPicker) }
    }
}

/// The jumps, then the icons in the page's order (Documents, Tasks, Answer sheet, Pins, Queue while something is queued, Hidden while something is
/// hidden), then Follow. By task (slice Q6) comes after Tasks, and only while the conversation has tasks.
struct HeaderQuickItems: View {
    @ObservedObject var model: ReaderModel
    @ObservedObject var marks: MarksModel
    /// False where the title row has them.
    let tasksAndQueue: Bool

    var body: some View {
        // On the Documents view the header holds what acts on files, and the way back.
        if model.documentsOpen {
            Button { model.open(tab: .conversation) } label: { Image(systemName: "text.bubble") }
                .buttonStyle(.borderless)
                .help("Conversation")
                .accessibilityLabel("Conversation")
                .accessibilityIdentifier("native-reader-tab-conversation")
        } else {
            JumpButtons(model: model)
        }
        FilesHeaderButton(model: model)
        if tasksAndQueue { HeaderTasksButton(model: model) }
        if tasksAndQueue { HeaderByTaskButton(model: model) }
        if model.hasAnswerSheet { HeaderSheetIcon(model: model) }
        if !model.documentsOpen {
            MarksHeaderButton(model: model, marks: marks, panel: .pins)
            if tasksAndQueue { MarksHeaderButton(model: model, marks: marks, panel: .queue, onlyCounted: true) }
            HiddenHeaderButton(model: model, marks: marks)
        }
        if !model.documentsOpen, model.hasPicker, let on = model.follows {
            Button("Follow") { model.press(.follow) }
                .buttonStyle(HeaderPillStyle(pressed: on))
                .help(HeaderRules.followHelp)
                .accessibilityAddTraits(on ? .isSelected : [])
                .accessibilityIdentifier("native-reader-follow")
        }
    }
}

/// The folded header's Tasks icon, for a conversation a board reads.
struct HeaderTasksButton: View {
    @ObservedObject var model: ReaderModel

    var body: some View {
        if let tab = model.headerTabs.first(where: { $0.kind == .tasks }) {
            Button { model.open(tab: .tasks) } label: { Image(systemName: "checklist") }
                .buttonStyle(.borderless)
                .help(tab.help)
                .accessibilityLabel(tab.label)
                .accessibilityIdentifier("native-reader-tab-tasks")
                .disabled(!model.canOpen(tab: .tasks))
        }
    }
}

/// The folded header's By task icon (the page's `#tasks-quick`, a funnel): a link to the web page at this conversation, shown while the conversation has tasks.
struct HeaderByTaskButton: View {
    @ObservedObject var model: ReaderModel

    var body: some View {
        if model.hasTasks && !model.documentsOpen {
            Button { model.openByTask() } label: { Image(systemName: "line.3.horizontal.decrease") }
                .buttonStyle(.borderless)
                .help(model.byTaskDisabledReason ?? HeaderRules.byTaskHelp)
                .accessibilityLabel("By task")
                .accessibilityIdentifier("native-reader-by-task-icon")
                .disabled(model.byTaskDisabledReason != nil)
        }
    }
}

/// The open header's "Answer sheet", at the right of the title row, while the conversation has a sheet.
struct HeaderSheetLink: View {
    @ObservedObject var model: ReaderModel

    var body: some View {
        Button("Answer sheet \u{2192}") { model.openNewestAnswerSheet() }
            .buttonStyle(.borderless)
            .font(.system(size: 12, weight: .semibold))
            .help("Answer sheet")
            .disabled(model.phase != .ready)
            .accessibilityIdentifier("native-reader-sheet-link")
    }
}

/// The same in the folded header, as an icon.
struct HeaderSheetIcon: View {
    @ObservedObject var model: ReaderModel

    var body: some View {
        Button { model.openNewestAnswerSheet() } label: { Image(systemName: "list.clipboard") }
            .buttonStyle(.borderless)
            .help("Answer sheet")
            .accessibilityLabel("Answer sheet")
            .accessibilityIdentifier("native-reader-sheet-link")
            .disabled(model.phase != .ready)
    }
}

/// "Synced 20:03" and Sync, or since when and why it has not synced.
struct HeaderSyncLine: View {
    @ObservedObject var model: ReaderModel

    var body: some View {
        HStack(spacing: 8) {
            Text(model.syncLine)
                .font(.system(size: 11, weight: model.syncFailing ? .semibold : .regular))
                .foregroundStyle(model.syncFailing ? Color.primary : Color.secondary)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                .help(model.syncHelp)
                .accessibilityIdentifier("native-reader-synced")
            Button(model.isSyncing ? "Syncing\u{2026}" : "Sync") { Task { await model.sync() } }
                .buttonStyle(HeaderPillStyle())
                .fixedSize()
                .disabled(model.isSyncing)
                .accessibilityIdentifier("native-reader-sync")
        }
    }
}

/// One thing at a time, the most urgent first: what a jump or the star says for a moment, a pin that found no turn, the build of the rest of the
/// conversation, and otherwise the count line. The folded header has no count line, so there only the first three show, over the top of the text,
/// and nothing below moves.
struct ReaderHeaderStatus: View {
    @ObservedObject var model: ReaderModel
    var counts = true

    var body: some View {
        if let note = model.jumpNotice {
            // Over the text there is no tooltip to read a cut note from, so there it wraps.
            Text(note).foregroundStyle(.secondary).lineLimit(counts ? 1 : 3).truncationMode(.tail).fixedSize(horizontal: false, vertical: !counts)
                .help(note).accessibilityIdentifier("native-reader-notice")
        } else if model.pinMissed {
            Text("That turn is not in this conversation").foregroundStyle(.secondary).lineLimit(counts ? 1 : 2)
        } else if model.loadingEarlier {
            HStack(spacing: 4) {
                ProgressView().controlSize(.small)
                Text("Loading earlier turns \u{00B7} \(model.countLine)").foregroundStyle(.secondary).lineLimit(1)
            }
        } else if let line = model.earlierFailedLine {
            Text(line).foregroundStyle(.secondary).lineLimit(counts ? 2 : 3).fixedSize(horizontal: false, vertical: true)
        } else if counts && model.phase == .ready {
            // The whole line when there is room for it, else the shorter forms (a 300 pt column has room for about 25 characters).
            ViewThatFits(in: .horizontal) {
                ForEach(model.countLines, id: \.self) { line in Text(line).fixedSize(horizontal: true, vertical: false) }
            }
            .foregroundStyle(.secondary).lineLimit(1).help(model.countLine).accessibilityIdentifier("native-reader-count")
        }
    }

    /// Whether the folded header has something to say.
    @MainActor static func hasNote(_ model: ReaderModel) -> Bool { model.jumpNotice != nil || model.pinMissed || model.loadingEarlier || model.earlierFailedLine != nil }
}

/// The folded header's note, over the top of the text: what the status line would say, and "Copied" after a copy on select.
struct ReaderHeaderNote: View {
    @ObservedObject var model: ReaderModel
    @ObservedObject var choice: HeaderChoice
    @ObservedObject var copy: CopyOnSelect
    let width: CGFloat

    var body: some View {
        if let note = HeaderRules.foldedNote(open: HeaderRules.open(width: Double(width), chosen: choice.open), copied: copy.copied, hasStatus: ReaderHeaderStatus.hasNote(model)) {
            Group {
                if note == .copied {
                    Text("Copied").foregroundStyle(.secondary).accessibilityIdentifier("native-reader-copied")
                } else {
                    ReaderHeaderStatus(model: model, counts: false)
                }
            }
                .font(.system(size: 11))
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                .padding(8)
        }
    }
}

/// The header's bordered button: blue and washed while a toggle is on, as the page's pressed button.
struct HeaderPillStyle: ButtonStyle {
    var pressed = false
    var bordered = true

    func makeBody(configuration: Configuration) -> some View { HeaderPillBody(configuration: configuration, pressed: pressed, bordered: bordered) }
}

private struct HeaderPillBody: View {
    let configuration: ButtonStyleConfiguration
    let pressed: Bool
    let bordered: Bool
    @Environment(\.isEnabled) private var enabled

    #if os(iOS)
    private let height: CGFloat = 32
    #else
    private let height: CGFloat = 24
    #endif

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        configuration.label
            .font(.system(size: 12))
            .lineLimit(1)
            .padding(.horizontal, 8)
            .frame(minHeight: height)
            .foregroundStyle(pressed ? Color.accentColor : Color.primary)
            .background(shape.fill(pressed ? Color.accentColor.opacity(0.12) : configuration.isPressed ? Color.gray.opacity(0.16) : Color.clear))
            .overlay(shape.strokeBorder(Color.gray.opacity(bordered ? 0.3 : 0)))
            .opacity(enabled ? 1 : 0.4)
            .contentShape(shape)
    }
}

/// The title as a menu of the conversations the reader's index lists: starred first, then the ones a live pane runs, then closed panes. A choice shows
/// that conversation. The title is cut short first when the column is narrow; the buttons beside it are not.
struct ConversationPicker: View {
    @ObservedObject var model: ReaderModel
    let title: String

    var body: some View {
        let sections = model.pickerSections
        Menu {
            if sections.isEmpty {
                Button(model.pickerEmptyLine) {}.disabled(true)
            }
            ForEach(sections, id: \.part) { section in
                Section(section.title) {
                    ForEach(section.rows, id: \.id) { row in
                        // A toggle is how a menu draws a check mark, on the Mac and on the iPhone: the one on screen is checked.
                        Toggle(row.text, isOn: Binding(get: { row.checked }, set: { _ in model.choose(conversation: row.id) }))
                    }
                }
            }
        } label: {
            #if os(macOS)
            Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.tail)
            #else
            // The phone's menu label has no indicator of its own (and takes the tint of a link, like the buttons beside it): a chevron says it is a menu.
            HStack(spacing: 4) {
                Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.tail)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
            }
            #endif
        }
        .menuStyle(.borderlessButton)
        .accessibilityIdentifier("native-reader-picker")
    }
}

/// Stars or unstars the conversation on screen. Off, with the reason in its help text, while the writes setting is off. A far conversation's star
/// that its machine cannot take now stays pressable, as the page's: the press says why, and so does the help text.
struct StarButton: View {
    @ObservedObject var model: ReaderModel

    var body: some View {
        Button { Task { await model.toggleStar() } } label: {
            Image(systemName: model.isStarred ? "star.fill" : "star").foregroundStyle(model.isStarred ? Color.orange : Color.secondary)
        }
        .buttonStyle(.borderless)
        .disabled(!model.canStar)
        .help(model.starDisabledReason ?? model.starRefusal ?? (model.isStarred ? "Unstar this session: it leaves the Starred group at the top of the picker" : "Star this session: keep it at the top of the picker"))
        .accessibilityIdentifier("native-reader-star")
    }
}

/// The folded header's jumps: your previous message, your next, the next reply that needs you. On the Mac the keys `k`, `j` and `n` do the same while the
/// text has the key; the help text says so.
struct JumpButtons: View {
    @ObservedObject var model: ReaderModel

    private var ready: Bool { model.phase == .ready && model.turnCount > 0 }

    var body: some View {
        button("\u{2191} You", "Previous message from you", key: "k", id: "native-reader-jump-previous") { model.jump(.previousMine) }
        button("You \u{2193}", "Next message from you", key: "j", id: "native-reader-jump-next") { model.jump(.nextMine) }
        button("Ask \u{2193}", "Next reply that needs you", key: "n", id: "native-reader-jump-ask") { model.jump(.nextAsk) }
    }

    private func button(_ label: String, _ help: String, key: String, id: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(label) }
            .buttonStyle(HeaderPillStyle())
            .fixedSize()
            .disabled(!ready)
            .help(Self.help(help, key: key))
            .accessibilityLabel(help)
            .accessibilityIdentifier(id)
    }

    static func help(_ text: String, key: String) -> String {
        #if os(macOS)
        "\(text) (\(key))"
        #else
        text
        #endif
    }
}
