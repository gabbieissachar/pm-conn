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
        let measurements = Dictionary(uniqueKeysWithValues: PlanUsageShape.allCases.map { ($0, PlanUsageMeasure.width(row, shape: $0)) })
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
        let parts = row.map { PlanUsageWords.parts($0, shape: choice.shape, now: Date()) } ?? [.note("reading…")]
        return HStack(spacing: Space.xs) {
            ForEach(Array(parts.enumerated()), id: \.offset) { item in partView(item.element) }
            if model.multi { Image(systemName: "chevron.down").font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary) }
            if model.state.reading { ProgressView().controlSize(.mini).scaleEffect(0.7) }
        }
        .font(.system(size: 12)).padding(.horizontal, Space.sm).frame(minHeight: 24)
        .opacity(model.state.reading && row?.five?.percent != nil ? 0.55 : 1)
        .background(Capsule().fill(PlanUsageColors.tint(row)))
        .contentShape(Capsule())
        .help(row.map { PlanUsageWords.hover($0, now: Date(), next: model.state.nextAttemptAt, multi: model.multi) } ?? "Reading Claude usage for the first time since Conn opened.")
        .accessibilityIdentifier("plan-usage")
        .accessibilityLabel(row.map { "Claude usage, \($0.label.isEmpty ? "no reading" : $0.label)" } ?? "Claude usage")
        .accessibilityValue(row.map { PlanUsageWords.text(PlanUsageWords.parts($0, shape: .full, now: Date())).replacingOccurrences(of: " ahead", with: " ahead of pace") } ?? "reading…")
    }
    @ViewBuilder private func partView(_ part: PlanWidgetPart) -> some View {
        switch part {
        case .name(let s): Text(s).fontWeight(.medium).foregroundStyle(.secondary)
        case .window(let label, let value, let dot, let hollow, let tone, let ahead):
            HStack(spacing: Space.xs) {
                if let dot { Circle().fill(PlanUsageColors.dot(dot)).frame(width: 8, height: 8) }
                else if hollow { Circle().stroke(Color(nsColor: .tertiaryLabelColor), lineWidth: 1.5).frame(width: 8, height: 8) }
                Text(label).foregroundStyle(.secondary)
                Text(value).fontWeight(.semibold).monospacedDigit().foregroundStyle(tone == .bad ? PlanUsageColors.redText : tone == .warn ? PlanUsageColors.amber : (tone == .muted ? Color.secondary : Color.primary))
                if let ahead { Text(ahead == .word ? "ahead" : "▲").font(.system(size: 10, weight: .semibold)).foregroundStyle(PlanUsageColors.amber).padding(.horizontal, 4).background(Capsule().fill(PlanUsageColors.aheadFill)) }
            }
        case .marker(let level, let hollow):
            if hollow { Circle().stroke(Color(nsColor: .tertiaryLabelColor), lineWidth: 1.5).frame(width: 8, height: 8) }
            else if let level { Circle().fill(PlanUsageColors.dot(level)).frame(width: 8, height: 8) }
        case .limit(let label, let back): HStack(spacing: Space.xs) { Circle().fill(PlanUsageColors.dot(.bad)).frame(width: 8, height: 8); Text([label, back].compactMap { $0 }.joined(separator: " ")).foregroundStyle(PlanUsageColors.redText) }
        case .oldTag(let s): Text(s).font(.system(size: 10, weight: .semibold)).foregroundStyle(PlanUsageColors.amber).padding(.horizontal, 4).background(Capsule().fill(PlanUsageColors.aheadFill))
        case .note(let s): Text(s).foregroundStyle(.secondary)
        }
    }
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

enum PlanUsageMeasure {
    static func width(_ row: PlanRow?, shape: PlanUsageShape) -> Double {
        let parts = row.map { PlanUsageWords.parts($0, shape: shape, now: Date()) } ?? [.note("reading…")]
        let text = PlanUsageWords.text(parts)
        let marks = parts.reduce(0.0) { total, part in
            guard case .window(_, _, let dot, let hollow, _, let ahead) = part else { return total }
            return total + (dot != nil || hollow ? 12 : 0) + (ahead == nil ? 0 : 8)
        }
        return Double((text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium)]).width) + 16 + marks + Double(max(0, parts.count - 1) * 4)
    }
}
