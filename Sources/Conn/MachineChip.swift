// The machine chip and the machine dot (multi-machine slice H3b; README "Machines"): the small capsule that names the machine on a row of another machine, and the dot of its link state.
import SwiftUI
import ConnCore

extension MachineLevel {
    /// The dot's colour: the same three as the single-machine status bar's (live green, connecting yellow, not answering red); a fixture's stand-in is purple there too.
    func color(fixture: Bool = false) -> Color {
        if fixture && self == .up { return .purple }
        switch self {
        case .up: return .green
        case .connecting: return .yellow
        case .down: return .red
        }
    }

    /// The state in words, for the dot's accessibility label (a colour alone says nothing).
    var words: String {
        switch self {
        case .up: return "up"
        case .connecting: return "connecting"
        case .down: return "not reachable"
        }
    }
}

/// The dot before a machine's name.
struct MachineDot: View {
    let level: MachineLevel
    var fixture = false
    var size: CGFloat = 7

    var body: some View {
        Circle().fill(level.color(fixture: fixture)).frame(width: size, height: size).accessibilityLabel(level.words)
    }
}

/// The machine's name on a row of the AGENTS list. Its text is the machine's label; a long label is cut at the end and the agent's name beside it is not.
struct MachineChip: View {
    let label: String

    var body: some View {
        Text(label)
            .font(.system(size: 10.5, weight: .medium)).lineLimit(1).truncationMode(.tail)
            .foregroundStyle(.secondary)
            .frame(maxWidth: MachineChip.maxWidth - 2 * Space.sm).fixedSize(horizontal: true, vertical: false)      // as wide as its text, cut at the limit
            .padding(.horizontal, Space.sm).padding(.vertical, 2)
            .background(Color.primary.opacity(0.08), in: Capsule())
            .accessibilityElement(children: .ignore).accessibilityLabel("on \(label)")
            .help("This agent runs on \(label)")
    }

    /// The widest a chip gets: about 9 characters of a label, then it is cut.
    static let maxWidth: CGFloat = 80
}
