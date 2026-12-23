// The status bar with several machines (multi-machine slice H3b; README "Machines"): one segment per machine in the style of the single-machine bar (`● mac · Herdr sending: off`,
// `● mbp · tunnel up · Herdr sending: off`), a small popover per machine, and the notice for links-file entries that were skipped. With one machine none of this shows.
import SwiftUI
import ConnCore

/// The machines' segments of the status bar. The first machine keeps its session button, so the chooser stays one click away.
struct FleetStatusSegments: View {
    @EnvironmentObject var app: AppModel

    var body: some View {
        let p = app.presentation()
        HStack(spacing: Space.md) {
            ForEach(p.segments, id: \.id) { seg in
                if let m = app.machine(seg.id) { MachineSegment(machine: m, segment: seg, first: seg.id == p.firstMachine) }
            }
            if let notice = p.problemsNotice(app.machineProblems) { MachineProblemsButton(notice: notice) }
        }
    }
}

/// One machine's segment: its dot and words are a button that opens the machine's popover.
struct MachineSegment: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var machine: Machine
    let segment: FleetSegment
    let first: Bool
    @State private var shown = false

    var body: some View {
        HStack(spacing: Space.xs) {
            Button { shown.toggle() } label: {
                HStack(spacing: Space.xs) {
                    MachineDot(level: segment.level, fixture: segment.fixture)
                    Text(first ? segment.label : words).lineLimit(1).truncationMode(.tail).frame(maxWidth: 300, alignment: .leading).fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(segment.worst ? Color.primary : Color.secondary).fontWeight(segment.worst ? .semibold : .regular)
                }
            }
            .buttonStyle(.plain)
            .help("\(segment.label): \(segment.level.words). Click for details")
            .accessibilityIdentifier("status-machine-\(segment.id.rawValue)")
            .popover(isPresented: $shown, arrowEdge: .top) { MachinePopover(machine: machine, segment: segment).environmentObject(app) }
            if first {
                // This Mac's own session: the chooser button as the single-machine bar has it, then the words.
                // A `--remote` copy never switches sessions of this Mac, and the single-machine bar has no chooser button for it either.
                if app.sessionPhase == .connected, !app.endpoint.isRemote { Text("·").foregroundStyle(.tertiary); SessionStatusButton().fixedSize(horizontal: true, vertical: false) }
                if !tail.isEmpty { Text("· \(tail)").lineLimit(1).fixedSize(horizontal: true, vertical: false) }
            }
        }
        // The segments keep their words; what gives way first on a narrow window is the rest of the bar (counts, stats).
        .layoutPriority(2)
    }

    /// `mbp · tunnel up · Herdr sending: off`: the label, the reason (empty for a plain live session), what Conn may do there.
    private var words: String {
        [segment.label, segment.reason, sendingWords].filter { !$0.isEmpty }.joined(separator: " \u{00b7} ")
    }

    /// For the first machine: the reason, then the sending state (the label and the session button come first).
    private var tail: String { [segment.reason, sendingWords].filter { !$0.isEmpty }.joined(separator: " \u{00b7} ") }

    private var sendingWords: String {
        guard segment.level == .up || segment.level == .connecting else { return "" }
        return machine.sendingOn ? "Herdr sending: on" : "Herdr sending: off"
    }
}

/// What one machine's popover says: its link, when it last answered, sending, and a Reconnect when that can help.
struct MachinePopover: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var machine: Machine
    let segment: FleetSegment

    var body: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            HStack(spacing: Space.sm) {
                MachineDot(level: segment.level, fixture: segment.fixture)
                Text(segment.label).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Spacer(minLength: Space.xs)
                if segment.label != segment.id.rawValue { Text(segment.id.rawValue).font(.system(size: 11)).foregroundStyle(.tertiary) }
            }
            line("Link", linkWords)
            line("Last answered", answered)
            sending
            if machine.offersReconnect {
                Button("Reconnect") { machine.reconnect() }.controlSize(.small)
                    .help(machine.tunnel != nil ? "Start the tunnel again now" : "Connect to Herdr again now")
                    .accessibilityIdentifier("machine-reconnect-\(segment.id.rawValue)")
            }
        }
        .padding(Space.md).frame(width: 300, alignment: .leading)
        .accessibilityIdentifier("machine-popover-\(segment.id.rawValue)")
    }

    private func line(_ title: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
            Text(title).font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 84, alignment: .leading)
            Text(text).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// The link in words, with the last error line when there is one (the tunnel's own words, or Herdr's).
    private var linkWords: String {
        segment.reason.isEmpty ? (segment.level == .up ? "Herdr answers" : segment.level.words) : segment.reason
    }

    private var answered: String {
        if machine.isLive { return "answering now" }
        return machine.lastSeen.map { "stopped answering at \(FleetPresentation.clock($0))" } ?? "has not answered since Conn started"
    }

    /// Sending, on or off for this machine alone (slice H3c): the same dialog and switch the single-machine status bar uses, for this machine's id.
    private var sending: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
            Text("Sending").font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 84, alignment: .leading)
            Text(machine.sendingOn ? "on" : "off").font(.system(size: 12))
            Spacer(minLength: 0)
            if machine.link == .live {
                // The compose box is the only other place that turns sending on, and it is in the Agent view (off by default): the stop control needs a way in too.
                Button(machine.sendingOn ? "Turn off sending" : "Turn on sending\u{2026}") { if machine.sendingOn { app.disableWrites(machine.id) } else { app.askToTurnOnSending(machine.id) } }
                    .buttonStyle(.link).font(.system(size: 12)).foregroundStyle(Color.accentColor).accessibilityIdentifier("status-sending-toggle")
                    .help(machine.sendingOn ? "Conn may type text and press keys in this session's agent panes when you ask" : "Conn sends nothing to this session until you turn this on")
            }
        }
    }
}

/// The links-file entries Conn skipped, once, in one popover (`MachineList.problems`). It is among the machines' segments, so it shows only with two or more machines.
struct MachineProblemsButton: View {
    @EnvironmentObject var app: AppModel
    let notice: String
    @State private var shown = false

    var body: some View {
        Button { shown.toggle() } label: {
            HStack(spacing: Space.xs) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 9)).foregroundStyle(Color(nsColor: .systemOrange))
                Text(notice)
            }
        }
        .buttonStyle(.plain)
        .help("Entries of the links file that were left out. Click for the reasons")
        .accessibilityIdentifier("status-machine-problems")
        .popover(isPresented: $shown, arrowEdge: .top) { MachineProblemsList(problems: app.machineProblems) }
    }
}

/// What the skipped-entries popover says.
struct MachineProblemsList: View {
    let problems: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            Text("links.json: an entry was skipped").font(.system(size: 13, weight: .semibold))
            ForEach(Array(problems.enumerated()), id: \.offset) { _, why in
                Text(why).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(Space.md).frame(width: 300, alignment: .leading)
        .accessibilityIdentifier("machine-problems")
    }
}
