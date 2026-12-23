// Relaunching Conn from Settings ("Relaunch Conn"). The app asks an `AppRelauncher`, so a check can fake it; the real one (`SystemRelauncher` in the app) runs the command made here.
// The new Conn starts only after this one has gone: this one's `shutdown()` (the Focus marker, the bridges, the store connections) must not run after the new one set up its own.
import Foundation

public enum RelaunchResult: Equatable, Sendable {
    /// The relauncher did what it was asked. The real one never returns this: the app has quit.
    case started
    /// The quit was cancelled (the Editor asked about unsaved changes and the answer was Cancel). Conn is still running and nothing will reopen.
    case cancelled
    /// Nothing was started, and why.
    case refused(String)
}

@MainActor
public protocol AppRelauncher: AnyObject {
    func relaunch() -> RelaunchResult
}

public enum RelaunchRefusal: Error, Equatable, Sendable {
    case scriptedLaunch
    case notAnAppBundle
    case badProcess

    public var words: String {
        switch self {
        case .scriptedLaunch: return "A test launch does not relaunch."
        case .notAnAppBundle: return "Conn is not running from an app bundle, so it cannot reopen itself."
        case .badProcess: return "Conn could not tell which process to wait for."
        }
    }
}

public enum RelaunchPlan {
    public struct Command: Equatable, Sendable {
        public let executable: String
        public let arguments: [String]
    }

    /// Waits (a tenth of a second at a time, `$4` times at most) until process `$1` has gone, then opens the bundle `$2` as a new instance with the opener `$3`. The bound is an hour: the quit can wait on a person (the Editor asks about unsaved changes
    /// one document at a time), and a cancelled quit stops the helper by itself (`SystemRelauncher`). When the bound passes first it gives up and opens nothing. The values are parameters of the script, never part of its text.
    static let script = #"n=0; while kill -0 "$1" 2>/dev/null; do n=$((n+1)); [ "$n" -gt "$4" ] && exit 1; sleep 0.1; done; exec "$3" -n "$2""#

    /// The command that reopens `bundlePath` once process `processID` has ended. A scripted launch never relaunches (it would open a normal Conn, with none of the launch's
    /// options), and only an `.app` bundle can be opened. `opener` and `maxWaitTenths` are for a test.
    public static func command(processID: Int32, bundlePath: String, scripted: Bool, opener: String = "/usr/bin/open", maxWaitTenths: Int = 36000) -> Result<Command, RelaunchRefusal> {
        if scripted { return .failure(.scriptedLaunch) }
        if processID < 2 { return .failure(.badProcess) }
        if !bundlePath.hasPrefix("/") || !bundlePath.hasSuffix(".app") { return .failure(.notAnAppBundle) }
        return .success(Command(executable: "/bin/sh", arguments: ["-c", script, "conn-relaunch", String(processID), bundlePath, opener, String(maxWaitTenths)]))
    }
}
