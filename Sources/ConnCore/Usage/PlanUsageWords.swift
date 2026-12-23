import Foundation

public enum PlanUsageShape: CaseIterable, Sendable { case full, compact, tight, higherOnly }
public enum PlanTone: Equatable, Sendable { case normal, warn, bad, muted }
public enum PlanAheadMark: Equatable, Sendable { case word, triangle }
public enum PlanWidgetPart: Equatable, Sendable {
    case name(String)
    case marker(level: PlanLevel?, hollow: Bool)
    case window(label: String, value: String, dot: PlanLevel?, hollow: Bool, tone: PlanTone, ahead: PlanAheadMark?)
    case limit(label: String, back: String?)
    case oldTag(String)
    case note(String)
}

public enum PlanUsageWords {
    public static func parts(_ row: PlanRow, shape: PlanUsageShape, now: Date, calendar: Calendar = .current) -> [PlanWidgetPart] {
        let old: Bool
        switch row.status { case .old, .dropped: old = true; default: old = false }
        var out: [PlanWidgetPart] = []
        if case .nothingReadable = row.status { out.append(.marker(level: .warn, hollow: false)); out.append(.note("Claude usage: no reading")); return out }
        if !row.label.isEmpty { out.append(.name(cutName(row.label, to: shape == .full ? 14 : (shape == .compact ? 8 : 4)))) }
        if case .firstRead = row.status { out.append(.note("reading…")); return out }
        if case .noReading = row.status { out.append(.marker(level: nil, hollow: true)) }
        let windows: [(PlanWindowKind, PlanRow.Number?)] = [(.fiveHour, row.five), (.week, row.week)]
        let chosen: [(PlanWindowKind, PlanRow.Number?)]
        if shape == .higherOnly, let item = windows.max(by: { ($0.1?.percent ?? -1) < ($1.1?.percent ?? -1) }) { chosen = [item] } else { chosen = windows }
        for (kind, number) in chosen {
            guard let number else { continue }
            if case .limit(let limitKind, let back) = row.status, limitKind == kind {
                out.append(.marker(level: .bad, hollow: false))
                out.append(.limit(label: kind.rawValue + " limit", back: back.map { (shape == .tight || shape == .higherOnly ? "" : "back ") + resetText($0, now: now, calendar: calendar) })); continue
            }
            let value = number.percent.map { "\($0)%" } ?? "-"
            let tone: PlanTone = old || number.level == nil ? .muted : number.level == .bad ? .bad : number.level == .warn ? .warn : .normal
            let dot = shape == .tight || old ? nil : number.level
            out.append(.window(label: kind.rawValue, value: value, dot: dot, hollow: old || number.level == nil, tone: tone, ahead: !old && number.ahead ? (shape == .full ? .word : .triangle) : nil))
        }
        switch row.status {
        case .old(let n, _): out.append(.oldTag("old \(n)m"))
        case .dropped: out.append(.oldTag("no reading"))
        case .noReading: out.append(.oldTag("no reading"))
        default: break
        }
        return out
    }

    public static func text(_ parts: [PlanWidgetPart]) -> String {
        parts.flatMap { part -> [String] in
            switch part {
            case .name(let s), .oldTag(let s), .note(let s): return [s]
            case .marker: return []
            case .window(let label, let value, _, _, _, let ahead): return [label, value] + (ahead == .word ? ["ahead"] : (ahead == .triangle ? ["▲"] : []))
            case .limit(let label, let back): return [label] + (back.map { [$0] } ?? [])
            }
        }.joined(separator: " ")
    }

    public static func cutName(_ name: String, to max: Int) -> String {
        guard name.count > max, max > 1 else { return name }
        let start = (max - 1 + 1) / 2, end = (max - 1) / 2
        return String(name.prefix(start)) + "…" + (end == 0 ? "" : String(name.suffix(end)))
    }

