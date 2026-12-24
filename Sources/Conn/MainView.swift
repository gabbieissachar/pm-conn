// The window: sidebar (spaces and agents), a centre column (Agent, Editor or Herdr's screen), and the web column
// (reader and organizer), plus the status bar and quick switcher (the menu-bar item is in MenuBarViews.swift).
import SwiftUI
import WebKit
import ConnCore
import ConnReader

struct SidebarView: View {
    @EnvironmentObject var app: AppModel

    var body: some View {
        VStack(spacing: 0) {
            spaces
            Divider()
            agents.frame(maxHeight: .infinity)
            if let section = app.ext.sidebarSection { Divider(); section }
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.55))
    }

    private func header(_ title: String, trailing: String) -> some View {
        HStack {
            Text(title).font(.system(size: 11, weight: .semibold)).tracking(0.6).foregroundStyle(.secondary)
            Spacer()
            Text(trailing).font(.system(size: 11)).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, Space.md).padding(.top, Space.sm).padding(.bottom, 4)
    }

    @ViewBuilder private var spaces: some View {
        let p = app.presentation()
        let shown: (MachineID) -> [Workspace] = { app.machine($0)?.shownSnapshot.workspaces ?? [] }
        let groups = p.groups(workspaces: shown)
        if groups.isEmpty {
            VStack(spacing: 0) {
                header("SPACES", trailing: p.spacesCount(workspaces: shown))
                SpacesList(workspaces: app.snapshot.workspaces, selectedID: app.selectedWorkspaceID, privacy: app.privacy, open: { app.sidebarOpenWorkspace($0) })
                    .padding(.bottom, Space.xs)
            }
        } else {
            // Two or more machines (slice H3b): a group per machine, each with its own spaces.
            VStack(spacing: 0) {
                header("SPACES", trailing: p.spacesCount(workspaces: shown, noun: app.fleetNoun))
                FleetSpacesList(groups: groups, selected: app.selectedRef, selectedWorkspaceID: app.selectedWorkspaceID, privacy: app.privacy)
                    .padding(.bottom, Space.xs)
            }
        }
    }

    private var agents: some View { AgentsSection(asks: app.openAsks, ext: app.ext) }
}

/// The SPACES list: every row has one height, the list is as tall as the rows it shows and no more (`SidebarLayout.spacesList`), and with more spaces than fit it
/// scrolls and comes to rest on a whole row, so no row is ever cut through at the list's edge.
struct SpacesList: View {
    let workspaces: [Workspace]
    let selectedID: String?
    let privacy: Bool
    let open: (String) -> Void

    var body: some View {
        let fit = SidebarLayout.spacesList(count: workspaces.count)
        ScrollView {
            LazyVStack(spacing: SidebarLayout.rowSpacing) {
                ForEach(workspaces) { w in
                    SidebarRow(selected: w.id == selectedID, action: { open(w.id) }, height: SidebarLayout.spaceRowHeight) {
                        StateGlyph(state: w.state, size: 11)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(w.label).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                                .redacted(reason: privacy ? .placeholder : [])
                            Text("\(w.tabCount) tab\(w.tabCount == 1 ? "" : "s")").font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, Space.xs)
        }
        .scrollTargetBehavior(.viewAligned)
        .frame(height: fit.height)
    }
}

/// The AGENTS list. It watches the open asks on its own, so a new answer from the reader redraws this list and not the whole window.
struct AgentsSection: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var asks: OpenAskStore
    @ObservedObject var ext: ConnExtension

    /// Every five seconds the rows are asked again how old their news is (quiet, last known), and the strip whether it is still due.
    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { ctx in listBody(now: ctx.date) }
    }

