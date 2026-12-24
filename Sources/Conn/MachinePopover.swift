// The status bar with several machines (multi-machine slice H3b; README "Machines"): one segment per machine in the style of the single-machine bar (`● mac · Herdr sending: off`,
// `● mbp · tunnel up · Herdr sending: off`), a small popover per machine, and the notice for links-file entries that were skipped. With one machine none of this shows.
import SwiftUI
import ConnCore

/// The status bar's lead for a session of this Mac: the words around the session button, and with several machines the first machine's segment around it, then the other machines'.
/// The button is drawn at one place in both layouts: its popover is the chooser, and ticking a session there adds the second machine while the popover is open.
/// The pieces have no stack of their own, so each is a child of the status bar and a narrow window shortens them one by one. Inside one stack they shared one child's width,
/// which cut the session button to a single letter at the narrowest window.
struct SessionStatusSegments: View {
    @EnvironmentObject var app: AppModel
    /// The words before and after the session button with one machine (`Live ·`, `· observe only`).
    let lead: String
    let tail: String?

    var body: some View {
        let p = app.presentation()
        let first = p.segments.first
        let machine = first.flatMap { app.machine($0.id) }
        // The bar puts `sm` between its children. With several machines the paddings make that `xs` inside the first segment and `md` between two segments.
        let inside = first == nil ? 0 : Space.xs - Space.sm
        let between = Space.md - Space.sm
        // With several machines the segments keep their words (fixed size, the dot between them included); what gives way on a narrow window is the rest of the bar.
        if let seg = first, let m = machine {
            HStack(spacing: Space.xs) {
                MachineButton(machine: m, segment: seg, text: seg.label)
                Text("·").foregroundStyle(.tertiary)
            }
            .fixedSize()
        } else {
            Text(lead)
        }
        SessionStatusButton().fixedSize(horizontal: first != nil, vertical: false).padding(.horizontal, inside)
        if let seg = first, let m = machine {
            let words = MachineSegment.tail(app: app, machine: m, segment: seg)
            if !words.isEmpty { Text("· \(words)").lineLimit(1).fixedSize(horizontal: true, vertical: false) }
        } else if let tail = tail {
            Text(tail)
        }
        ForEach(p.segments.dropFirst(), id: \.id) { seg in
            if let m = app.machine(seg.id) { MachineSegment(machine: m, segment: seg, first: false).padding(.leading, between) }
        }
        if let notice = p.problemsNotice(app.machineProblems) { MachineProblemsButton(notice: notice).padding(.leading, between) }
    }
}

/// The machines' segments of a `--remote` copy's status bar with several machines: it shows no session of this Mac, so there is no session button.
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

/// A machine's dot and words in the status bar: a button that opens the machine's popover.
struct MachineButton: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var machine: Machine
    let segment: FleetSegment
    let text: String
    @State private var shown = false

    var body: some View {
        Button { shown.toggle() } label: {
            HStack(spacing: Space.xs) {
                MachineDot(level: segment.level, fixture: segment.fixture)
                Text(text).lineLimit(1).truncationMode(.tail).frame(maxWidth: 300, alignment: .leading).fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(segment.worst ? Color.primary : Color.secondary).fontWeight(segment.worst ? .semibold : .regular)
            }
        }
        .buttonStyle(.plain)
        .help("\(segment.label): \(segment.level.words). Click for details")
        .accessibilityIdentifier("status-machine-\(segment.id.rawValue)")
        .popover(isPresented: $shown, arrowEdge: .top) { MachinePopover(machine: machine, segment: segment).environmentObject(app) }
    }
}

/// One machine's segment. The first machine's words are its label alone, with the rest after it.
struct MachineSegment: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var machine: Machine
    let segment: FleetSegment
    let first: Bool

    var body: some View {
        HStack(spacing: Space.xs) {
            MachineButton(machine: machine, segment: segment, text: first ? segment.label : words)
            if first {
                let tail = Self.tail(app: app, machine: machine, segment: segment)
                if !tail.isEmpty { Text("· \(tail)").lineLimit(1).fixedSize(horizontal: true, vertical: false) }
            }
        }
        // The segments keep their words; what gives way first on a narrow window is the rest of the bar (counts, stats).
        .layoutPriority(2)
    }

    /// `mbp · tunnel up · Herdr sending: off`: the label, the reason (empty for a plain live session), what Conn may do there.
    private var words: String {
        [segment.label, segment.reason, Self.sendingWords(app: app, machine: machine, segment: segment)].filter { !$0.isEmpty }.joined(separator: " \u{00b7} ")
    }

    /// For the first machine: the reason, then the sending state (the label comes first, and the session button when there is one).
    @MainActor static func tail(app: AppModel, machine: Machine, segment: FleetSegment) -> String {
        [segment.reason, sendingWords(app: app, machine: machine, segment: segment)].filter { !$0.isEmpty }.joined(separator: " \u{00b7} ")
    }

    @MainActor private static func sendingWords(app: AppModel, machine: Machine, segment: FleetSegment) -> String {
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
