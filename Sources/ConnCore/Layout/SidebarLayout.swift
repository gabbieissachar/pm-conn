// The SPACES list in the sidebar shows whole rows or none: a list that is cut through a row shows half a line of text at its edge. Every row has one height
// (`spaceRowHeight`, a multiple of 4), so how many rows fit a budget is plain arithmetic, and the list is exactly that tall.
import Foundation

public enum SidebarLayout {
    /// One space's row: its name, its tab count and the row's own padding.
    public static let spaceRowHeight = 40.0
    /// The gap the list puts between two rows.
    public static let rowSpacing = 1.0
    /// What the list may take: the SPACES section is at most 236 points tall, and its header (25) and the 4 points under the list take 29 of them.
    /// That holds 5 rows (5 of 40 and 4 gaps of 1 are 204 points).
    public static let spacesListBudget = 207.0

    public struct Fit: Equatable, Sendable {
        /// The height of the list: exactly the rows that are shown, no part of the next one.
        public let height: Double
        /// How many rows are shown at rest.
        public let rows: Int
        public init(height: Double, rows: Int) { self.height = height; self.rows = rows }
    }

    /// How tall a list of `count` equal rows is inside `budget` points without showing part of a row. Every row fits whole or not at all; at least one row is
    /// shown when there is one, however small the budget. With more rows than fit, the list scrolls and snaps to whole rows.
    public static func wholeRows(count: Int, rowHeight: Double, spacing: Double, budget: Double) -> Fit {
        guard count > 0, rowHeight > 0 else { return Fit(height: 0, rows: 0) }
        let pitch = rowHeight + spacing
        let fit = max(1, Int(((budget + spacing) / pitch).rounded(.down)))
        let shown = min(count, fit)
        return Fit(height: Double(shown) * pitch - spacing, rows: shown)
    }

    /// The SPACES list for `count` spaces.
    public static func spacesList(count: Int) -> Fit {
        wholeRows(count: count, rowHeight: spaceRowHeight, spacing: rowSpacing, budget: spacesListBudget)
    }

    /// The grouped SPACES list (two or more machines): a machine's header is as tall as a space's row, so the list is whole rows at every scroll position. A folded machine is its header only.
    public static func groupedSpacesList(groups: [(rows: Int, folded: Bool)]) -> Fit {
        spacesList(count: groups.reduce(0) { $0 + 1 + ($1.folded ? 0 : $1.rows) })
    }
}