    private func listBody(now: Date) -> some View {
        let visible = asks.visible()            // unread: orders the list and is counted
        let shown = asks.shown()                // what the rows display (read ones too while "show read" is on)
        let fleet = app.fleet
        let rows = app.presentation(fleet).agentRows(asks: visible)    // every machine that is up, in one order, then the ones that are down (slice H3b)
        let older = asks.olderCount(among: fleet.agents)
        let readCount = asks.readCount(among: fleet.agents)
        let needYou = app.needYouCount + ext.waiting.count
        let notFound = app.notFoundRows
        return VStack(spacing: 0) {
            header(needYou: needYou, older: older, readCount: readCount)
            if let strip = app.restartStrip(now: now) { RestartStrip(text: strip.text, missing: strip.missing) }
            ScrollView {
                LazyVStack(spacing: 1) {
                    if rows.isEmpty && notFound.isEmpty { AgentsEmptyState(now: now) }
                    ForEach(rows, id: \.agent.id) { row in
                        let a = row.agent
                        let status = app.rowStatus(for: a, now: now)
                        SidebarRow(selected: a.id == app.selectedRef && !ext.ownsCentre, action: { app.openAgentRow(a) }) {
                            VStack(alignment: .leading, spacing: 0) {
                                HStack(alignment: .top, spacing: 8) {
                                    AgentRowGlyph(status: status)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(a.name).font(.system(size: 13, weight: .medium)).lineLimit(2).truncationMode(.tail)
                                            .help(app.privacy ? "Agent name" : a.name)
                                            .redacted(reason: app.privacy ? .placeholder : [])
                                        // Two or more machines: the machine's chip follows the state text, and a machine that is down says since when (not by dimming alone).
                                        HStack(spacing: Space.xs) {
                                            Text("\(a.harness) · \(status.words)").foregroundStyle(a.state.waitsOnCaptain && !row.dimmed && status.glyph == .state(a.state) ? a.state.color : Color.secondary)
                                                .font(.system(size: 11)).lineLimit(row.chip == nil ? nil : 1).layoutPriority(1)
                                                .accessibilityIdentifier("agent-row-machine-\(a.machine.rawValue)-\(a.pane)")
                                            if let chip = row.chip { MachineChip(label: chip) }
                                        }
                                        if let detail = status.detail { Text(detail).font(.system(size: 10.5)).foregroundStyle(.tertiary) }
                                        if let note = row.note { Text(note).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1) }
                                        if !row.dimmed, let ask = shown[a.id] { AskBlock(ask: ask, privacy: app.privacy, read: asks.isRead(ask)) }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    // Stop: only where the gate could act (sending on for this session, the agent working, nothing else pending for it).
                                    if !row.dimmed && app.canStop(a) { StopButton(agent: a, selected: a.id == app.selectedRef) }
                                    if let n = row.shortcut { Text("⌘\(n)").font(.system(size: 10.5, design: .rounded)).foregroundStyle(.tertiary) }
                                }
                                // The receipt and, for the selected agent that needs you, the answer keys: across the whole row, under the agent's name and question.
                                if !row.dimmed, app.controls.hasRecords(for: a.id) { ControlReceiptView(agent: a.id) }
                                if !row.dimmed, a.id == app.selectedRef, !ext.ownsCentre, app.showsAnswerStrip(a) { AnswerStrip(agent: a) }
                            }
                        }
                        .opacity(row.dimmed ? 0.55 : 1)
                        .contextMenu {
                            // A machine that is down has nothing to act on (slice H3b).
                            if !row.dimmed {
                                if let ask = shown[a.id] {
                                    if asks.isRead(ask) { Button("Mark Ask as Unread") { asks.markUnread(ask) } }
                                    else { Button("Mark Ask as Read") { asks.markRead(ask) } }
                                    Divider()
                                }
                                let folder = app.localFolder(of: a)      // nil for a remote agent: its folder is never looked for on this Mac
                                Button("Open Working Folder in Editor") { app.openWorkingFolder(of: a) }
                                    .disabled(folder.map { !FileManager.default.fileExists(atPath: $0) } ?? true)
                                    .help(app.machine(a.machine)?.endpoint.isRemote == true ? "This agent runs on \(a.machine.rawValue)" : "Open this agent's working folder in the Editor")
                                Divider()
                                Button("Stop Agent\u{2026}") { app.askToStop(a) }.disabled(!app.canStop(a))
                            }
                        }
                    }
                    ForEach(notFound) { m in NotFoundRow(missing: m, now: now, privacy: app.privacy) }
                }
                .padding(.horizontal, Space.xs).padding(.bottom, Space.xs)
            }
        }
    }

    /// With no asks from the reader the header reads as it always has. With asks it counts the agents that need you (prompt
    /// waiting and open asks) and, when some asks are over 24 hours old, offers to show or hide them.
    private func header(needYou: Int, older: Int, readCount: Int) -> some View {
        VStack(spacing: 2) {
            HStack(spacing: 4) {
                Text("AGENTS").font(.system(size: 11, weight: .semibold)).tracking(0.6).foregroundStyle(.secondary)
                Spacer()
                if asks.asks.isEmpty && ext.waiting.isEmpty {
                    Text("working first").font(.system(size: 11)).foregroundStyle(.tertiary)
                } else {
                    // Unread asks only: a read ask is not counted, whether it is listed or not.
                    Text("\(needYou) ask\(needYou == 1 ? "" : "s")").font(.system(size: 11)).foregroundStyle(.tertiary)
                }
            }
            // The two folds sit on their own line so neither wraps the title row: asks over 24 hours old, and asks already read.
            if !asks.asks.isEmpty, older > 0 || readCount > 0 || asks.showRead {
                HStack(spacing: 4) {
                    Spacer()
                    if older > 0 {
                        Button { asks.showOlder.toggle() } label: {
                            Text("\(asks.showOlder ? "hide" : "show") \(older) older").font(.system(size: 11))
                        }
                        .buttonStyle(.plain).foregroundStyle(Color.accentColor)
                        .help("Open asks that are over 24 hours old")
                        .accessibilityIdentifier("asks-fold")
                    }
                    if older > 0 && (readCount > 0 || asks.showRead) { Text("·").font(.system(size: 11)).foregroundStyle(.tertiary) }
                    if readCount > 0 || asks.showRead {
                        Button { asks.showRead.toggle() } label: {
                            Text("\(asks.showRead ? "hide" : "show") \(readCount) read").font(.system(size: 11))
                        }
                        .buttonStyle(.plain).foregroundStyle(Color.accentColor)
                        .help("Asks you have already opened. Right-click one to mark it unread.")
                        .accessibilityIdentifier("asks-read-toggle")
                    }
                }
            }
        }
        .padding(.horizontal, Space.md).padding(.top, Space.sm).padding(.bottom, 4)
    }
}

struct SidebarRow<Content: View>: View {
    let selected: Bool
    let action: () -> Void
    /// A fixed height, for a list that must show whole rows (`SidebarLayout`); nil takes the content's own.
    var height: CGFloat? = nil
    @ViewBuilder let content: Content
    @State private var hover = false