    public static func resetText(_ resetsAt: Date, now: Date, calendar: Calendar = .current) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = calendar.timeZone
        f.dateFormat = calendar.isDate(resetsAt, inSameDayAs: now) ? "HH:mm" : "EEE HH:mm"
        return f.string(from: resetsAt)
    }
    public static func clockText(_ date: Date, now: Date, calendar: Calendar = .current) -> String { resetText(date, now: now, calendar: calendar) }
    public static func hover(_ row: PlanRow, now: Date, next: Date?, multi: Bool) -> String {
        let suffix = multi ? " Click for the other accounts." : ""
        let read = row.readAt.map { clockText($0, now: now) } ?? clockText(now, now: now)
        let nextText = next.map { clockText($0, now: now) } ?? "soon"
        switch row.status {
        case .firstRead: return "Reading Claude usage for the first time since Conn opened."
        case .nothingReadable(let reason): return "No Claude account could be read (the read failed as a whole): \(reason). Conn tries again at \(nextText)."
        case .noReading(let value): return "\(row.label): no reading. \(value.reason) The other accounts still show."
        case .dropped(let last, _): return "\(row.label): no reading. The last good one is from \(last.map { clockText($0, now: now) } ?? read) and was dropped after 30 minutes. Trying again at \(nextText)."
        case .old(let minutes, let reason): return "\(row.label): showing the \(read) reading, \(minutes) min old. The read failed: \(reason). Trying again at \(nextText)." + suffix
        case .limit(let kind, let back): return "\(row.label): the \(kind == .fiveHour ? "5-hour" : "week") limit is hit. It is back \(back.map { resetText($0, now: now) } ?? "after its next reset"). Read \(read)."
        case .current:
            let five = row.five, week = row.week
            let readTiming = row.reading ? "Read \(read) (reading again now)." : "Read \(read), next read about \(nextText)."
            return "\(row.label). 5-hour window: \(five?.percent.map(String.init) ?? "-")% used, resets \(five?.resetsAt.map { resetText($0, now: now) } ?? "unknown")\(pace(five, now: now)). Week: \(week?.percent.map(String.init) ?? "-")% used, resets \(week?.resetsAt.map { resetText($0, now: now) } ?? "unknown")\(pace(week, now: now)). \(readTiming)" + suffix
        }
    }
    public static func secondLine(_ row: PlanRow, now: Date) -> String {
        switch row.status {
        case .firstRead: return "Reading…"
        case .nothingReadable(let why): return why
        case .noReading(let value): return value.reason
        case .old(let minutes, _): return "Last good reading \(row.readAt.map { clockText($0, now: now) } ?? "unknown") (\(minutes) min ago)"
        case .dropped(let last, _): return "No reading since \(last.map { clockText($0, now: now) } ?? "unknown")"
        case .limit(let kind, let back): return "\(kind == .fiveHour ? "5-hour" : "Week") limit hit. Back \(back.map { resetText($0, now: now) } ?? "unknown")"
        case .current:
            for (kind, number) in [(PlanWindowKind.fiveHour, row.five), (.week, row.week)] {
                if let out = number?.runsOutAt { return "\(kind == .fiveHour ? "5h" : "week") runs out in \(duration(out.timeIntervalSince(now))) at this rate, before it resets" }
            }
            let five = row.five?.resetsAt.map { "5h resets in \(duration($0.timeIntervalSince(now)))" } ?? "5h reset unknown"
            let week = row.week?.resetsAt.map { "week \(resetText($0, now: now))" } ?? "week reset unknown"
            return five + " · " + week
        }
    }
    private static func pace(_ number: PlanRow.Number?, now: Date) -> String {
        guard let number else { return "" }
        if number.ahead, let out = number.runsOutAt { return ", ahead of pace (at this rate it runs out \(clockText(out, now: now)))" }
        switch number.pace {
        case .ahead: return ", ahead of pace"
        case .onPace: return ", on pace"
        case .behind: return ", under pace"
        case .unknown: return ""
        }
    }
    private static func duration(_ value: TimeInterval) -> String {
        let minutes = max(0, Int(value / 60)); let hours = minutes / 60; let rest = minutes % 60
        return hours > 0 ? "\(hours)h \(rest)m" : "\(rest)m"
    }
}
