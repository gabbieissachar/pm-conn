// The languages the mic can listen in (Y3: an EN/VI switch, English by default). One value per press; Vietnamese uses DictationTranscriber's vi-VN.
import Foundation

public enum DictationLanguage: String, CaseIterable, Sendable, Equatable {
    case english = "en"
    case vietnamese = "vi"

    /// What every launch starts with.
    public static let `default`: DictationLanguage = .english

    public var localeIdentifier: String { self == .english ? "en-US" : "vi-VN" }
    public var locale: Locale { Locale(identifier: localeIdentifier) }
    /// The two letters on the switch.
    public var label: String { self == .english ? "EN" : "VI" }
    public var name: String { self == .english ? "English" : "Vietnamese" }
    /// The other one: what a click on the switch chooses.
    public var other: DictationLanguage { self == .english ? .vietnamese : .english }
}
