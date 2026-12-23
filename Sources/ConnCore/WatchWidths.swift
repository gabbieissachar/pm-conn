// How wide each Watch column is: equal until the person drags the border between two columns, then the width each column of that column count was left with.
//
// The rules (the owner, 2026-11-25), kept here as plain values so unit tests cover them without a window:
//   - a border between two columns moves the room between those two columns only; the others and the total stay as they were;
//   - no column is narrower than `minimum` (Watch's own minimum column width), so none collapses; a window too narrow for that already scrolls sideways, and then there is nothing to move;
//   - the widths are kept as shares of the row (not points), per column count, so a window that is wider or narrower keeps the proportions the person chose, and going from 3 columns
//     to 2 and back finds the 3 columns as they were; a count never resized is equal columns;
//   - a double click on a border puts the current count back to equal columns, and so do the Watch bar's even-widths button and Layout > Even Column Widths (the owner, 2026-11-27);
//     the button is off while the columns already are equal (`isUneven`);
//   - a column that is on its own (the target button, or every other column hidden one by one) is drawn twice as wide as each of the others, and they share the rest equally
//     (`alone`; the owner, 2026-11-27): three columns are half the
//     row and a quarter each, two are two thirds and a third, four are 40% and 20% each, and no column is under the minimum. It is worked out from the state each time and never written
//     down or kept as the person's widths, so showing the other columns again gives the widths the person chose back, exactly, and so does a relaunch;
//   - what is written to Conn's settings is a few numbers per count, nothing else, and anything that does not read as a set of shares (a hand-edited file) is dropped, which is equal columns.
import Foundation

public struct WatchWidths: Equatable, Sendable {
    /// The share of the row each column of a count has, left to right, by column count (2 to 4: one column has no border). Absent means equal columns.
    public private(set) var shares: [Int: [Double]] = [:]

    public init() {}

    /// The counts that have a border to drag.
    public static let resizableCounts = 2...4

    /// The widths in points of `count` columns that share `available` points (the row without its borders). With no room for `minimum` points each, every column is `minimum` and the row scrolls.
    public func widths(count: Int, available: Double, minimum: Double) -> [Double] {
        guard count >= 1 else { return [] }
        guard available > Double(count) * minimum else { return Array(repeating: minimum, count: count) }
        guard let s = shares[count], s.count == count else { return Array(repeating: available / Double(count), count: count) }
        var w = s.map { $0 * available }
        // Columns that fall under the minimum take the minimum, and the others give up the difference in proportion to what they have, which can put another under it: repeat until none is.
        var fixed = Set<Int>()
        while true {
            let under = w.indices.filter { !fixed.contains($0) && w[$0] < minimum }
            if under.isEmpty { break }
            for i in under { w[i] = minimum; fixed.insert(i) }
            let free = w.indices.filter { !fixed.contains($0) }
            guard !free.isEmpty else { break }
            let target = available - minimum * Double(fixed.count)
            let have = free.reduce(0.0) { $0 + w[$1] }
            for i in free { w[i] = have > 0 ? w[i] * target / have : target / Double(free.count) }
        }
        return w
    }

    /// The widths in points of `count` columns that share `available` points when column `index` is on its own: that column is twice as wide as each of the others and the others share
    /// the rest equally, which is `available / (count + 1)` for each of them. Where that would put them under `minimum` they take the minimum and the column on its own takes what is
    /// left. With no room for `minimum` in every column each is the minimum and the row scrolls, as for `widths`. Not a function of anything the person dragged.
    public static func alone(count: Int, index: Int, available: Double, minimum: Double) -> [Double] {
        guard count >= 1 else { return [] }
        guard count >= 2, (0..<count).contains(index) else { return Array(repeating: available / Double(count), count: count) }
        guard available > Double(count) * minimum else { return Array(repeating: minimum, count: count) }
        let other = max(minimum, available / Double(count + 1))
        var out = Array(repeating: other, count: count)
        out[index] = available - other * Double(count - 1)
        return out
    }

    /// `start` (the widths when the drag began) with the border right of column `border` moved by `delta` points: the two columns beside it share what they had, each at least `minimum`; nothing else moves.
    public static func dragged(_ start: [Double], border: Int, by delta: Double, minimum: Double) -> [Double] {
        guard start.indices.contains(border), start.indices.contains(border + 1), delta.isFinite else { return start }
        let pair = start[border] + start[border + 1]
        guard pair >= 2 * minimum else { return start }
        let left = min(pair - minimum, max(minimum, start[border] + delta))
        var out = start
        out[border] = left
        out[border + 1] = pair - left
        return out
    }

    /// Keeps `widths` (what a drag ended with) as the shares of that many columns.
    public mutating func set(_ widths: [Double]) {
        guard Self.resizableCounts.contains(widths.count), widths.allSatisfy({ $0.isFinite && $0 > 0 }) else { return }
        let total = widths.reduce(0, +)
        guard total > 0 else { return }
        shares[widths.count] = widths.map { $0 / total }
    }

    /// Equal columns again for this count.
    public mutating func reset(count: Int) { shares[count] = nil }

    /// Whether a count has widths the person chose.
    public func isCustom(count: Int) -> Bool { shares[count] != nil }

    /// A share closer than this to an equal share counts as equal: a border dragged back to where it began (a few points off, at most) leaves nothing to put right.
    private static let evenTolerance = 0.001

    /// Whether the columns of a count are not all the same width, so that putting them back to equal columns would change something. A count never resized, one with a single column
    /// and one dragged back to equal are not.
    public func isUneven(count: Int) -> Bool {
        guard count > 1, let s = shares[count], s.count == count else { return false }
        let even = 1 / Double(count)
        return s.contains { abs($0 - even) > Self.evenTolerance }
    }

    // MARK: kept in Conn's settings

    /// The least share a column may be kept with: a hand-edited file cannot make a column vanish (the minimum width is enforced on screen anyway).
    private static let leastShare = 0.02

    public func encoded() -> Data? {
        let table = Dictionary(uniqueKeysWithValues: shares.map { (String($0.key), $0.value) })
        return try? JSONEncoder().encode(table)
    }

    /// What `encoded` wrote. An entry that does not read as the shares of its count (the wrong number of values, a value that is not a number or is too small, shares far from adding up to
    /// one) is dropped, so a damaged file gives equal columns and never a surprise.
    public static func decode(_ data: Data?) -> WatchWidths {
        var out = WatchWidths()
        guard let data = data, let table = try? JSONDecoder().decode([String: [Double]].self, from: data) else { return out }
        for (key, values) in table {
            guard let count = Int(key), resizableCounts.contains(count), values.count == count, values.allSatisfy({ $0.isFinite && $0 >= leastShare }) else { continue }
            let total = values.reduce(0, +)
            guard abs(total - 1) < 0.02 else { continue }
            out.shares[count] = values.map { $0 / total }
        }
        return out
    }
}
