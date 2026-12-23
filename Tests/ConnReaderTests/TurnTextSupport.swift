import Foundation

extension String {
    /// A built turn's text as its words read (slice Q3): the spaces that set a button apart and a button's no-break spaces are each one ordinary space, as a copy makes them.
    var spaced: String {
        replacingOccurrences(of: "[\u{2002}\u{2003}\u{2009}]+", with: " ", options: .regularExpression).replacingOccurrences(of: "\u{00A0}", with: " ")
    }
}
