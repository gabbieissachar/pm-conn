// Keeps the control receipts that still say something across a relaunch (README "Stopping an agent", ROADMAP L1). A small struct over `UserDefaults` with a key, as
// `StarOrderStore` is, so a test passes its own suite. One value per Herdr session (the key and the session name), so a launch against another session never touches this one's. What is stored is `ControlLedger.Saved`: records only, never any pane text. Anything unreadable (an older shape, a damaged
// value) is ignored and the ledger starts empty.
import Foundation

public struct ControlReceiptStore {
    public let defaults: UserDefaults
    public let key: String

    private func key(for session: String) -> String { "\(key).\(session)" }

    public init(defaults: UserDefaults, key: String = "conn.controlReceipts") { self.defaults = defaults; self.key = key }

    /// The ledger of this run for one Herdr session.
    public func load(session: String, now: Date, timeout: TimeInterval? = nil) -> ControlLedger {
        guard let data = defaults.data(forKey: key(for: session)), let saved = try? JSONDecoder().decode(ControlLedger.Saved.self, from: data) else { return ControlLedger(timeout: timeout) }
        return ControlLedger.restored(saved, session: session, now: now, timeout: timeout)
    }

    public func save(_ ledger: ControlLedger, session: String) {
        let saved = ledger.saved(session: session)
        if saved.records.isEmpty { defaults.removeObject(forKey: key(for: session)); return }
        if let data = try? JSONEncoder().encode(saved) { defaults.set(data, forKey: key(for: session)) }
    }
}