    var body: some View {
        HStack(spacing: 8) { content }
            .environment(\.sidebarRowHovered, hover)
            .padding(.horizontal, 8).padding(.vertical, Space.xs)
            .frame(height: height)
            .background(selected ? Color.accentColor.opacity(0.20) : (hover ? Color.primary.opacity(0.06) : Color.clear),
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(Rectangle())
            .onHover { hover = $0 }
            .onTapGesture(perform: action)
    }
}

// MARK: - Web column

struct WebColumn: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var box: WebBox

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if box.kind == .reader {
                    // The tab above already says "Reader": the row is for the starred sessions.
                    ReaderStarredBar(box: box)
                } else {
                    Image(systemName: box.kind.symbol).foregroundStyle(.secondary)
                    Text(box.kind.rawValue).font(.system(size: 12, weight: .semibold))
                    Spacer(minLength: 4)
                }
                switch box.phase {
                case .loading: ProgressView().controlSize(.small)
                case .ready: if let s = box.loadSeconds { Text(String(format: "%.1fs", s)).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.tertiary) }
                default: EmptyView()
                }
                Button { box.reload() } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.borderless).help("Reload")
            }
            .padding(.horizontal, 12).frame(height: 32)
            Divider()
            ZStack {
                WebPaneRep(box: box)
                // The selected agent has no conversation yet: say so over the page, which still shows the agent chosen before.
                if box.kind == .reader, app.readerHasNoTranscript { NoTranscriptNotice(agentName: app.selectedAgent?.name ?? "This agent", machine: app.noTranscriptMachine) }
                if app.privacy { Rectangle().fill(Color(nsColor: .windowBackgroundColor)); Label("Privacy mode", systemImage: "eye.slash").foregroundStyle(.secondary) }
                if case .failed(let msg) = box.phase, !app.privacy {
                    VStack(spacing: Space.xs) {
                        Image(systemName: "network.slash").font(.system(size: 22))
                        Text("\(box.kind.rawValue) server not reachable").font(.system(size: 13, weight: .semibold))
                        Text(msg).font(.system(size: 11)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        Button("Retry") { box.reload() }
                    }
                    .padding(20).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
    }
}

/// Over the Reader page when the selected agent has no conversation in the reader yet. A pane started a moment ago has none: Herdr
/// names a session only once an integration has reported one. Without this the column kept the conversation of the agent chosen
/// before, which read as this agent's transcript.
struct NoTranscriptNotice: View {
    let agentName: String
    /// The machine the agent runs on, when it is not the first one: the reader's list does not hold its conversation (no link, or not yet), which is not a fault.
    var machine: String? = nil

    var body: some View {
        VStack(spacing: Space.xs) {
            Image(systemName: "text.bubble").font(.system(size: 22)).foregroundStyle(.secondary)
            Text(machine.map { "No transcript from \($0) here yet" } ?? "No transcript yet for this agent").font(.system(size: 13, weight: .semibold))
            Text(machine.map { "\(agentName) runs on \($0). Its conversation opens here once this Mac's reader lists it." }
                 ?? "\(agentName) has no conversation the reader can show yet. It opens here as soon as there is one.")
                .font(.system(size: 11)).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("reader-no-transcript")
    }
}

/// The starred row over the reader's own page: it follows the address the page is on (which chip is filled).
struct ReaderStarredBar: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var box: WebBox

    var body: some View {
        StarredBar(starred: app.stars, ext: app.ext, shown: box.shownSession)
    }
}

/// The Reader pane's header row: one chip per starred session, in the order the person arranged. A click opens that session in the reader; the chip for what is on
/// screen is filled; a drag onto another chip moves it there. More chips than fit scroll sideways (the selected one is brought into view), so none is hidden in a menu
/// and every one stays a drop target. With nothing starred the row says where to star. `shown` is the reader's own address (nil when the reader is not what is on screen).
struct StarredBar: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var starred: StarredSessions
    @ObservedObject var ext: ConnExtension
    let shown: String?
    @State private var dragging: String?

    var body: some View {
        let selected = ext.ownsCentre ? nil : StarSelection.selected(convs: starred.order, shown: shown)
        let names = app.agentNamesBySession
        let extra = ext.starredChips
        let anchor = ext.selectedChipID ?? selected
        Group {
            if starred.order.isEmpty && extra.isEmpty {
                Text(ext.starredHint ?? "Star a session in the reader to keep it here")
                    .font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(1)
                    .accessibilityIdentifier("starred-empty")
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: Space.xs) {
                            ForEach(starred.order, id: \.self) { conv in
                                chip(conv, label: starred.label(for: conv, agentNames: names), selected: conv == selected)
                            }
                            ForEach(extra) { $0.view }
                        }
                        .padding(.vertical, 2)
                    }
                    .onChange(of: anchor) { _, now in if let c = now { withAnimation { proxy.scrollTo(c, anchor: .center) } } }
                    // Also when the row first appears or the column is resized: the chip on screen must not sit out of sight.
                    .onAppear { reveal(anchor, proxy) }
                    .task(id: anchor) { try? await Task.sleep(nanoseconds: 200_000_000); if let c = anchor { proxy.scrollTo(c, anchor: .center) } }
                    .background(GeometryReader { g in Color.clear.onChange(of: g.size.width) { _, _ in reveal(anchor, proxy) } })
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func reveal(_ id: String?, _ proxy: ScrollViewProxy) {
        guard let c = id else { return }
        // Twice: the row may be laid out a moment after it appears.
        DispatchQueue.main.async { proxy.scrollTo(c, anchor: .center) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { proxy.scrollTo(c, anchor: .center) }
    }

    private func chip(_ conv: String, label: String, selected: Bool) -> some View {
        Text(label)
            .font(.system(size: 10.5, weight: selected ? .semibold : .regular))
            .lineLimit(1).truncationMode(.middle)
            .frame(maxWidth: 150)
            .padding(.horizontal, 8).padding(.vertical, 2)
            .background(selected ? Color.accentColor.opacity(0.24) : Color.primary.opacity(0.07), in: Capsule())
            .redacted(reason: app.privacy ? .placeholder : [])
            .contentShape(Capsule())
            .onTapGesture { app.openStarred(conv) }
            .onDrag { dragging = conv; return NSItemProvider(object: conv as NSString) }
            .onDrop(of: [.plainText], delegate: ChipDrop(target: conv, starred: starred, dragging: $dragging))
            .help(app.privacy ? "Starred session" : "\(label) (drag to reorder)")
            .id(conv)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(app.privacy ? "Starred session" : label)
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { app.openStarred(conv) }
            .accessibilityIdentifier("starred-chip")
    }

}

/// A chip dragged over another takes its place while the pointer is over it, so the row shows the result before the drop.
struct ChipDrop: DropDelegate {
    let target: String
    let starred: StarredSessions
    @Binding var dragging: String?

    func dropEntered(info: DropInfo) {
        if let d = dragging, d != target { withAnimation(.easeInOut(duration: 0.15)) { starred.move(d, onto: target) } }
    }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool { dragging = nil; return true }
}

struct WebTabsColumn: View {
    @EnvironmentObject var app: AppModel

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: Binding(get: { app.webTab }, set: { app.webTab = $0; app.pinReader() })) {
                ForEach(WebKind.allCases) { k in Label(k.rawValue, systemImage: k.symbol).tag(k) }
            }
            .pickerStyle(.segmented).labelsHidden()
            .padding(.horizontal, Space.sm).frame(height: 36)
            Divider()
            // While Watch is on this column is on its way out (it may draw once more); it must not make the reader's web view, which a Watch that never loaded it does not have.
            if !app.watchOn {
                // The native reader, when its setting is on (README "The native reader"): this tab then makes a web page only for another machine's conversation.
                if app.webTab == .reader, let view = app.ext.readerColumn { view }
                else if app.nativeReaderOn && app.webTab == .reader && !app.readerShowsFar { NativeReaderColumn(model: app.nativeReader) }
                else { WebColumn(box: app.webTab == .reader ? app.readerColumnBox : app.web.box(app.webTab)) }
            }
        }
    }
}

