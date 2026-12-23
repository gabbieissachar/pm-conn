// The Watch view: 1 to 4 conversations side by side, each its own web view on the reader's lite page. It replaces the centre pane
// and the reader column while it is on (both keep their web views meanwhile, README "Both views stay alive"). Each column has a small header (the agent's
// name and Herdr's state for it) and a close button; its own scroll, and its own composer with the server's own checks, are the
// lite page's.
import SwiftUI
import ConnCore

private struct WatchSlot: Identifiable {
    let index: Int
    let column: WatchColumn?
    /// A column keeps its identity (and so its web view) when it moves or another session replaces its own.
    var id: Int { column?.id ?? -(index + 1) }
}

struct WatchArea: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var watch: WatchModel
    /// Narrower than this and the columns scroll sideways instead of squeezing the page; no column is dragged narrower than this either.
    static let minColumnWidth = CGFloat(WatchModel.minimumColumnWidth)

    var body: some View {
        VStack(spacing: 0) {
            WatchBar(watch: watch)
            Divider()
            GeometryReader { g in
                let n = watch.count
                // The columns share the row without its 1-point borders: equal until a border is dragged (`WatchWidths`).
                let available = max(0, g.size.width - CGFloat(n - 1))
                let widths = watch.columnWidths(available: Double(available)).map { CGFloat($0) }
                let slots = watch.layout.slots.enumerated().map { WatchSlot(index: $0.offset, column: $0.element) }
                let row = HStack(spacing: 0) {
                    ForEach(slots) { slot in
                        WatchColumnView(watch: watch, slot: slot).frame(width: widths[slot.index])
                        if slot.index < n - 1 { Rectangle().fill(Color.primary.opacity(0.12)).frame(width: 1) }
                    }
                }
                let rowWidth = widths.reduce(0, +) + CGFloat(n - 1)
                if rowWidth > g.size.width + 0.5 {
                    // No room for the minimum in every column: the row scrolls and every column is the minimum, so there is nothing to move between two of them.
                    ScrollView(.horizontal) { row.frame(height: g.size.height) }
                } else if watch.aloneColumn != nil {
                    // A column on its own is drawn wider than the widths the person chose (`WatchWidths.alone`), which a drag of a border would change without showing: no border to move meanwhile.
                    row
                } else {
                    row.overlay(alignment: .topLeading) {
                        // A strip over each border to grab (drag: move it; double click: equal columns again). Above the columns' web views, which would take the mouse.
                        ForEach(0..<max(0, n - 1), id: \.self) { i in
                            let lineX = widths[0...i].reduce(0, +) + CGFloat(i)
                            WatchBorderHandle(index: i,
                                              begin: { watch.beginResize(available: Double(available)) },
                                              drag: { watch.resize(border: i, by: Double($0)) },
                                              end: { watch.endResize() },
                                              reset: { watch.equalizeWidths() })
                                .frame(width: WatchBorderNSView.width, height: g.size.height)
                                .offset(x: lineX - WatchBorderNSView.lineInset)
                        }
                    }
                }
            }
        }
        .accessibilityIdentifier("watch-area")
    }
}

/// Layout > Even Column Widths: the bar's even-widths button as a menu item. A view of its own so that the item follows the widths (a menu built from the app alone would not see a drag).
struct WatchEvenWidthsMenuItem: View {
    @ObservedObject var watch: WatchModel
    let on: Bool

    var body: some View {
        Button("Even Column Widths") { watch.equalizeWidths() }.disabled(!on || !watch.canEqualizeWidths)
    }
}

