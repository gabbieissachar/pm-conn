import Foundation

public enum PlanUsageDecoder {
    public static func decode(_ data: Data, homeFolder: String, now: Date) -> PlanReadOutcome {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let providers = root["providers"] as? [[String: Any]] else {
            return .failed(PlanFailure(reason: "quota-axi's answer could not be read", rateLimited: rateLimited(String(decoding: data, as: UTF8.self))))
        }
        let lanes = providers.filter { ($0["provider"] as? String) == "claude" }
        guard !lanes.isEmpty else { return .failed(PlanFailure(reason: "no Claude account was found in quota-axi's answer", rateLimited: false)) }
        let primaryFolder = URL(fileURLWithPath: homeFolder).appendingPathComponent(".claude").standardizedFileURL.path
        var seen = Set<String>()
        var accounts: [PlanAccount] = []
        for lane in lanes {
            let locator = lane["accountLocator"] as? [String: Any]
            let path = (locator?["path"] as? String).flatMap { $0.hasPrefix("/") ? $0 : nil } ?? primaryFolder
            guard seen.insert(path).inserted else { continue }
            let primary = path == primaryFolder
            let folder = URL(fileURLWithPath: path).lastPathComponent
            let windows = lane["windows"] as? [[String: Any]] ?? []
            let attempts = lane["attempts"] as? [[String: Any]] ?? []
            let hasCredentialOrAttempt = attempts.contains { ($0["credentialPresent"] as? Bool == true) || (($0["status"] as? String).map { $0 != "skipped" } ?? false) }
            if !primary && windows.isEmpty && !hasCredentialOrAttempt { continue }

            let state = lane["state"] as? [String: Any] ?? [:]
            let stale = (state["status"] as? String) == "stale" || (state["stale"] as? Bool == true)
            let readAt = date(state["refreshedAt"]) ?? now
            let values = Dictionary(windows.compactMap { item -> (String, PlanWindow)? in
                guard let id = item["id"] as? String, id == "five_hour" || id == "seven_day" else { return nil }
                let kind: PlanWindowKind = id == "five_hour" ? .fiveHour : .week
                let paceObject = item["pace"] as? [String: Any] ?? [:]
                let pace: PlanPace
                switch paceObject["status"] as? String { case "ahead": pace = .ahead; case "on_pace": pace = .onPace; case "behind": pace = .behind; default: pace = .unknown }
                let percent = (item["percentUsed"] as? NSNumber).map { ($0.doubleValue * 10).rounded(.toNearestOrAwayFromZero) / 10 }
                return (id, PlanWindow(kind: kind, percentUsed: percent, resetsAt: date(item["resetsAt"]), pace: pace, projectedExhaustedAt: date(paceObject["projectedExhaustedAt"])))
            }, uniquingKeysWith: { first, _ in first })

            let label = label(folderName: folder, primary: primary)
            if !stale && (values["five_hour"]?.percentUsed != nil || values["seven_day"]?.percentUsed != nil) {
                accounts.append(PlanAccount(id: folder, label: label, primary: primary, five: values["five_hour"], week: values["seven_day"], readAt: readAt))
            } else {
                let noReading = noReading(state: state, attempts: attempts, stale: stale, folder: folder, primary: primary, home: homeFolder, readAt: readAt)
                accounts.append(PlanAccount(id: folder, label: label, primary: primary, readAt: readAt, noReading: noReading))
            }
        }
        guard !accounts.isEmpty else { return .failed(PlanFailure(reason: "no Claude account was found in quota-axi's answer", rateLimited: false)) }
        let counts = Dictionary(grouping: accounts, by: \.label).mapValues(\.count)
        for i in accounts.indices where (counts[accounts[i].label] ?? 0) > 1 && !accounts[i].primary { accounts[i].label += " (\(accounts[i].id))" }
        return .report(PlanReport(accounts: order(accounts), receivedAt: now))
    }

    public static func label(folderName: String, primary: Bool) -> String {
        if primary { return "work" }
        let value = folderName.hasPrefix(".claude-") || folderName.hasPrefix(".claude_") ? String(folderName.dropFirst(8)) : folderName
        let clean = value.isEmpty || value.allSatisfy({ $0 == "-" }) ? "account" : value.replacingOccurrences(of: "-", with: " ")
        return String(clean.prefix(24))
    }

    public static func order(_ accounts: [PlanAccount]) -> [PlanAccount] {
        accounts.sorted { a, b in
            if a.primary != b.primary { return a.primary }
            return a.id.localizedCaseInsensitiveCompare(b.id) == .orderedAscending
        }
    }

    private static func date(_ value: Any?) -> Date? {
        guard let text = value as? String else { return nil }
        let f = ISO8601DateFormatter()
        return f.date(from: text) ?? { f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f.date(from: text) }()
    }

    private static func rateLimited(_ text: String) -> Bool { text.range(of: "rate.?limit|too many requests", options: [.regularExpression, .caseInsensitive]) != nil }

    private static func noReading(state: [String: Any], attempts: [[String: Any]], stale: Bool, folder: String, primary: Bool, home: String, readAt: Date?) -> PlanNoReading {
        let words = ([state["reason"], state["error"]] + attempts.map { $0["error"] }).compactMap { $0 as? String }
        let joined = words.joined(separator: " ")
        let code: PlanNoReading.Code
        if joined.contains("keychain_access_required") || joined.contains("keychain_prompt_required") { code = .needsApproval }
        else if state["authStatus"] as? String == "expired_refreshable" || words.contains(where: { $0.range(of: "expired", options: .caseInsensitive) != nil }) { code = .expired }
        else if !stale && state["status"] as? String == "auth_required" { code = .needsSignIn }
        else if state["status"] as? String == "rate_limited" || joined.range(of: "rate.?limit|too many requests", options: [.regularExpression, .caseInsensitive]) != nil { code = .rateLimited }
        else { code = .unavailable }
        let hintPath = URL(fileURLWithPath: home).appendingPathComponent(folder).path
        let hasHint = !primary && hintPath.hasPrefix(home + "/") && folder.range(of: "^[A-Za-z0-9._-]{1,60}$", options: .regularExpression) != nil
        let hint = hasHint ? "CLAUDE_CONFIG_DIR=\"$HOME/\(folder)\" " : ""
        let reason: String
        switch code {
        case .needsApproval:
            reason = hasHint ? "Needs a one-time Keychain approval: run \(hint)quota-axi --provider claude --allow-keychain-prompt in a terminal and choose Always Allow. Conn never asks for it." : "Needs a one-time Keychain approval: run quota-axi --provider claude --allow-keychain-prompt in a terminal with CLAUDE_CONFIG_DIR set to this account's folder, and choose Always Allow. Conn never asks for it."
        case .expired: reason = "Its saved Claude sign-in has expired, and Conn never renews one. Open Claude with this account once (\(primary ? "claude" : hint + "claude")) so it renews. Conn then reads it again."
        case .needsSignIn: reason = "Needs a Claude sign-in: open Claude with this account once and sign in. Conn then reads it again."
        case .rateLimited: reason = "Claude asked to wait before the next read (rate limited). Conn tries again in a few minutes."
        case .unavailable where stale: reason = "Claude could only return an old reading. Conn tries again at the next read."
        case .unavailable:
            let raw = (state["error"] as? String ?? "no windows reported").filter { $0.isASCII && ($0.isLetter || $0.isNumber || "_ .:-".contains($0)) }
            reason = "Could not be read (\(String(raw.prefix(60))))."
        }
        return PlanNoReading(code: code, reason: reason, lastReadAt: stale ? readAt : nil)
    }
}