// MARK: - Status bar, switcher

struct StatusBar: View {
    @EnvironmentObject var app: AppModel
    @State private var showLadder = false

    var body: some View {
        // Two or more machines (slice H3b): one segment per machine with its own dot, in place of the one session text. The link dot stays either way: it opens the ladder.
        let machines = app.sessionPhase == .connected && app.machines.count > 1
        return HStack(spacing: Space.sm) {
            // The link dot: a click opens the ladder of hops (Herdr socket, Herdr session, pane stream, reader, organizer), the first failed one named (L22).
            Button { app.refreshLadder(); showLadder.toggle() } label: { Circle().fill(color).frame(width: 7, height: 7) }
                .buttonStyle(.plain)
                .help("Show every hop between Conn and Herdr, the reader and the organizer")
                .accessibilityIdentifier("status-link")
                .popover(isPresented: $showLadder, arrowEdge: .top) { LinkLadderView().environmentObject(app) }
            switch app.sessionPhase {
            case .resolving:
                Text("Looking for Herdr sessions…")
            case .choosing(let why):
                // No session is connected: say why, with the chooser one click away.
                Text(why.title)
                SessionStatusButton()
            case .connected:
                if let remote = app.remote {
                    if machines { FleetStatusSegments() }
                    else { RemoteStatusLead(remote: remote) }       // `mbp · tunnel up · Herdr sending: off`, or the plain reason and a Reconnect button
                } else {
                    // One or several machines: the session button stays at one place, so its popover (the chooser) stays open while a session is ticked.
                    SessionStatusSegments(lead: linkLead, tail: linkTail)
                }
                if machines || app.remote == nil { ladderNote }
            }
            // With several machines the sending control is in each machine's popover.
            // Outside the switch: another machine's sending can be on, or remembered, while this Mac has no session connected, and has to be turned off or forgotten from here.
            if app.selectedMachine.link == .live && !machines {
                // The compose box is the only other place that turns sending on, and it is in the Agent view (off by default): the stop control needs a way in too.
                // It acts on the selected agent's machine, and names it when there is more than one (with no session of this Mac connected, the only case here).
                let id = app.selectedMachine.id, on = app.selectedMachine.sendingOn
                let to = app.machineName(id).map { " to \($0)" } ?? ""
                Button(on ? "Turn off Herdr sending\(to)" : "Turn on Herdr sending\(to)\u{2026}") { if on { app.disableWrites(id) } else { app.askToTurnOnSending(id) } }
                    .buttonStyle(.link).foregroundStyle(Color.accentColor).accessibilityIdentifier("status-sending-toggle")
                    .help(on ? "Conn may type text and press keys in this session's agent panes when you ask" : "Conn sends nothing to this session until you turn this on")
            }
            SavedSendingStatus()
            if app.sessionPhase == .connected {
                Text("·").foregroundStyle(.tertiary)
                if app.machines.count > 1 {
                    Text("\(app.fleet.agents.count) agents on \(app.fleet.takingPart.count) of \(app.machines.count) \(app.fleetNoun)")
                } else {
                    Text("\(app.snapshot.agents.count) agents in \(app.snapshot.workspaces.count) spaces")
                }
                Text("·").foregroundStyle(.tertiary)
                Text(app.streamVerdict.allowsStream ? "stream \(app.renderer == .swiftTerm ? "SwiftTerm" : "grid")" : "text panes")
            }
            if let item = app.ext.statusItem { item }
            SleepStatusItem()
            Spacer()
            Text(app.statsLine).font(.system(size: 11, design: .monospaced))
        }
        .font(.system(size: 11)).foregroundStyle(.secondary)
        .padding(.horizontal, 12).frame(height: 24)
        .background(.bar)
    }