private struct WatchBar: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var watch: WatchModel

    var body: some View {
        HStack(spacing: 8) {
            // The columns take the room the sidebar gives up: hide it here as well as from the toolbar and Ctrl+Cmd+S.
            Button { app.sidebarVisible.toggle() } label: { Image(systemName: "sidebar.left") }
                .buttonStyle(.borderless).help(app.sidebarVisible ? "Hide the sidebar for wider columns (⌃⌘S)" : "Show the sidebar (⌃⌘S)")
                .accessibilityIdentifier("watch-sidebar-toggle")
            Image(systemName: "rectangle.split.3x1").foregroundStyle(.secondary)
            Text("Watch").font(.system(size: 12, weight: .semibold))
            Text(WatchLayout.columnsSummary(open: watch.layout.openCount, of: watch.count)).font(.system(size: 11)).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(app.sidebarVisible ? "Click an agent to show it here" : "⌘K picks an agent to show here").font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(1)
            // A starred session no agent runs (a Craft Anything build) has no row in the sidebar to click: this lists them, and one takes a column by the column rule.
            let starred = app.starredWithoutAgent
            if !starred.isEmpty {
                Menu { ForEach(starred) { s in Button(app.privacy ? "Starred session" : s.label) { app.openStarred(s.conv) } } } label: { Image(systemName: "star") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help("Show a starred session no agent runs in a column")
                    .accessibilityIdentifier("watch-starred")
            }
            Menu { WatchPresetMenuItems(watch: watch) } label: { Image(systemName: "bookmark") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("Save the columns as a preset, or load one")
                .accessibilityIdentifier("watch-presets")
            // The double click on a border, as a button: every column of this count the same width again. Off while they already are, and left out with one column (no border to move).
            if watch.count > 1 {
                Button { watch.equalizeWidths() } label: { Image(systemName: "distribute.horizontal") }
                    .buttonStyle(.borderless).disabled(!watch.canEqualizeWidths)
                    .help(watch.canEqualizeWidths ? "Make every column the same width again" : "The columns are all the same width")
                    .accessibilityLabel("Even column widths")
                    .accessibilityIdentifier("watch-even-widths")
            }
            Picker("Columns", selection: Binding(get: { watch.count }, set: { app.setWatchCount($0) })) {
                ForEach(Array(WatchLayout.allowedCounts), id: \.self) { Text("\($0)").tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 32 * CGFloat(WatchLayout.allowedCounts.count))
            .help("How many columns, 1 to 4 (remembered)")
            .accessibilityIdentifier("watch-count")
        }
        .padding(.horizontal, 12).frame(height: 32)
        .accessibilityIdentifier("watch-bar")
    }
}

private struct WatchColumnView: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var watch: WatchModel
    let slot: WatchSlot
    @State private var flash = 0.0

    var body: some View {
        VStack(spacing: 0) {
            if let column = slot.column, let view = app.ext.columnView(column, index: slot.index, watch: watch) {
                view
            } else if let column = slot.column {
                header(column)
                Divider()
                WatchCueStrip(watch: watch, column: column, index: slot.index)
                switch watch.pane(for: column) {
                case let box as WebBox: WatchWebPane(box: box)
                case let native as NativeColumnPane: NativeWatchPane(pane: native)
                default: Spacer()
                }
            } else {
                emptyColumn
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.accentColor, lineWidth: 3).opacity(flash).allowsHitTesting(false))
        .onChange(of: slot.column.flatMap { watch.flashes[$0.id] }) { _, now in
            guard now != nil else { return }
            flash = 1
            withAnimation(.easeOut(duration: 1.4)) { flash = 0 }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("watch-column")
    }

    /// The agent running this session now, for its name and Herdr's state.
    private func agent(_ column: WatchColumn) -> Agent? {
        app.agent(forSession: column.session)
    }

    private func header(_ column: WatchColumn) -> some View {
        let a = agent(column)
        let name = a?.name ?? app.stars.label(for: column.session, agentNames: app.agentNamesBySession)
        return HStack(spacing: Space.xs) {
            if let a = a {
                StateGlyph(state: a.state, size: 12)
            } else {
                Image(systemName: "questionmark.circle").foregroundStyle(.tertiary).frame(width: 16)
            }
            Text(name).font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.tail)
                .redacted(reason: app.privacy ? .placeholder : [])
                .help(app.privacy ? "Agent name" : name)
            // An agent of another machine says which (slice H5); a copy with one machine, and the first machine's agents, show none.
            if let a = a, let machine = app.machineSuffix(for: a) {
                MachineChip(label: machine)      // the same chip as the AGENTS row: a long label is cut
                    .accessibilityIdentifier("watch-machine-chip")
            }
            if let a = a {
                Text(a.state.label).font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(a.state.waitsOnCaptain ? a.state.color : Color.secondary).lineLimit(1)
            } else {
                Text("no agent").font(.system(size: 10.5)).foregroundStyle(.tertiary).lineLimit(1)
            }
            Spacer(minLength: 4)
            WatchSoloButton(watch: watch, column: column, index: slot.index)
            WatchHideButton(watch: watch, column: column, index: slot.index)
            Button { watch.close(column: slot.index) } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless).help("Close this column")
                .accessibilityIdentifier("watch-close")
        }
        .padding(.horizontal, Space.sm).frame(height: 30)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.5))
    }

    private var emptyColumn: some View {
        VStack(spacing: Space.xs) {
            Image(systemName: "rectangle.dashed").font(.system(size: 22)).foregroundStyle(.tertiary)
            Text("Free column").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            Text("Click an agent in the sidebar to show its conversation here.").font(.system(size: 11)).foregroundStyle(.tertiary).multilineTextAlignment(.center)
        }
        .padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("watch-free-column")
    }
}

