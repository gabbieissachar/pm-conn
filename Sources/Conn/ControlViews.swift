// The views of the key path (README "Stopping an agent"): the stop button, and the receipt that follows a control from "sending" to what Herdr reported.
// The words come from ConnCore's `ControlReceiptText`, so a row and the Agent view say the same thing and a unit test can read them.
import SwiftUI
import ConnCore

/// Whether the pointer is over the sidebar row this view sits in (`SidebarRow` sets it), so a control can brighten without moving anything.
private struct SidebarRowHoveredKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var sidebarRowHovered: Bool {
        get { self[SidebarRowHoveredKey.self] }
        set { self[SidebarRowHoveredKey.self] = newValue }
    }
}

extension ControlReceiptLine.Tone {
    var color: Color {
        switch self {
        case .pending: return AgentState.working.color
        case .good: return AgentState.done.color
        case .caution: return Color.orange
        case .bad: return Color.red
        }
    }
}

/// The stop button: one click sends the harness's own stop key to this agent, through the gate. Shown only where it could act (`AppModel.canStop`), so a row never
/// carries a button the gate would refuse.
struct StopButton: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.sidebarRowHovered) private var rowHovered
    let agent: Agent
    var selected = false
    var size: CGFloat = 14
    @State private var hover = false

    var body: some View {
        let keys = InterruptTable.plan(forHarness: agent.harness)?.spoken
        let on = app.machineName(agent.machine).map { " on \($0)" } ?? ""
        Button { app.askToStop(agent) } label: {
            Image(systemName: "stop.circle")
                .font(.system(size: size, weight: .regular))
                .foregroundStyle(hover ? Color.red : (rowHovered || selected ? Color.secondary : Color.secondary.opacity(0.55)))
                .frame(width: size + Space.xs, height: size + Space.xs)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(keys.map { "Stop this agent\(on): asks first, then sends \($0) to its pane. Stopping can discard work in progress. Herdr's own state says whether it worked." } ?? "Stop this agent\(on) (no verified key for \(agent.harness))")
        .accessibilityLabel("Stop agent")
        .accessibilityIdentifier("agent-stop-\(agent.pane)")
    }
}

/// One receipt: what was sent, and where it stands. Pending shows a spinner and the seconds left; resolved shows what Herdr reported; unresolved says Conn does not know
/// and stays until dismissed; a refusal says why nothing was sent.
struct ControlReceiptView: View {
    @EnvironmentObject var app: AppModel
    let agent: AgentRef

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
            if let r = app.controls.latest(for: agent, now: ctx.date) {
                let line = ControlReceiptText.line(for: r, now: ctx.date, target: app.machines.count > 1 ? "\(r.agent)" : nil)
                HStack(alignment: .top, spacing: Space.xs) {
                    Group {
                        switch line.tone {
                        case .pending: ProgressView().controlSize(.small).scaleEffect(0.55)
                        case .good: Image(systemName: "checkmark.circle.fill")
                        case .caution: Image(systemName: "questionmark.circle.fill")
                        case .bad: Image(systemName: "exclamationmark.triangle.fill")
                        }
                    }
                    .font(.system(size: 11)).foregroundStyle(line.tone.color).frame(width: Space.md, height: Space.md)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(line.title).font(.system(size: 11.5, weight: .medium)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                        if let d = line.detail { Text(d).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(3).fixedSize(horizontal: false, vertical: true) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if line.canDismiss {
                        Button { app.dismissControl(r.id) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)) }
                            .buttonStyle(.plain).foregroundStyle(.secondary).help("Dismiss this receipt")
                            .accessibilityIdentifier("control-receipt-dismiss")
                    }
                }
                .padding(.horizontal, Space.sm).padding(.vertical, Space.xs)
                .background(line.tone.color.opacity(0.12), in: RoundedRectangle(cornerRadius: Space.xs, style: .continuous))
                .overlay(alignment: .leading) { RoundedRectangle(cornerRadius: 1).fill(line.tone.color).frame(width: 2).padding(.vertical, Space.xs) }
                .padding(.top, Space.xs)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("control-receipt")
            }
        }
    }
}

/// The answer strip (A9): the keys that answer an agent that needs the captain, sent through the same gate as a stop and followed by the same receipt. Offered only for the
/// selected agent, so the screen it is answering is the one in front of the person, and never inside the Herdr client's own area (the client's size is every pane's size).
/// With sending off the keys are locked and say how to turn it on; in Privacy mode, where the screen is hidden, they are locked too.
/// Under the keys, the option Enter would pick when the agent's screen shows a list with a cursor in it (`CursorChoice`): under them, so the keys never move as it comes and goes.
struct AnswerStrip: View {
    @EnvironmentObject var app: AppModel
    let agent: Agent
    /// One row with a label, for the Agent view's bar; the sidebar's strip wraps to the width of the row.
    var wide = false

    var body: some View {
        if !app.writesEnabled(for: agent.id) {
            HStack(spacing: Space.xs) {
                Image(systemName: "lock.fill").font(.system(size: 10))
                Text("Keys are off: sending to \(app.sendingName(agent.machine)) is off.").font(.system(size: 11)).fixedSize(horizontal: false, vertical: true)
                Button("Turn on\u{2026}") { app.askToTurnOnSending(agent.machine) }.buttonStyle(.link).font(.system(size: 11))
            }
            .foregroundStyle(Color.orange)
            .padding(.top, Space.xs)
            .accessibilityIdentifier("answer-strip-locked")
        } else {
            keys.task(id: app.canAnswer(agent) ? agent.id : nil) { app.readEnterChoice(agent, dropping: true) }
        }
    }

