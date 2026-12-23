import AppKit
import ConnCore
import ConnReader
import SwiftUI

struct PlanUsageToolbarItem: View {
    @ObservedObject var model: PlanUsageModel
    let windowWidth: Double
    let viewButtons: Int
    let focusRunning: Bool
    let machineLines: [MachineLine]
    private var row: PlanRow? { model.shownRow }
    private var choice: ToolbarShare.Choice {
        let measurements = Dictionary(uniqueKeysWithValues: PlanUsageShape.allCases.map { ($0, PlanUsageMeasure.width(row, shape: $0, multi: model.multi)) })
        let spare = MachineLine.spare(windowWidth: windowWidth)
        let machine: [MachineForm: Double]? = machineLines.isEmpty ? nil : [
            .wide: LinkedMachinesLine.measuredWidth(machineLines, form: .wide, narrow: windowWidth < MachineLine.wideFrom, spare: spare),
            .short: LinkedMachinesLine.measuredWidth(machineLines, form: .short, narrow: windowWidth < MachineLine.wideFrom, spare: spare),
            .dot: 24.0
        ]
        return ToolbarShare.choose(free: ToolbarShare.free(windowWidth: windowWidth, viewButtons: viewButtons, focusRunning: focusRunning), windowWidth: windowWidth, machine: machine, shapes: measurements)
    }
    var machineForm: MachineForm { choice.machine ?? .wide }
    var selectedShape: PlanUsageShape { choice.shape }
    var body: some View {
        Group {
            if model.multi {
                Button { model.listShown.toggle() } label: { label }
                    .buttonStyle(.plain).popover(isPresented: $model.listShown, arrowEdge: .bottom) { PlanUsageList(model: model).frame(width: 312) }
            } else { label }
        }
    }
    private var label: some View {
        PlanUsageLabel(row: row, shape: choice.shape, multi: model.multi, reading: model.state.reading)
            .help(row.map { PlanUsageWords.hover($0, now: Date(), next: model.state.nextAttemptAt, multi: model.multi) } ?? "Reading Claude usage for the first time since Conn opened.")
            .accessibilityIdentifier("plan-usage")
            .accessibilityLabel(row.map { "Claude usage, \($0.label.isEmpty ? "no reading" : $0.label)" } ?? "Claude usage")
            .accessibilityValue(row.map { PlanUsageWords.text(PlanUsageWords.parts($0, shape: .full, now: Date())).replacingOccurrences(of: " ahead", with: " ahead of pace") } ?? "reading…")
    }
}