/// One column's page, with the same load and failure states as the Reader pane.
private struct WatchWebPane: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var box: WebBox

    var body: some View {
        ZStack {
            // A page that is about to be hidden is not drawn until its blur is in place.
            WebPaneRep(box: box).opacity(box.contentHidden && !box.hideApplied ? 0 : 1)
            if app.privacy { Rectangle().fill(Color(nsColor: .windowBackgroundColor)); Label("Privacy mode", systemImage: "eye.slash").foregroundStyle(.secondary) }
            if box.phase == .loading { ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(8) }
            if case .failed(let msg) = box.phase, !app.privacy {
                VStack(spacing: Space.xs) {
                    Image(systemName: "network.slash").font(.system(size: 22))
                    Text("Reader not reachable").font(.system(size: 13, weight: .semibold))
                    Text(msg).font(.system(size: 11)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("Retry") { box.reload() }
                }
                .padding(20).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }
}

/// The control that puts a column on its own: every other column's content is hidden (blurred) and this one is shown; pressed again it shows the others. Next to the eye button, which
/// does the same for one column. Off when there is no other column, and not drawn at all in the one-column layout.
struct WatchSoloButton: View {
    @ObservedObject var watch: WatchModel
    let column: WatchColumn
    let index: Int

    var body: some View {
        // With one column there is never another column to hide, so the button is left out rather than shown dimmed for good.
        if watch.count > 1 {
            let alone = watch.layout.slots.enumerated().filter { $0.offset != index && $0.element != nil }.isEmpty
            let focused = watch.isFocused(column: index)
            Button { watch.focusColumn(index) } label: { Image(systemName: "scope") }
                .buttonStyle(.borderless)
                .foregroundStyle(focused ? Color.accentColor : Color.secondary)
                .disabled(alone)
                .help(alone ? "No other column to hide" : (focused ? "Show the other columns again" : "Hide every other column and keep only this one"))
                .accessibilityLabel(focused ? "Show the other columns" : "Only this column")
                .accessibilityIdentifier("watch-solo")
        }
    }
}

/// The control that hides a column's content (blurs it, so it does not pull the eye) and shows it again. The header, with the name and the state, stays readable.
struct WatchHideButton: View {
    @ObservedObject var watch: WatchModel
    let column: WatchColumn
    let index: Int

    var body: some View {
        let hidden = watch.isHidden(column)
        Button { watch.toggleHidden(column: index) } label: { Image(systemName: hidden ? "eye.slash.fill" : "eye") }
            .buttonStyle(.borderless)
            .foregroundStyle(hidden ? Color.accentColor : Color.secondary)
            .help(hidden ? "Show this column's conversation" : "Hide this column's conversation (blurred). A cue shows here when its turn ends")
            .accessibilityLabel(hidden ? "Show conversation" : "Hide conversation")
            .accessibilityIdentifier("watch-hide")
    }
}

/// What a hidden column's session did while it was hidden: its turn ended (finished, or ended on a question for the person). It stays until the column is shown, and showing
/// it lands on the reply that turn ended with.
struct WatchCueStrip: View {
    @ObservedObject var watch: WatchModel
    let column: WatchColumn
    let index: Int

    /// One layout of the strip: the title, the count and the time, then Show. A narrow column (four across a small window) takes the next one that fits: the time goes first, then
    /// the title is cut to its first word, so the count and Show are always there.
    private func row(cue: WatchCue, color: Color, title: String, count: Int, time: Bool) -> some View {
        HStack(spacing: Space.xs) {
            Image(systemName: cue == .finished ? "checkmark.circle.fill" : "exclamationmark.circle.fill").foregroundStyle(color)
            Text(title).font(.system(size: 11.5, weight: .semibold)).lineLimit(1)
            if count > 0 {
                Text(WatchModel.pendingText(count)).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Capsule().fill(color.opacity(0.22)))
                    .accessibilityIdentifier("watch-cue-count")
            }
            if time, let at = watch.cueTime(column) { Text(at, style: .time).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1) }
            Spacer(minLength: 4)
            Button("Show") { watch.toggleHidden(column: index) }.controlSize(.small)
                .help(count > 1 ? "Show the conversation, at the newest of the \(count) replies. The count starts again once it is shown" : "Show the conversation, at the reply this turn ended with")
                .accessibilityIdentifier("watch-cue-show")
        }
    }

    var body: some View {
        if let cue = watch.cue(column), watch.isHidden(column) {
            let color = cue == .finished ? AgentState.done.color : AgentState.blocked.color
            let title = cue == .finished ? "Finished while hidden" : "Needs you"
            let short = cue == .finished ? "Finished" : "Needs you"
            let count = watch.pending(column)
            ViewThatFits(in: .horizontal) {
                row(cue: cue, color: color, title: title, count: count, time: true)
                row(cue: cue, color: color, title: title, count: count, time: false)
                row(cue: cue, color: color, title: short, count: count, time: false)
            }
            .padding(.horizontal, Space.sm).frame(height: 28)
            .background(color.opacity(0.16))
            .overlay(alignment: .bottom) { Rectangle().fill(color.opacity(0.5)).frame(height: 1) }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(count > 0 ? "\(title), \(WatchModel.pendingText(count))" : title)
            .accessibilityIdentifier("watch-cue")
        }
    }
}
