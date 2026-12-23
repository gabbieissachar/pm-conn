// The compose box: the one place Conn can write text to a pane. Off unless sending is on for the agent's machine, with a
// short undo window before anything is sent, and the text comes back into the box if delivery fails.
import SwiftUI
import ConnCore

struct HeldBanner: View {
    @EnvironmentObject var app: AppModel
    let h: HeldMessage

    /// The agent the message goes to, with its machine when there is more than one.
    private var to: String { app.machineName(h.agent.machine).map { "\(h.agentName) on \($0)" } ?? h.agentName }

    var body: some View {
        HStack(spacing: 8) {
            switch h.phase {
            case .held: Image(systemName: "hourglass"); Text("Sending to \(to) in \(h.secondsLeft)s.")
            case .sending: ProgressView().controlSize(.small); Text("Sending to \(to)…")
            case .sent: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green); Text("Sent to \(to).")
            case .undone: Image(systemName: "arrow.uturn.backward"); Text("Taken back into the box.")
            case .failed(let why): Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange); Text("Not sent: \(why). Your text is back in the box.").lineLimit(2)
            }
            Spacer()
            if h.phase == .held { Button("Undo") { app.undoHeld() }.buttonStyle(.borderless).keyboardShortcut("z", modifiers: .command) }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 12).padding(.vertical, Space.sm)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .transition(.opacity)
    }
}

struct ComposeBar: View {
    @EnvironmentObject var app: AppModel

    var body: some View {
        VStack(spacing: 8) {
            if let h = app.held { HeldBanner(h: h) }
            if let a = app.selectedAgent {
                VStack(alignment: .leading, spacing: Space.xs) {
                    HStack {
                        Text("To \(a.name)\(app.machineName(a.machine).map { " on \($0)" } ?? "") · \(a.state.label)").font(.system(size: 11)).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                            .redacted(reason: app.privacy ? .placeholder : [])
                        Spacer(minLength: 8)
                        if app.selectedWritesEnabled {
                            Button("Turn off Herdr sending") { app.disableWrites(a.machine) }.buttonStyle(.link).font(.system(size: 11))
                        } else {
                            Label("Sending to \(app.sendingName(a.machine)) is off", systemImage: "lock.fill").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.orange)
                            Button("Turn on…") { app.askToTurnOnSending(a.machine) }.buttonStyle(.link).font(.system(size: 11))
                        }
                    }
                    if app.selectedWritesEnabled, let why = app.composeProblem {
                        Label(why, systemImage: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(Color.orange)
                    }
                    HStack(alignment: .bottom, spacing: 8) {
                        TextField(app.composePlaceholder(for: a), text: $app.compose, axis: .vertical)
                            .textFieldStyle(.plain).lineLimit(1...5).font(.system(size: 13))
                            .padding(.horizontal, Space.sm).padding(.vertical, 8)
                            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(Color.primary.opacity(0.10)))
                            .disabled(!app.selectedWritesEnabled)
                            .opacity(app.selectedWritesEnabled ? 1 : 0.55)
                        Button("Send") { app.send() }
                            .fixedSize()
                            .keyboardShortcut(.return, modifiers: .command)
                            .disabled(app.composeText.isEmpty || !app.selectedWritesEnabled || app.composeProblem != nil)
                            .help("⌘↩ sends the text and Enter to this agent after a short undo window")
                    }
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, Space.sm)
        .background(.bar)
    }
}