    private var color: Color {
        guard app.sessionPhase == .connected else { return Color.secondary.opacity(0.6) }
        if let r = app.remote { return RemoteStatusLead.color(r.state) }
        switch app.store.link {
        case .live: return .green
        case .fixture: return .purple
        case .connecting: return .yellow
        case .reconnecting: return .red
        }
    }

    /// The words before the session text, and after it (nil: none). "Live · session NAME · Herdr sending: off" reads as one line, with the session text a button.
    private var linkLead: String {
        switch app.store.link {
        case .live: return "Live ·"
        case .fixture: return "Fixture data ·"
        case .connecting: return "Connecting to Herdr… ·"
        case .reconnecting(let why): return "Reconnecting (\(why)) · showing last state ·"
        }
    }

    private var linkTail: String? {
        // Read with one machine only: several have a segment each (`FleetStatusSegments`).
        app.selectedMachine.link == .live ? "· \(app.writesEnabled ? "Herdr sending: on" : "Herdr sending: off")" : nil
    }

    /// Herdr answers but another hop is down (the pane stream, the reader, the organizer), or the link is reconnecting: the first failed hop, named. It is asked again every five seconds.
    @ViewBuilder private var ladderNote: some View {
        switch app.store.link {
        case .live, .reconnecting:
            TimelineView(.periodic(from: .now, by: 5)) { ctx in
                if let note = app.ladder.headline(now: ctx.date, reason: false, currentOnly: true) { Text("· " + note) }
            }
        case .fixture, .connecting:
            EmptyView()
        }
    }
}

/// The memory line (README "The memory line in the status bar"): under memory pressure, a strip of its own above the status bar says which agents hold the most and how much swap is in use. A strip and
/// not an item in the bar, because the bar's items already fill it and the names are the point. Amber under a warning or high swap, red when critical, plain once it has eased; nothing when there is no line.
struct MemoryLineStrip: View {
    @ObservedObject var watch: MemoryLineWatch
    /// Privacy mode: the strip keeps the reason and the swap and leaves the agents' names out.
    var privacy = false

    var body: some View {
        if let line = watch.line {
            VStack(spacing: 0) {
                HStack(spacing: Space.sm) {
                    Image(systemName: line.reason == .eased ? "checkmark.circle" : "exclamationmark.triangle.fill").font(.system(size: 11))
                    Text(watch.displayText(for: line, privacy: privacy)).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 0)
                }
                .font(.system(size: 11)).foregroundStyle(color(line.reason))
                .padding(.horizontal, 12).frame(height: 24)
                .background(color(line.reason).opacity(line.reason == .eased ? 0 : 0.12))
                .help(watch.tooltip(for: line, privacy: privacy))
                .accessibilityIdentifier("status-memory-line")
                Divider()
            }
        }
    }

    private func color(_ r: MemoryLineReason) -> Color {
        switch r {
        case .critical: return .red
        case .warning, .swap: return .orange
        case .eased: return .secondary
        }
    }
}

struct QuickSwitcher: View {
    @EnvironmentObject var app: AppModel
    @FocusState private var focused: Bool
    @State private var index = 0
    @State private var listRead = false

    /// A row of the switcher: a Herdr agent, a starred reader session no agent runs (a Craft Anything build; labelled "Starred"), a row of an extension, or a Herdr session.
    private enum Item { case agent(FleetAgentRow), starred(StarredChoice), extra(ExtensionItem), session(HerdrSessionInfo) }

    private var matches: [Item] {
        let q = app.switcherQuery.trimmingCharacters(in: .whitespaces).lowercased()
        // The sidebar's order, a machine that is down last (slice H3b); with one machine this is `agentOrder`. The machine is part of what a query matches when there are several.
        let p = app.presentation()
        let all = p.agentRows(asks: app.openAsks.visible())
        let herdr: [FleetAgentRow] = q.isEmpty ? all : all.filter { p.matches($0.agent, spaceLabel: app.spaceLabel(for: $0.agent), query: q) }
        return herdr.map(Item.agent) + StarredChoices.matching(app.starredWithoutAgent, query: q).map(Item.starred) + app.ext.switcherRows(matching: q).map(Item.extra) + app.switcherSessions(matching: q).map(Item.session)
    }

