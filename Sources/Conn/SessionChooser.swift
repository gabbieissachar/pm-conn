// The Herdr session chooser (README "Choosing the Herdr session"): the list of this Mac's sessions as Herdr itself lists them, running ones first, with their state. A click on a running
// session switches Conn to it and remembers the choice. It shows in three places: the status bar's session text (a popover), the Agents menu's "Choose Herdr Session…" (the same popover),
// and the Herdr client view while no session is connected. While one is, and there is a second to choose, each row has a tick box: a ticked session's agents show beside the shown one's,
// as a machine of their own (slice H3d, `AppModel+LocalSessions.swift`).
import SwiftUI
import ConnCore

/// The status bar's session text: "session NAME" with a small chevron while one is connected, "Choose a session…" while none is. A click opens the chooser.
struct SessionStatusButton: View {
    @EnvironmentObject var app: AppModel

    var body: some View {
        Button { app.sessionChooserShown.toggle() } label: {
            HStack(spacing: Space.xs) {
                Text(label)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .semibold))
            }
        }
        .buttonStyle(.link).foregroundStyle(Color.accentColor)
        .help(app.sessionPhase == .connected ? "Choose which Herdr session Conn shows" : "Choose a Herdr session")
        .accessibilityIdentifier("status-session")
        .popover(isPresented: $app.sessionChooserShown, arrowEdge: .top) {
            SessionChooserView().environmentObject(app)
        }
    }

    private var label: String { app.sessionPhase == .connected ? "session \(app.endpoint.session)" : "Choose a session…" }
}

/// The list. `inline` draws it in the Herdr client view (wider, and the notice is the view's own heading there).
struct SessionChooserView: View {
    @EnvironmentObject var app: AppModel
    var inline = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            HStack(spacing: Space.sm) {
                Text("Herdr sessions").font(.system(size: 13, weight: .semibold))
                Spacer()
                if app.sessionListLoading { ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: 16, height: 16) }
                Button { app.refreshSessionList() } label: { Image(systemName: "arrow.clockwise").font(.system(size: 11, weight: .medium)) }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Read Herdr's session list again")
                    .accessibilityIdentifier("session-refresh")
            }
            if !inline, let why = app.sessionReason {
                VStack(alignment: .leading, spacing: 2) {
                    Text(why.title).font(.system(size: 12, weight: .semibold))
                    Text(why.detail).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .padding(Space.sm).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            rows
        }
        .padding(Space.md)
        .frame(width: inline ? 360 : 300)
        .accessibilityIdentifier("session-chooser")
        .onAppear { app.refreshSessionList() }
    }

    /// Tick boxes need a session to be shown beside, on this Mac, and something to tick.
    private var offersTicks: Bool {
        app.sessionPhase == .connected && !app.endpoint.isRemote && LoadedSessions.offersTicks(listed: app.sessionRows, ticked: app.tickedSessions)
    }

    @ViewBuilder private var rows: some View {
        let ticked = app.tickedSessions
        let list = LoadedSessions.rows(listed: app.sessionRows, ticked: ticked)
        if let why = app.sessionListFailure {
            // While Conn is asking, the notice (or the Herdr client view's heading) already says why the list could not be read.
            if app.sessionReason == nil {
                Text("Could not read the list: \(why)").font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.vertical, Space.xs)
            }
        } else if list.isEmpty {
            Text(app.sessionListing == nil ? "Reading Herdr's session list…" : "Herdr lists no sessions.")
                .font(.system(size: 12)).foregroundStyle(.secondary).padding(.vertical, Space.xs)
        } else {
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(list) { info in
                        let current = app.sessionPhase == .connected && info.name == app.endpoint.session
                        HStack(spacing: Space.xs) {
                            if offersTicks {
                                SessionTick(info: info, current: current, standIn: app.standInSessions.contains(info.name), ticked: ticked.contains(info.name)) { app.setSessionTicked(info.name, $0) }
                            }
                            SessionRow(info: info, current: current) { app.chooseSession(info.name) }
                        }
                    }
                }
            }
            .frame(height: min(CGFloat(list.count) * (28 + 2), 240))
            if offersTicks {
                Text("Tick a session to show its agents too.").font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The box in front of a row. The shown session's is ticked and locked: another one has to be shown before it can go. A stopped session cannot be ticked; a ticked one can always be unticked.
private struct SessionTick: View {
    let info: HerdrSessionInfo
    let current: Bool
    /// A fixture launch's stand-in machine already shows this session.
    let standIn: Bool
    let ticked: Bool
    let change: (Bool) -> Void

    var body: some View {
        let locked = current || standIn
        Toggle(info.name, isOn: Binding(get: { locked || ticked }, set: { change($0) }))
            .toggleStyle(.checkbox).labelsHidden()
            .frame(width: 16, height: 28)
            .disabled(locked || (!ticked && !info.selectable))
            .help(hint)
            .accessibilityIdentifier("session-tick-\(info.name)")
    }

    private var hint: String {
        if current { return "The session Conn shows now. To untick it, show another one first" }
        if standIn { return "Shown already, as a machine of its own" }
        if ticked { return "Stop showing this session's agents" }
        return info.whyNotSelectable ?? "Show this session's agents too"
    }
}

private struct SessionRow: View {
    let info: HerdrSessionInfo
    let current: Bool
    let pick: () -> Void

    var body: some View {
        let usable = info.selectable || current
        Button(action: pick) {
            HStack(spacing: Space.sm) {
                Circle().fill(info.running ? AgentState.done.color : Color.secondary.opacity(0.6)).frame(width: 8, height: 8)
                // A row that cannot be picked is quieter, not faint: its name and state still have to be read.
                Text(info.name).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle).foregroundStyle(usable ? Color.primary : Color.secondary)
                Spacer(minLength: Space.sm)
                if current {
                    Text("current").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Color.accentColor)
                        .padding(.horizontal, Space.sm).padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                } else {
                    Text(info.stateLabel).font(.system(size: 11)).foregroundStyle(usable ? Color.secondary : Color.secondary.opacity(0.8))
                }
            }
            .padding(.horizontal, Space.sm).frame(height: 28)
            .background(current ? Color.accentColor.opacity(0.10) : Color.clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!usable)
        .help(info.whyNotSelectable ?? (current ? "The session Conn shows now" : "Show this session in Conn"))
        .accessibilityIdentifier("session-row-\(info.name)")
    }
}

/// The Herdr client view while no session is connected: why, and the list. Replaces the "Attach to NAME" screen, which has no name to attach to.
struct NoSessionView: View {
    @EnvironmentObject var app: AppModel

    var body: some View {
        VStack(spacing: Space.md) {
            Image(systemName: "rectangle.stack").font(.system(size: 26)).foregroundStyle(.tertiary)
            if let why = app.sessionReason {
                Text(why.title).font(.system(size: 14, weight: .medium))
                Text(why.detail).font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 360)
            } else {
                Text("Looking for Herdr sessions…").font(.system(size: 14, weight: .medium))
            }
            if app.sessionReason != nil {
                SessionChooserView(inline: true)
                    .background(Color(nsColor: .controlBackgroundColor).opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.primary.opacity(0.10)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
