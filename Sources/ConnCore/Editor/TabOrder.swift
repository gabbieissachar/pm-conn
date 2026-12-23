// The Editor's open tabs as plain values: their order, which of them are pinned, which a close action closes and which tab is selected afterwards (README "Editor tabs").
// Kept apart from the window so unit tests cover every rule without one.
//
// The rules (the owner, 2026-11-26), in the way editors usually have them:
//   - pinned tabs are always the first ones, in one block at the left; pinning a tab moves it to the end of that block, unpinning moves it to the front of the others;
//   - Close All, Close All to the Left and Close All to the Right close every tab on that side of the tab acted on except the pinned ones, which stay;
//   - a tab moves one place at a time and only among the tabs of its own kind: a pinned tab never passes an unpinned one, nor the other way round;
//   - when the selected tab is closed, the selection goes to the tab acted on if it stays, otherwise to the nearest one that stays.
import Foundation

/// Which side of the tab acted on a close action reaches.
public enum TabCloseScope: Equatable, Sendable {
    case all, toTheLeft, toTheRight
}

public enum TabStep: Int, Sendable {
    case left = -1, right = 1
}

public struct TabOrder<ID: Hashable & Sendable>: Equatable, Sendable {
    /// The tabs from left to right: the pinned ones first.
    public private(set) var ids: [ID]
    /// The pinned tabs; always the first `pinned.count` of `ids`.
    public private(set) var pinned: Set<ID>

    /// `ids` as they are, with the pinned ones brought to the front in their own order (a pin for a tab that is not there is dropped), so a remembered order that does not follow the rule still does.
    public init(ids: [ID], pinned: Set<ID> = []) {
        var seen = Set<ID>()
        let unique = ids.filter { seen.insert($0).inserted }
        let pins = pinned.intersection(seen)
        self.ids = unique.filter { pins.contains($0) } + unique.filter { !pins.contains($0) }
        self.pinned = pins
    }

    public func isPinned(_ id: ID) -> Bool { pinned.contains(id) }
    public var hasPinned: Bool { !pinned.isEmpty }
    public var hasUnpinned: Bool { pinned.count < ids.count }

    // MARK: Pin

    /// Moves the tab to the end of the pinned block. Nothing happens to a tab that is pinned already or not there.
    public mutating func pin(_ id: ID) {
        guard ids.contains(id), !pinned.contains(id) else { return }
        ids.removeAll { $0 == id }
        ids.insert(id, at: pinned.count)
        pinned.insert(id)
    }

    /// Moves the tab to the front of the unpinned ones, right after the pinned block.
    public mutating func unpin(_ id: ID) {
        guard pinned.contains(id) else { return }
        pinned.remove(id)
        ids.removeAll { $0 == id }
        ids.insert(id, at: pinned.count)
    }

    // MARK: Move

    /// The places a tab may be in: the pinned block for a pinned tab, the rest for any other.
    private func group(of id: ID) -> Range<Int>? {
        guard ids.contains(id) else { return nil }
        return pinned.contains(id) ? 0..<pinned.count : pinned.count..<ids.count
    }

    /// Whether the tab has a place beside it, on that side, among the tabs of its own kind.
    public func canMove(_ id: ID, _ step: TabStep) -> Bool {
        guard let i = ids.firstIndex(of: id), let g = group(of: id) else { return false }
        return g.contains(i + step.rawValue)
    }

    /// Swaps the tab with its neighbour on that side. False, and nothing moved, when it cannot.
    @discardableResult
    public mutating func move(_ id: ID, _ step: TabStep) -> Bool {
        guard canMove(id, step), let i = ids.firstIndex(of: id) else { return false }
        ids.swapAt(i, i + step.rawValue)
        return true
    }

    // MARK: Close

    /// The tabs a close action closes, from left to right: those on that side of `id` (all of them for `.all`), never a pinned one.
    public func closing(_ scope: TabCloseScope, around id: ID) -> [ID] {
        guard let i = ids.firstIndex(of: id) else { return [] }
        let side: ArraySlice<ID>
        switch scope {
        case .all: side = ids[...]
        case .toTheLeft: side = ids[..<i]
        case .toTheRight: side = ids[(i + 1)...]
        }
        return side.filter { !pinned.contains($0) }
    }

    /// Takes tabs out of the order (and their pins with them).
    public mutating func remove(_ closed: [ID]) {
        let gone = Set(closed)
        ids.removeAll { gone.contains($0) }
        pinned.subtract(gone)
    }

    /// The tab to select once `closed` are gone, judged on the order as it is now (before they are removed): the selected tab if it stays; otherwise `acted` (the tab the person pointed at) if it
    /// stays; otherwise the one that stays nearest to where the selected tab was, the left one when two are as near; nil when none stays.
    public func selection(afterClosing closed: [ID], selected: ID?, acted: ID?) -> ID? {
        let gone = Set(closed)
        if let s = selected, ids.contains(s), !gone.contains(s) { return s }
        if let a = acted, ids.contains(a), !gone.contains(a) { return a }
        let origin = selected.flatMap { ids.firstIndex(of: $0) } ?? acted.flatMap { ids.firstIndex(of: $0) } ?? ids.count
        let staying = ids.indices.filter { !gone.contains(ids[$0]) }
        let nearest = staying.min { a, b in
            let da = abs(a - origin), db = abs(b - origin)
            return da != db ? da < db : a < b
        }
        return nearest.map { ids[$0] }
    }
}