    var body: some View {
        let pres = app.presentation()
        return ZStack {
            Color.black.opacity(0.28).ignoresSafeArea().onTapGesture { app.showSwitcher = false }
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Jump to an agent, space or state", text: $app.switcherQuery)
                        .textFieldStyle(.plain).font(.system(size: 17)).focused($focused)
                        .onSubmit { open() }
                }
                .padding(Space.md)
                Divider()
                ScrollView {
                    VStack(spacing: 1) {
                        ForEach(Array(matches.prefix(12).enumerated()), id: \.offset) { i, item in
                            HStack(spacing: 8) {
                                switch item {
                                case .agent(let row):
                                    let a = row.agent
                                    StateGlyph(state: a.state)
                                    Text(a.name).font(.system(size: 14, weight: .medium)).redacted(reason: app.privacy ? .placeholder : [])
                                    Text(pres.secondLine(for: a, spaceLabel: app.spaceLabel(for: a))).font(.system(size: 12)).foregroundStyle(.secondary)
                                        .redacted(reason: app.privacy ? .placeholder : [])
                                    Spacer()
                                    if row.dimmed { Text(row.note ?? "not reachable").font(.system(size: 11)).foregroundStyle(.secondary) } else { StateChip(state: a.state) }
                                case .starred(let s):
                                    Image(systemName: "star.fill").font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 14)
                                    Text(s.label).font(.system(size: 14, weight: .medium)).lineLimit(1).redacted(reason: app.privacy ? .placeholder : [])
                                    Text("Starred").font(.system(size: 12)).foregroundStyle(.secondary)
                                    Spacer()
                                case .extra(let row): row.view
                                case .session(let s):
                                    Image(systemName: "rectangle.stack").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary).frame(width: 16)
                                    Text(s.name).font(.system(size: 14, weight: .medium)).lineLimit(1)
                                    Text("Herdr session").font(.system(size: 12)).foregroundStyle(.secondary)
                                    Spacer()
                                    Text("switch").font(.system(size: 11)).foregroundStyle(.secondary)
                                }
                            }
                            .padding(.horizontal, 12).padding(.vertical, Space.sm)
                            .opacity({ if case .agent(let r) = item, r.dimmed { return 0.55 }; return 1 }())
                            .background(i == index ? Color.accentColor.opacity(0.22) : Color.clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .contentShape(Rectangle())
                            .onTapGesture { index = i; open() }
                        }
                        if matches.isEmpty { Text("No match").foregroundStyle(.secondary).padding(20) }
                    }
                    .padding(Space.xs)
                }
                .frame(maxHeight: 360)
                Divider()
                HStack(spacing: Space.md) {
                    Text("↑↓ move").font(.system(size: 11)); Text("↩ open").font(.system(size: 11)); Text("esc close").font(.system(size: 11))
                    Spacer()
                    Text("⌘J next waiting").font(.system(size: 11))
                }
                .foregroundStyle(.secondary).padding(.horizontal, Space.md).padding(.vertical, 8)
            }
            .frame(width: 560)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.primary.opacity(0.12)))
            .shadow(color: .black.opacity(0.35), radius: 28, y: 12)
            .frame(maxHeight: .infinity, alignment: .top).padding(.top, 88)
            .onKeyPress(.upArrow) { index = max(0, index - 1); return .handled }
            .onKeyPress(.downArrow) { index = min(max(0, min(matches.count, 12) - 1), index + 1); return .handled }
            .onKeyPress(.escape) { app.showSwitcher = false; return .handled }
        }
        // Herdr's session list is read when the switcher could need it (no session connected) or when the typed text might name a session, once per opening: Cmd+K is the most used key.
        .onAppear { focused = true; index = 0; listRead = false; if app.sessionPhase != .connected { listRead = true; app.refreshSessionList() } }
        .onChange(of: app.switcherQuery) { _, q in
            index = 0
            if !listRead, q.trimmingCharacters(in: .whitespaces).count >= 2 { listRead = true; app.refreshSessionList() }
        }
    }

    private func open() {
        let m = matches
        guard index < m.count else { return }
        switch m[index] {
        case .agent(let row):
            // A machine that is down says why it cannot open (slice H3b).
            if row.dimmed { app.toast(app.presentation().whyCannotOpen(row.agent.machine)) } else { app.select(row.agent.id, via: .quickSwitcher) }
        case .starred(let s): app.openStarred(s.conv)  // in Watch it takes a column (the column rule); otherwise it opens in the Reader
        case .extra(let row): row.open()
        case .session(let s): app.chooseSession(s.name)
        }
        app.showSwitcher = false
        app.switcherQuery = ""
    }
}

// MARK: - Window content

/// A draggable divider that resizes the column on its trailing side.
struct ColumnHandle: View {
    @Binding var width: CGFloat
    var min: CGFloat = CGFloat(WindowColumns.readerMin)
    var max: CGFloat = 900
    /// True for a column on the leading side of the handle (the Explorer): dragging right makes it wider.
    var growsWithDragRight = false
    @State private var start: CGFloat?

    var body: some View {
        Rectangle().fill(Color.primary.opacity(0.10)).frame(width: 1)
            .overlay(Color.clear.frame(width: 9).contentShape(Rectangle())
                .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
                .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { v in
                        if start == nil { start = width }
                        let delta = growsWithDragRight ? v.translation.width : -v.translation.width
                        width = Swift.min(max, Swift.max(min, (start ?? width) + delta))
                    }
                    .onEnded { _ in start = nil }))
    }
}

