// The sidebar's truth on screen (ROADMAP L8, L22, L7): the glyph of a live, quiet or last-known row, the strip after Herdr was away, the "not found" rows,
// the empty states, and the ladder behind the status bar's link. Every mark has a glyph and words of its own: none relies on colour alone.
import SwiftUI
import ConnCore

/// The glyph at the start of an agent row: the state's own symbol for a live row, a clock for a quiet one, a crossed-out antenna for a last-known one.
struct AgentRowGlyph: View {
    let status: AgentRowStatus
    var size: CGFloat = 13
    /// The width the glyph takes in a row at its default size (`size + 4`), so a row that has no glyph can leave the same room.
    static let slot: CGFloat = 13 + 4

    private var symbol: String {
        switch status.glyph {
        case .state(let s): return s.symbol
        case .quiet: return "clock"
        case .lastKnown: return "antenna.radiowaves.left.and.right.slash"
        }
    }

    private var color: Color {
        switch status.glyph {
        case .state(let s): return s.color
        case .quiet: return AgentState.working.color.opacity(0.7)
        case .lastKnown: return Color.secondary
        }
    }

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: size + 4)
            .accessibilityLabel(status.accessibility)
    }
}

/// The line at the top of the AGENTS list after an outage: who came back, with a way to clear it.
struct RestartStrip: View {
    @EnvironmentObject var app: AppModel
    let text: String
    let missing: Int

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
            Image(systemName: missing > 0 ? "exclamationmark.arrow.triangle.2.circlepath" : "arrow.triangle.2.circlepath")
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(missing > 0 ? AgentState.blocked.color : Color.secondary)
            Text(text).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("Clear") { app.dismissRestartReport() }
                .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(Color.accentColor)
                .help(missing > 0 ? "Stop listing the agents that did not come back" : "Hide this")
                .accessibilityIdentifier("restart-strip-clear")
        }
        .padding(.horizontal, Space.md).padding(.vertical, Space.xs)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: Space.sm, style: .continuous))
        .padding(.horizontal, Space.xs).padding(.bottom, Space.xs)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("restart-strip")
    }
}

/// An agent that was in the sidebar before Herdr went away and has not reported again: dimmed, no number, no click, only what is known of it.
struct NotFoundRow: View {
    let missing: MissingAgent
    let now: Date
    let privacy: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "questionmark.circle").font(.system(size: 13, weight: .semibold)).foregroundStyle(.tertiary).frame(width: AgentRowGlyph.slot)
            VStack(alignment: .leading, spacing: 1) {
                Text(missing.agent.name).font(.system(size: 13, weight: .medium)).lineLimit(2).truncationMode(.tail)
                    .redacted(reason: privacy ? .placeholder : [])
                Text("\(missing.agent.harness) · not found").font(.system(size: 11)).foregroundStyle(.secondary)
                Text("last seen \(AgeText.ago(now.timeIntervalSince(missing.lastSeen))), was \(missing.agent.state.label)").font(.system(size: 10.5)).foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 8).padding(.vertical, Space.xs)
        .opacity(0.7)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(privacy ? "agent" : missing.agent.name), not found, last seen \(AgeText.ago(now.timeIntervalSince(missing.lastSeen)))")
        .accessibilityIdentifier("agent-not-found")
    }
}

/// What the AGENTS list says when it has no rows: never a blank.
struct AgentsEmptyState: View {
    @EnvironmentObject var app: AppModel
    let now: Date

    private var words: String {
        switch app.store.link {
        case .connecting: return "Connecting to Herdr…"
        case .reconnecting(let why): return "Herdr is not reachable: \(app.ladder.headline(now: now) ?? why)"
        case .live, .fixture: return "No agents in this session"
        }
    }

    var body: some View {
        Text(words)
            .font(.system(size: 12)).foregroundStyle(.secondary)
            .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Space.md).padding(.vertical, Space.sm)
            .accessibilityIdentifier("agents-empty")
    }
}

/// The ladder: every hop with its state and how long it has been that way, the first failed one named at the top. Opens from the status bar's link.
struct LinkLadderView: View {
    @EnvironmentObject var app: AppModel

    private func symbol(_ k: HopStatus.Kind) -> String {
        switch k {
        case .ok: return "checkmark.circle.fill"
        case .failed: return "xmark.octagon.fill"
        case .unchecked: return "questionmark.circle"
        }
    }

    private func color(_ k: HopStatus.Kind) -> Color {
        switch k {
        case .ok: return AgentState.done.color
        case .failed: return AgentState.blocked.color
        case .unchecked: return Color.secondary
        }
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            VStack(alignment: .leading, spacing: Space.sm) {
                Text(app.ladder.headline(now: ctx.date) ?? "Every hop that was checked is ok").font(.system(size: 12, weight: .semibold))
                    .accessibilityIdentifier("ladder-headline")
                ForEach(app.ladder.hops, id: \.hop) { h in
                    HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                        Image(systemName: symbol(h.status.kind)).foregroundStyle(color(h.status.kind)).frame(width: Space.lg)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(app.ladder.line(h.hop, now: ctx.date)).font(.system(size: 11.5)).fixedSize(horizontal: false, vertical: true)
                            if app.ladder.firstFailed?.hop == h.hop { Text("the first hop that failed").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(color(.failed)) }
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("ladder-\(h.hop.rawValue)")
                }
                Text("Conn only reads what it already holds. It asks the reader and the organizer nothing.").font(.system(size: 10.5)).foregroundStyle(.tertiary)
            }
            .padding(12).frame(width: 360, alignment: .leading)
        }
    }
}
