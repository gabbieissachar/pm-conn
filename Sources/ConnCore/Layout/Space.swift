// Conn's spacing scale: the gaps and margins of the SwiftUI chrome come from this short list (README "The 4 pt spacing grid").
// A literal is on the grid when it is 0, 1 or 2 (hairlines and optical nudges) or a multiple of 4; `tools/grid-lint.sh` reports the rest.
import Foundation

public enum Space {
    public static let xs: CGFloat = 4
    public static let sm: CGFloat = 8
    public static let md: CGFloat = 12
    public static let lg: CGFloat = 16
    public static let xl: CGFloat = 20
    public static let xxl: CGFloat = 24
    public static let xxxl: CGFloat = 32

    /// The scale, smallest first.
    public static let scale: [CGFloat] = [xs, sm, md, lg, xl, xxl, xxxl]

    /// The lint's rule: 0, 1, 2, or a whole multiple of 4.
    public static func isOnGrid(_ v: Double) -> Bool {
        v == 0 || v == 1 || v == 2 || (v == v.rounded() && v.truncatingRemainder(dividingBy: 4) == 0)
    }

    /// The closest value on the grid, as the lint suggests it: a tie goes down from 4 up (6 to 4, 10 to 8, 14 to 12) and up below 4 (3 to 4, 1.5 to 2).
    public static func nearest(_ v: Double) -> Double {
        if v < 4 {
            var best = 0.0, bestDistance = Double.infinity
            for c in [0.0, 1, 2, 4] {
                let d = abs(v - c)
                if d < bestDistance || (d == bestDistance && c > best) { bestDistance = d; best = c }
            }
            return best
        }
        let lo = (v / 4).rounded(.down) * 4
        let hi = lo + 4
        return v - lo <= hi - v ? lo : hi
    }
}