/// Reports whether the window is on screen, so pane streams can pause while it is covered or minimised.
struct OcclusionWatcher: NSViewRepresentable {
    let onChange: (Bool) -> Void
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async {
            guard let w = v.window else { return }
            NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: w, queue: .main) { _ in
                onChange(w.occlusionState.contains(.visible))
            }
        }
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {}
}

struct MainView: View {
    @EnvironmentObject var app: AppModel
    /// What the Reader column is drawn at, which is less than `app.webWidth` in a window without room for that.
    @State private var readerDrawnWidth: CGFloat?
    /// The window's width as the title bar's items are planned from it.
    @State private var toolbarWidth = 1500.0
    private func usageToolbarItem(_ width: Double) -> PlanUsageToolbarItem {
        // Privacy mode shows no machine line, so none takes room.
        PlanUsageToolbarItem(model: app.planUsage, windowWidth: width, viewButtons: app.viewPolicy.modes.count,
                             focusRunning: app.focus.session.isActive, machineLines: app.privacy ? [] : app.machineLines)
    }
    /// Under 1,200 points the toolbar has no room for the linked machines' whole line.
    private func linkedMachinesToolbarItem(_ width: Double) -> LinkedMachinesLine {
        let form: MachineForm = app.planUsageItemShown ? usageToolbarItem(width).machineForm : .wide
        return LinkedMachinesLine(lines: app.machineLines, narrow: width < MachineLine.wideFrom, form: form, spare: MachineLine.spare(windowWidth: width))
    }

