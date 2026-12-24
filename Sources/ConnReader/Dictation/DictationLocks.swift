// Which conversations a bar is dictating into (slice D3, README "Dictation in the reader's message box"). A conversation has one box (slice D2b-limits), so a press in one bar
// locks every bar on that conversation: none takes typing, sends, adds or points while the words arrive, so nothing is written over, lost or sent twice. Held by the
// `SendHold` the bars of a launch share. Foundation only.
import Foundation

@MainActor final class DictationLocks {
    private struct Lock { weak var owner: AnyObject?; var ids: Set<String> }
    private var locks: [Lock] = []

    /// `owner` is dictating into the conversation known by `ids`; nil: it has finished. True when that changed anything.
    func set(_ ids: [String]?, by owner: AnyObject) -> Bool {
        let old = locks.first { $0.owner === owner }?.ids
        let new = ids.flatMap { $0.isEmpty ? nil : Set($0) }
        if old == new { return false }
        locks.removeAll { $0.owner == nil || $0.owner === owner }
        if let new { locks.append(Lock(owner: owner, ids: new)) }
        return true
    }

    /// A press is on in the conversation known by any of `ids`, from any bar but `asker`.
    func locked(_ ids: [String], besides asker: AnyObject? = nil) -> Bool {
        locks.contains { $0.owner != nil && $0.owner !== asker && !$0.ids.isDisjoint(with: ids) }
    }
}
