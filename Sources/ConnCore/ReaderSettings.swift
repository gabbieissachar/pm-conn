// The Reader section of Settings: the two switches (the native reader and its writes), what is running, what a relaunch gives, and the words that say so. Pure, so the rules
// have unit tests. Both settings are read at launch (`NativeReader.flag`). The native reader switch changes the saved value and the running Conn keeps what it read until it
// is relaunched; the writes switch applies at once (slice Q1: the app turns the writer on or off in the running reader and tells this section, which then shows what runs).
// The native reader is off when nothing is set; writes are on (the owner's call E13). README "The native reader".
import Foundation

/// One of the two switches.
public enum ReaderSwitch: CaseIterable, Sendable {
    case native
    case writes

    /// The saved preference's key (`NativeReader.defaultsKey`, `NativeReader.writesKey`).
    public var key: String { self == .native ? NativeReader.defaultsKey : NativeReader.writesKey }
    /// The environment variable that decides a launch before the saved value does.
    public var environmentName: String { self == .native ? "CONN_NATIVE_READER" : "CONN_NATIVE_READER_WRITES" }

    /// What the switch is when nothing sets it: the native reader is off (the web page stays the default), writes are on (E13, which reversed O1).
    public var standardValue: Bool { self == .writes }

    public var title: String { self == .native ? "Use the native reader" : "Let the native reader send and change things" }
    public var help: String {
        self == .native
            ? "Off is the web reader page, as before. On draws conversations natively, and the Watch columns follow it."
            : "Covers send, star, pin, hide, queue, permission answers and the answer sheet. On unless you turn it off, and it only matters with the native reader on. It applies at once, with no relaunch, except in a scripted launch that is not a fixture launch, which keeps writes off unless it was started with --native-reader-writes."
    }
    /// The words the state line uses for each value.
    public var onWords: String { self == .native ? "native reader" : "sending and changes allowed" }
    public var offWords: String { self == .native ? "web reader" : "sending and changes off" }

    func words(_ value: Bool) -> String { value ? onWords : offWords }
}

/// What decided the value a launch read, in the order `NativeReader.flag` asks: the launch option, the environment variable, the saved preference, else the switch's standard value.
public enum ReaderDecider: Equatable, Sendable {
    case launchOption
    case environment
    case saved
    case standard
}

/// The value a launch read for one switch, and what decided it. Taken once at launch and kept, because the app's configuration reads the saved value again each time it is asked.
public struct ReaderSwitchReading: Equatable, Sendable {
    public let value: Bool
    public let decider: ReaderDecider
    public init(value: Bool, decider: ReaderDecider) { self.value = value; self.decider = decider }

    /// The rule for both switches. First that is set wins: the launch option, the environment variable (1/true/yes/on or 0/false/no/off; anything else is not set), the saved
    /// preference; otherwise `standard` (off, unless the switch's own standard value says otherwise).
    public static func read(launch: Bool?, environment: String?, saved: Bool?, standard: Bool = false) -> ReaderSwitchReading {
        if let l = launch { return ReaderSwitchReading(value: l, decider: .launchOption) }
        switch environment?.lowercased() {
        case "1", "true", "yes", "on": return ReaderSwitchReading(value: true, decider: .environment)
        case "0", "false", "no", "off": return ReaderSwitchReading(value: false, decider: .environment)
        default: break
        }
        if let s = saved { return ReaderSwitchReading(value: s, decider: .saved) }
        return ReaderSwitchReading(value: standard, decider: .standard)
    }

    /// The same rule with the switch's own standard value.
    public static func read(_ which: ReaderSwitch, launch: Bool?, environment: String?, saved: Bool?) -> ReaderSwitchReading {
        read(launch: launch, environment: environment, saved: saved, standard: which.standardValue)
    }
}

/// One switch as Settings shows it: what runs now, what is saved, and what a relaunch would give.
public struct ReaderSwitchState: Equatable, Sendable {
    public let which: ReaderSwitch
    /// What this run read at launch.
    public let running: ReaderSwitchReading
    /// The saved preference now; nil when none is saved.
    public let saved: Bool?

    public init(which: ReaderSwitch, running: ReaderSwitchReading, saved: Bool?) { self.which = which; self.running = running; self.saved = saved }

    /// What the switch shows: the saved value, the switch's standard value when none is saved.
    public var isOn: Bool { saved ?? which.standardValue }
    /// What a relaunch gives. The relaunch is a normal launch (no launch option, no environment variable), so the saved value decides.
    public var afterRelaunch: Bool { isOn }
    /// A relaunch would change what runs.
    public var needsRelaunch: Bool { running.value != afterRelaunch }
    /// A launch option or the environment variable decides the running value, so the saved value is not what this run uses.
    public var overridden: Bool { running.decider == .launchOption || running.decider == .environment }

    /// "Running now: web reader. After relaunch: native reader." When the launch option or the environment variable decides the running value, it says so and that a normal
    /// launch uses the saved value.
    public var stateLine: String {
        var line = "Running now: \(which.words(running.value))"
        switch running.decider {
        case .launchOption: line += " (set by the launch option)"
        case .environment: line += " (set by the \(which.environmentName) environment variable)"
        case .saved, .standard: break
        }
        line += ". After relaunch: \(which.words(afterRelaunch))."
        if overridden { line += " A normal launch uses the saved value." }
        return line
    }
}

/// Both switches, and the words of the relaunch row.
public struct ReaderSettingsState: Equatable, Sendable {
    public let native: ReaderSwitchState
    public let writes: ReaderSwitchState

    public init(running: (native: ReaderSwitchReading, writes: ReaderSwitchReading), saved: (native: Bool?, writes: Bool?)) {
        native = ReaderSwitchState(which: .native, running: running.native, saved: saved.native)
        writes = ReaderSwitchState(which: .writes, running: running.writes, saved: saved.writes)
    }

    public func state(of which: ReaderSwitch) -> ReaderSwitchState { which == .native ? native : writes }
    /// Either switch would change what runs after a relaunch.
    public var needsRelaunch: Bool { native.needsRelaunch || writes.needsRelaunch }

    public static let relaunchNote = "Relaunch Conn to apply"
    public static let relaunchButton = "Relaunch Conn"
}

/// Reading and writing the saved value. Off is written as `false`, not by removing the key, so "turned off" and "never set" stay different.
public enum ReaderSwitchStorage {
    /// The saved value; nil when none is saved or the stored value is not a Bool (as `AppConfig.nativeReader` reads it).
    public static func saved(_ which: ReaderSwitch, in defaults: UserDefaults) -> Bool? {
        defaults.object(forKey: which.key) as? Bool
    }

    public static func save(_ on: Bool, for which: ReaderSwitch, in defaults: UserDefaults) {
        defaults.set(on, forKey: which.key)
    }
}