    var body: some View {
        ZStack {
            HStack(spacing: 0) {
                if app.sidebarVisible {
                    SidebarView().frame(width: 250)
                    Divider()
                }
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        if app.watchOn {
                            // Watch stands in for the centre pane and the reader column, which keep their web views and terminal meanwhile (README "Both views stay alive").
                            WatchArea(watch: app.watch).frame(minWidth: 420, maxWidth: .infinity)
                        } else {
                            centre.frame(minWidth: CGFloat(WindowColumns.centreMin(editorWithExplorer: app.mode == .editor && app.explorerVisible)), maxWidth: .infinity)
                            if app.readerShown {
                                // A drag starts from the width on screen.
                                ColumnHandle(width: Binding(get: { min(app.webWidth, readerDrawnWidth ?? app.webWidth) }, set: {
                                    app.webWidth = CGFloat(WindowColumns.chosenReaderWidth(dragged: Double($0), chosen: Double(app.webWidth), drawn: Double(readerDrawnWidth ?? app.webWidth)))
                                }))
                                // The column gives way before the content gets wider than the window; the chosen width is kept for a wider one.
                                WebTabsColumn().frame(minWidth: CGFloat(WindowColumns.readerMin), maxWidth: app.webWidth)
                                    .background(GeometryReader { g in Color.clear.onChange(of: g.size.width, initial: true) { _, w in readerDrawnWidth = w } })
                                    .layoutPriority(1)
                            }
                        }
                    }
                    Divider()
                    MemoryLineStrip(watch: app.memoryLine, privacy: app.privacy)
                    StatusBar()
                }
            }
            .navigationTitle(app.privacy ? "Conn" : app.ext.windowTitle ?? (app.mode == .editor ? (app.editor.current?.title ?? "Conn") : (app.selectedAgent?.name ?? "Conn")))
            .navigationSubtitle(app.privacy ? "privacy mode" : subtitle)
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    Button { app.sidebarVisible.toggle() } label: { Image(systemName: "sidebar.left") }.help("Show or hide the sidebar (⌃⌘S)")
                }
                ToolbarItem(placement: .navigation) {
                    if app.mode == .editor {
                        Toggle(isOn: $app.explorerVisible) { Image(systemName: ExplorerToggle.symbol) }
                            .help(ExplorerToggle.tooltip).accessibilityLabel(ExplorerToggle.accessibilityLabel).accessibilityIdentifier(ExplorerToggle.accessibilityIdentifier)
                    }
                }
                // The views are the middle of the bar: the Herdr area, the Agent view when its flag is on, and the Editor. The Herdr client view and Watch are one
                // button, the first (README "The one button for the Herdr client and Watch"): its icon is the view the window is in, a click switches to the
                // other, and it stays pressed while either shows. The others are pressed only while their own view shows, so with Watch on over the Editor the
                // Editor's button is not.
                ToolbarItemGroup(placement: .principal) {
                    ForEach(app.viewPolicy.modes) { mode in MainToolbarModeButton(app: app, mode: mode) }
                }
                // Left of the tools. No item on a node with no linked machine, or in privacy mode (machine names stay off a shared screen).
                if !app.machineLines.isEmpty && !app.privacy {
                    ToolbarItem(placement: .primaryAction) {
                        // Read here, not inside the closure, so that this view is drawn again when the width changes.
                        let width = toolbarWidth
                        SharedToolbarItem(usage: app.planUsage, focus: app.focus) { linkedMachinesToolbarItem(width) }
                    }
                }
                if app.planUsageItemShown {
                    ToolbarItem(placement: .primaryAction) {
                        let width = toolbarWidth
                        SharedToolbarItem(usage: app.planUsage, focus: app.focus) { usageToolbarItem(width) }
                    }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    FocusToolbarButton(focus: app.focus, shown: $app.focusPopoverShown)
                    Toggle(isOn: $app.readerToggle) { Image(systemName: "sidebar.right") }.help("Show the reader and organizer (⌥⌘R)")
                    Toggle(isOn: $app.readerFollows) { Image(systemName: "pin") }.help("Reader follows the selected agent (⌥⌘F)")
                    Toggle(isOn: $app.privacy) { Image(systemName: "eye.slash") }.help("Privacy mode for screen sharing: hides content (⇧⌘B)")
                    Button { app.showSwitcher = true } label: { Image(systemName: "magnifyingglass") }.help("Quick switcher (⌘K)")
                }
            }
            ReplyPanelLayer(model: app.replyPanel)
            if app.showSwitcher { QuickSwitcher().transition(.opacity) }
            if app.mode == .editor, let q = app.editor.quickOpen { QuickOpenView(model: q, editor: app.editor).transition(.opacity) }
            if let t = app.toastText {
                VStack(spacing: 2) {
                    Text(t).font(.system(size: 12, weight: .medium))
                    if let d = app.toastDetail {
                        Text(d).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(3).truncationMode(.middle).multilineTextAlignment(.center)
                    }
                }
                .frame(maxWidth: 640)
                .padding(.horizontal, Space.md).padding(.vertical, 8)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: app.toastDetail == nil ? 17 : 14, style: .continuous)).shadow(radius: 8)
                .frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 44)
            }
        }
        .background(OcclusionWatcher { app.setWindowVisible($0) })
        // Whether the Reader column has room beside the Explorer follows the window's width and everything that takes room from it.
        .background(GeometryReader { g in
            Color.clear.onChange(of: g.size.width, initial: true) { _, w in
                app.updateReaderLayout(windowWidth: w)
                // The title bar's items hear of the new width on the next turn of the main loop. A change made while the window is being laid out is
                // drawn, but the toolbar can keep the item's old width, and the item then covers its neighbours.
                DispatchQueue.main.async { toolbarWidth = w }
            }
        })
        .onChange(of: app.mode) { _, _ in app.updateReaderLayout() }
        .onChange(of: app.explorerVisible) { _, _ in app.updateReaderLayout() }
        .onChange(of: app.explorerWidth) { _, _ in app.updateReaderLayout() }
        .onChange(of: app.sidebarVisible) { _, _ in app.updateReaderLayout() }
        .onChange(of: app.webWidth) { _, _ in app.updateReaderLayout() }
        .onChange(of: app.watchOn) { _, _ in app.updateReaderLayout() }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            // Files and folders dropped on the window open in the editor: the first folder in the Explorer, files as tabs.
            let group = DispatchGroup()
            let lock = NSLock()
            var urls: [URL] = []
            var any = false
            for p in providers where p.hasItemConformingToTypeIdentifier("public.file-url") {
                any = true
                group.enter()
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    if let url = url { lock.lock(); urls.append(url); lock.unlock() }
                    group.leave()
                }
            }
            group.notify(queue: .main) { if !urls.isEmpty { app.openFromOutside(urls) } }
            return any
        }
        .onChange(of: app.showWeb) { _, _ in app.pinReader(); app.updateReaderLayout() }
        .modifier(StopConfirmationDialog())
        .confirmationDialog(app.sendingDialogTitle, isPresented: $app.sendingDialogShown, titleVisibility: .visible, presenting: app.confirmSendingTo) { id in
            Button("Turn on Herdr sending", role: .destructive) { app.enableWrites(id) }
            Button("Cancel", role: .cancel) {}
        } message: { id in
            Text(app.sendingExplanation(id))
        }
        .background { app.ext.sheets }
        .sheet(isPresented: $app.focusSetupShown) { FocusSetupSheet(focus: app.focus).environmentObject(app) }
        .sheet(item: $app.watchPresetSheet) { kind in WatchPresetSheetView(watch: app.watch, kind: kind).environmentObject(app) }
    }

    private var subtitle: String {
        if let own = app.ext.windowSubtitle { return own }
        if app.mode == .editor { return app.editor.current?.url?.deletingLastPathComponent().path ?? "" }
        guard let a = app.selectedAgent else { return "" }
        return "\(app.spaceLabel(for: a)) · \(a.state.label)"
    }

    @ViewBuilder private var centre: some View {
        if let own = app.ext.centre {
            own
        } else {
            switch app.mode {
            case .agent: PanesArea()
            case .editor: EditorArea(model: app.editor)
            case .herdr: HerdrClientArea()
            }
        }
    }
}

private struct MainToolbarModeButton: View {
    @ObservedObject var app: AppModel
    let mode: CenterMode
    var body: some View {
        if mode == .herdr {
            Toggle(isOn: Binding(get: { app.herdrArea.shows(.herdr) }, set: { _ in app.pressHerdrArea() })) { Image(systemName: app.herdrArea.symbol) }
                .help(app.herdrArea.tooltip).accessibilityLabel(app.herdrArea.accessibilityLabel).accessibilityIdentifier("view-herdr-area")
        } else {
            Toggle(isOn: Binding(get: { app.herdrArea.shows(mode) }, set: { _ in app.mode = mode })) { Image(systemName: mode.symbol) }
                .help("\(mode.rawValue) view (\(mode.shortcut))").accessibilityLabel("\(mode.rawValue) view").accessibilityIdentifier("view-\(mode.rawValue.lowercased())")
        }
    }
}