/// What the usage item draws. It keeps its own width, so no figure or window word is ever cut to "…": the toolbar has to give it that width, and a
/// toolbar short of room gets a shorter shape (`ToolbarShare`), not a squeezed one. The shorter shapes shorten a long account name on purpose.
struct PlanUsageLabel: View {
    let row: PlanRow?
    let shape: PlanUsageShape
    let multi: Bool
    let reading: Bool
    static func parts(_ row: PlanRow?, shape: PlanUsageShape) -> [PlanWidgetPart] {
        row.map { PlanUsageWords.parts($0, shape: shape, now: Date()) } ?? [.note("reading…")]
    }
    static func aheadWords(_ mark: PlanAheadMark) -> String { mark == .word ? "ahead" : "▲" }
    var body: some View {
        HStack(spacing: Space.xs) {
            ForEach(Array(Self.parts(row, shape: shape).enumerated()), id: \.offset) { item in partView(item.element) }
            if multi { Image(systemName: "chevron.down").font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary).frame(width: PlanUsageType.chevron) }
            if reading { ProgressView().controlSize(.mini).scaleEffect(0.7).frame(width: PlanUsageType.spinner, height: PlanUsageType.spinner) }
        }
        .font(Font(PlanUsageType.text as CTFont)).padding(.horizontal, Space.sm).frame(minHeight: 24)
        .fixedSize()
        .opacity(reading && row?.five?.percent != nil ? 0.55 : 1)
        .background(Capsule().fill(PlanUsageColors.tint(row)))
        .contentShape(Capsule())
    }
    @ViewBuilder private func partView(_ part: PlanWidgetPart) -> some View {
        switch part {
        case .name(let s): Text(s).font(Font(PlanUsageType.name as CTFont)).foregroundStyle(.secondary)
        case .window(let label, let value, let dot, let hollow, let tone, let ahead):
            HStack(spacing: Space.xs) {
                if let dot { filled(dot) }
                else if hollow { ring }
                Text(label).foregroundStyle(.secondary)
                Text(value).font(Font(PlanUsageType.value as CTFont)).foregroundStyle(tone == .bad ? PlanUsageColors.redText : tone == .warn ? PlanUsageColors.amber : (tone == .muted ? Color.secondary : Color.primary))
                if let ahead { tag(Self.aheadWords(ahead)) }
            }
        case .marker(let level, let hollow):
            if hollow { ring }
            else if let level { filled(level) }
        case .limit(let label, let back): Text([label, back].compactMap { $0 }.joined(separator: " ")).foregroundStyle(PlanUsageColors.redText)
        case .oldTag(let s): tag(s)
        case .note(let s): Text(s).foregroundStyle(.secondary)
        }
    }
    private func filled(_ level: PlanLevel) -> some View { Circle().fill(PlanUsageColors.dot(level)).frame(width: PlanUsageType.dot, height: PlanUsageType.dot) }
    private var ring: some View { Circle().stroke(Color(nsColor: .tertiaryLabelColor), lineWidth: 1.5).frame(width: PlanUsageType.dot, height: PlanUsageType.dot) }
    private func tag(_ words: String) -> some View {
        Text(words).font(Font(PlanUsageType.tag as CTFont)).foregroundStyle(PlanUsageColors.amber).padding(.horizontal, Space.xs).background(Capsule().fill(PlanUsageColors.aheadFill))
    }
}

/// The fonts and fixed sizes the usage item is drawn with. `PlanUsageMeasure` adds up the same ones, so the width the toolbar shares out is the width drawn.
enum PlanUsageType {
    static let text = NSFont.systemFont(ofSize: 12)
    static let name = NSFont.systemFont(ofSize: 12, weight: .medium)
    static let value = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
    static let tag = NSFont.systemFont(ofSize: 10, weight: .semibold)
    static let dot: CGFloat = 8
    static let chevron: CGFloat = 10
    static let spinner: CGFloat = 10
}

/// A title bar item that takes a share of the room at the right: the machine line and the usage item. It is drawn again when the usage model or
/// Focus changes, so the two always take the same share. The window's view observes neither of them.
struct SharedToolbarItem<Content: View>: View {
    @ObservedObject var usage: PlanUsageModel
    @ObservedObject var focus: FocusCoordinator
    let content: () -> Content
    var body: some View { content() }
}

private enum PlanUsageColors {
    static let amber = color(light: 0xe99b2e, dark: 0xf2b45e)
    static let redText = color(light: 0xb4232d, dark: 0xff8a8a)
    static func dot(_ level: PlanLevel) -> Color {
        switch level { case .ok: color(light: 0x35b99a, dark: 0x35b99a); case .warn: color(light: 0xe99b2e, dark: 0xe99b2e); case .bad: color(light: 0xcd5164, dark: 0xcd5164) }
    }
    static func tint(_ row: PlanRow?) -> Color {
        guard let row else { return .clear }
        if case .limit = row.status { return color(light: 0xcd5164, dark: 0xff6b7f, lightAlpha: 0.16, darkAlpha: 0.22) }
        let levels = [row.five?.level, row.week?.level].compactMap { $0 }
        if levels.contains(.bad) { return color(light: 0xcd5164, dark: 0xff6b7f, lightAlpha: 0.16, darkAlpha: 0.22) }
        if levels.contains(.warn) { return color(light: 0xe99b2e, dark: 0xe99b2e, lightAlpha: 0.17, darkAlpha: 0.22) }
        return .clear
    }
    static let aheadFill = color(light: 0xfff0d9, dark: 0xf2b45e, lightAlpha: 1, darkAlpha: 0.24)
    private static func color(light: UInt32, dark: UInt32, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let hex = isDark ? dark : light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: isDark ? darkAlpha : lightAlpha)
        })
    }
}