    @ViewBuilder private var keys: some View {
        if wide {
            VStack(alignment: .leading, spacing: 0) {
                // In a narrow centre column the words go above the keys: a key is never squeezed to "En...".
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Space.xs) {
                        wideLabel
                        wideKeys
                        Spacer(minLength: 0)
                        wideNote
                    }
                    VStack(alignment: .leading, spacing: Space.xs) {
                        HStack(spacing: Space.xs) { wideLabel; Spacer(minLength: 0); wideNote }
                        HStack(spacing: Space.xs) { wideKeys }
                    }
                }
                .padding(.vertical, Space.xs)
                enterLine.padding(.bottom, Space.xs)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("answer-strip")
        } else {
            // Two fixed lines in the sidebar: move and confirm, then the numbered answers and yes or no.
            VStack(alignment: .leading, spacing: Space.xs) {
                if let on = app.machineName(agent.machine) { Text("Keys go to \(on)").font(.system(size: 10.5)).foregroundStyle(.tertiary) }
                HStack(spacing: Space.xs) { ForEach(Array(ControlKey.answerStrip.prefix(5)), id: \.self) { key($0) } }
                HStack(spacing: Space.xs) { ForEach(Array(ControlKey.answerStrip.dropFirst(5)), id: \.self) { key($0) } }
                enterLine
            }
            .padding(.top, Space.xs)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("answer-strip")
        }
    }

    private var wideLabel: some View {
        Text(app.machineName(agent.machine).map { "Answer on \($0) with a key" } ?? "Answer with a key").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
    }
    private var wideKeys: some View { ForEach(ControlKey.answerStrip, id: \.self) { key($0).fixedSize() } }
    private var wideNote: some View {
        Text(app.privacy ? "Locked in privacy mode" : "One key per click").font(.system(size: 10.5)).foregroundStyle(.tertiary).lineLimit(1)
    }

    /// One line, cut with an ellipsis. While a key is on its way it is an empty line, so the rows below do not jump.
    @ViewBuilder private var enterLine: some View {
        if let choice = app.enterChoice(for: agent) {
            (Text("Enter picks: ").foregroundColor(.secondary) + Text(verbatim: choice.words ?? ""))
                .font(.system(size: 11)).lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .opacity(choice.words == nil ? 0 : 1)
                .help(choice.words.map { "Enter picks: \($0)" } ?? "")
                .accessibilityIdentifier("enter-choice")
        }
    }

    private func key(_ k: ControlKey) -> some View {
        // An answer waits for Herdr to show the agent moved on; until then another answer would land on whatever it asks next. A key that only moves the selection never waits.
        let waiting = !k.isNavigation && app.controls.pending(for: agent.id) != nil
        let off = !app.canAnswer(agent) || waiting
        // Enter says what it would pick, and reads the screen again as the pointer comes to it: the person may have moved the cursor in the pane itself.
        let picks = k == .enter ? app.enterChoice(for: agent)?.words.map { "Enter picks: \($0)\n" } ?? "" : ""
        return Button { app.requestKey(k, for: agent) } label: {
            Text(k.label).font(.system(size: 11, weight: .medium)).lineLimit(1)
                .frame(minWidth: Space.xl).padding(.horizontal, Space.xs).padding(.vertical, Space.xs)
                .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: Space.xs, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Space.xs, style: .continuous).strokeBorder(Color.primary.opacity(0.16)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(off)
        .opacity(off ? 0.4 : 1)
        .help(k.isNavigation ? "Press \(k.label) in this agent's pane: it moves the selection on the agent's screen"
                             : "\(picks)Press \(k.label) in this agent's pane. Herdr's own state says whether the agent moved on.")
        .onHover { if $0 && k == .enter { app.readEnterChoice(agent) } }
        .accessibilityLabel("Press \(k.label)")
        .accessibilityIdentifier("answer-key-\(k.herdrName)")
    }
}

/// The selected agent's strip (when it needs you) and receipt across the bottom of the Agent view, above the compose box. It takes no room while there is nothing to say.
struct AgentControlBar: View {
    @EnvironmentObject var app: AppModel

    var body: some View {
        if let a = app.selectedAgent {
            let strip = app.showsAnswerStrip(a)
            if strip || app.controls.hasRecords(for: a.id) {
                VStack(alignment: .leading, spacing: 0) {
                    Divider()
                    if strip { AnswerStrip(agent: a, wide: true).padding(.horizontal, Space.md) }
                    if app.controls.hasRecords(for: a.id) { ControlReceiptView(agent: a.id).padding(.horizontal, Space.md).padding(.bottom, Space.xs) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// The question before a stop (`StopConfirmation`): stopping can discard work in progress, what Conn will press, and the Stop and Cancel buttons. A modifier of its own because the
/// window's chain of dialogs is already more than the compiler can check in one expression.
struct StopConfirmationDialog: ViewModifier {
    @EnvironmentObject var app: AppModel

    func body(content: Content) -> some View {
        let words = app.pendingStop.map { app.stopConfirmation(for: $0) }
        content.confirmationDialog(words?.title ?? "Stop this agent?", isPresented: $app.showStopConfirm, titleVisibility: .visible) {
            Button(words?.confirmLabel ?? "Stop", role: .destructive) { app.confirmStop() }
            Button("Cancel", role: .cancel) { app.cancelStop() }
        } message: {
            Text(words?.message ?? "")
        }
    }
}
