// The linked machines' line in the window toolbar (README "Linked machines in the title bar"). The reader's lite index names each
// linked machine and whether it answers; Conn reads it (GETs only, on the native reader's source) and draws `MachineLine`'s words.
// The same read says which conversations of those machines the reader lists (`takeIndex`, README "Machines").
// The same line under the header of a reader page inside Conn is hidden (`WebBox.hideMachineLine`): there it read as a label of the
// open conversation. A fixture launch has no server and reads nothing.
import SwiftUI
import ConnCore
import ConnReader

extension AppModel {
    func startMachineLines() {
        guard !config.fixture else { return }
        let source = nativeReader.source
        Task { [weak self] in
            var due = Date.distantPast, failures = 0
            while let shown = self.map({ $0.windowVisible }) {
                if shown, Date() >= due {
                    do {
                        let index = try await source.index()
                        failures = 0
                        self?.takeIndex(index)
                        // A node with no links never has a line: it is asked less often.
                        due = Date().addingTimeInterval(MachineLine.lines(index.machines).isEmpty ? 60 : 10)
                    } catch {
                        failures += 1
                        // One refused read is a reader that is restarting; two in a row and "up" is no longer known.
                        if failures >= 2 { self?.showMachineLines([]) }
                        due = Date().addingTimeInterval(10)
                    }
                }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    /// What one read of the reader's index says about the linked machines: the toolbar's lines, and which of their conversations the reader lists (only the merged index has any).
    func takeIndex(_ index: LiveIndex) {
        showMachineLines(MachineLine.lines(index.machines))
        takeFarSessions(FarSessions(index.conversations.compactMap { e in
            e.machine.flatMap { MachineID($0) }.map { FarSessions.Conversation(machine: $0, ids: [e.id] + e.ids.filter { $0 != e.id }, pane: e.pane) }
        }))
    }

    func showMachineLines(_ lines: [MachineLine]) { if lines != machineLines { machineLines = lines } }
}

/// The toolbar item: a dot for the worst state and the words, short in a narrow window, at their own width so none is cut. A long
/// machine name is shortened so that the words are no wider than the window has room for; the tooltip has every line in full.
struct LinkedMachinesLine: View {
    let lines: [MachineLine]
    let narrow: Bool
    var form: MachineForm = .wide
    /// `MachineLine.spare` of the window's width.
    let spare: Double

    /// The words for this window. `check` reads them too.
    static func words(_ lines: [MachineLine], narrow: Bool, spare: Double) -> String {
        let room = (MachineLine.widest(short: narrow).map { width($0.words, bold: $0.bold) }.max() ?? 0) + spare
        let bold = lines.contains { $0.tone == .bad }
        return MachineLine.bar(lines, short: narrow) { width($0, bold: bold) <= room }
    }

    private static func width(_ words: String, bold: Bool) -> Double {
        Double((words as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: bold ? .semibold : .regular)]).width)
    }

    static func measuredWidth(_ lines: [MachineLine], form: MachineForm, narrow: Bool, spare: Double) -> Double {
        if form == .dot { return 24 }
        let short = form == .short || narrow
        let words = words(lines, narrow: short, spare: spare)
        let bold = lines.contains { $0.tone == .bad }
        return width(words, bold: bold) + 8 + Space.xs + 2 * Space.sm
    }

    /// The reader page's `--ok` and `--open`.
    static func color(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { look in
            let hex = look.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: 1)
        })
    }
    static let ok = color(light: 0x2f6b45, dark: 0x8fd3a8)
    static let open = color(light: 0xb4232d, dark: 0xff8a8a)

    private var tone: MachineLine.Tone { lines.contains { $0.tone == .bad } ? .bad : lines.contains { $0.tone == .warn } ? .warn : .ok }

    var body: some View {
        HStack(spacing: Space.xs) {
            Circle().fill(tone == .ok ? Self.ok : Self.open).frame(width: 8, height: 8)
            if form != .dot { Text(Self.words(lines, narrow: form == .short || narrow, spare: spare))
                .font(.system(size: 12, weight: tone == .bad ? .semibold : .regular))
                .foregroundStyle(tone == .ok ? Color.secondary : tone == .warn ? Color.primary : Self.open)
                .lineLimit(1)
            }
        }
        .fixedSize()
        .padding(.horizontal, Space.sm)
        .help(MachineLine.full(lines))
        .accessibilityElement(children: .ignore).accessibilityLabel("Linked machines: " + MachineLine.full(lines)).accessibilityIdentifier("linked-machines")
    }
}
