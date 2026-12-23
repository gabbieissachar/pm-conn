// The names of machines and of agents on them (multi-machine slice H2).
//
// Herdr's workspace, tab and pane ids repeat across sessions and machines: two sessions can both hold `w1:p1`. An agent is
// therefore named by the machine it runs on and its Herdr pane id, never by the pane id alone.
import Foundation

/// A machine's id: the rule the reader node uses (`^[a-z][a-z0-9-]{0,15}$`). Never taken from a host name.
public struct MachineID: Hashable, Codable, Sendable, CustomStringConvertible {
    public let rawValue: String

    /// nil when `raw` does not follow the rule.
    public init?(_ raw: String) {
        guard Self.valid(raw) else { return nil }
        rawValue = raw
    }

    private init(unchecked raw: String) { rawValue = raw }

    public static func valid(_ s: String) -> Bool { s.range(of: "^[a-z][a-z0-9-]{0,15}$", options: .regularExpression) != nil }

    /// The id this Mac uses when no machine file names another.
    public static let fallback = MachineID(unchecked: "mac")

    /// This Mac's id. Set once at launch from `~/.config/fleet/machine.json` (`MachineID.configure(machineFile:)`); `mac` until then and when the file is absent or unusable.
    public static var local: MachineID { localLock.withLock { localValue } }
    private static let localLock = NSLock()
    nonisolated(unsafe) private static var localValue = MachineID.fallback

    /// Read this Mac's id from the machine file's bytes (nil when there is no file). A file that is not JSON, has no `id`, or names an id that breaks the rule gives `mac`.
    public static func parse(machineFile data: Data?) -> MachineID {
        guard let data = data, let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = root["id"] as? String, let id = MachineID(raw) else { return .fallback }
        return id
    }

    /// Set the local id from the machine file's bytes. The app calls it once at launch; a test that needs another local id calls it and puts `mac` back.
    public static func configure(machineFile data: Data?) { let id = parse(machineFile: data); localLock.withLock { localValue = id } }

    public var description: String { rawValue }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        guard let id = MachineID(raw) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "not a machine id: \(raw)"))
        }
        self = id
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
}

/// One agent: the machine it runs on and its Herdr pane id (unique only inside one Herdr session).
public struct AgentRef: Hashable, Codable, Sendable, CustomStringConvertible {
    public let machine: MachineID
    public let pane: String

    public init(machine: MachineID, pane: String) { self.machine = machine; self.pane = pane }

    /// A pane of this Mac.
    public static func local(_ pane: String) -> AgentRef { AgentRef(machine: .local, pane: pane) }

    public var description: String { "\(machine)/\(pane)" }
}