struct PlanUsageList: View {
    @ObservedObject var model: PlanUsageModel
    var body: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            HStack { Text("CLAUDE PLAN USAGE").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary); Spacer(); Text(model.state.reading ? "reading…" : (model.shownRow?.readAt.map { "Read \(PlanUsageWords.clockText($0, now: Date()))" } ?? "reading…")).font(.system(size: 11)).foregroundStyle(.secondary) }
            ForEach(model.rows) { row in
                Button { model.choose(row.id) } label: {
                    HStack(alignment: .top) { Image(systemName: row.id == model.shownID ? "checkmark" : "circle"); VStack(alignment: .leading) { Text(row.label).font(.system(size: 12.5, weight: .semibold)); Text(PlanUsageWords.text(PlanUsageWords.parts(row, shape: .compact, now: Date()))).font(.system(size: 11)); Text(PlanUsageWords.secondLine(row, now: Date())).font(.system(size: 11)).foregroundStyle(.secondary) } }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("plan-usage-row-\(row.id)")
            }
            Divider()
            if let failure = model.state.failure {
                Text("Last read failed \(PlanUsageWords.clockText(failure.at, now: Date())): \(failure.reason). Trying again \(model.state.nextAttemptAt.map { PlanUsageWords.clockText($0, now: Date()) } ?? "soon").")
                    .font(.system(size: 11)).foregroundStyle(.red)
            } else {
                Text("Next read about \(model.state.nextAttemptAt.map { PlanUsageWords.clockText($0, now: Date()) } ?? "soon").").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Button("Read now") { model.readNow() }.disabled(model.state.reading).accessibilityIdentifier("plan-usage-read-now")
        }.padding(12)
    }
}

/// How wide `PlanUsageLabel` draws, from its parts. Room for the spinner is counted whether or not a read runs now, so a read does not change the shape.
@MainActor enum PlanUsageMeasure {
    static func width(_ row: PlanRow?, shape: PlanUsageShape, multi: Bool) -> Double {
        var widths = PlanUsageLabel.parts(row, shape: shape).map { partWidth($0) }
        if multi { widths.append(PlanUsageType.chevron) }
        widths.append(PlanUsageType.spinner)
        return widths.reduce(0, +) + Double(widths.count - 1) * Space.xs + 2 * Space.sm
    }
    private static func partWidth(_ part: PlanWidgetPart) -> Double {
        switch part {
        case .name(let s): return text(s, PlanUsageType.name)
        case .window(let label, let value, let dot, let hollow, _, let ahead):
            let mark: Double = dot != nil || hollow ? PlanUsageType.dot + Space.xs : 0
            let tag: Double = ahead.map { Space.xs + tagWidth(PlanUsageLabel.aheadWords($0)) } ?? 0
            return mark + text(label, PlanUsageType.text) + Space.xs + text(value, PlanUsageType.value) + tag
        case .marker: return PlanUsageType.dot
        case .limit(let label, let back): return text([label, back].compactMap { $0 }.joined(separator: " "), PlanUsageType.text)
        case .oldTag(let s): return tagWidth(s)
        case .note(let s): return text(s, PlanUsageType.text)
        }
    }
    private static func tagWidth(_ words: String) -> Double { text(words, PlanUsageType.tag) + 2 * Space.xs }
    private static func text(_ words: String, _ font: NSFont) -> Double { Double((words as NSString).size(withAttributes: [.font: font]).width).rounded(.up) }
}
