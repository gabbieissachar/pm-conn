import Foundation

/// The time of day as the activity sheet shows it.
enum ClockText {
    static func time(_ d: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "HH:mm"; return f.string(from: d)
    }
}
