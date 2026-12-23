// The remembered sending choice, one per machine (multi-machine slice H3c; README "Safety model").
//
// Sending is off until the person turns it on through the dialog that names the machine. Conn remembers that "on" per machine and across launches, bound to what the machine was when it was
// given, so a name or an id that comes to mean something else never inherits it:
//
//   - A Herdr session of this Mac: this Mac's hardware id, the machine id and the session's socket path.
//   - A machine reached over ssh: this Mac's hardware id, the machine id, the ssh alias, the far session, the far socket when the launch names one, and where ssh says the alias goes (`ssh -G`:
//     user, host, port, jump, proxy command, host key alias). Never the tunnel's own session name, which is new at every launch.
//
// Everything that cannot be read or is not understood means off: no hardware id, no answer from `ssh -G`, a saved value of the wrong shape, a saved identity that differs in any part.
// Turning sending off forgets the machine's record. The rules are pure; the app supplies the facts and the store.
import Foundation

/// This Mac's hardware id. A preferences file copied to another Mac carries the saved choices with it, and they must not apply there.
public enum HostIdentity {
    public static func current() -> String? {
        var bytes = [UInt8](repeating: 0, count: 16)
        var wait = timespec(tv_sec: 1, tv_nsec: 0)
        guard gethostuuid(&bytes, &wait) == 0, bytes.contains(where: { $0 != 0 }) else { return nil }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}

/// Where ssh says an alias goes, as `ssh -G` prints it (it reads the person's ssh config and connects to nothing).
public struct RemoteDestination: Equatable, Sendable {
    public var user: String
    public var host: String
    public var port: String
    public var proxyJump: String
    public var proxyCommand: String
    public var hostKeyAlias: String

    public init(user: String, host: String, port: String, proxyJump: String = "", proxyCommand: String = "", hostKeyAlias: String = "") {
        self.user = user; self.host = host; self.port = port
        self.proxyJump = proxyJump; self.proxyCommand = proxyCommand; self.hostKeyAlias = hostKeyAlias
    }

    /// nil when the answer names no user, host or port: an answer that cannot be understood is no answer.
    public static func parse(configDump data: Data) -> RemoteDestination? {
        var values: [String: String] = [:]
        for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            guard parts.count == 2, values[parts[0].lowercased()] == nil else { continue }
            values[parts[0].lowercased()] = parts[1].trimmingCharacters(in: .whitespaces)
        }
        guard let user = values["user"], let host = values["hostname"], let port = values["port"], !user.isEmpty, !host.isEmpty, !port.isEmpty else { return nil }
        return RemoteDestination(user: user, host: host, port: port, proxyJump: values["proxyjump"] ?? "", proxyCommand: values["proxycommand"] ?? "", hostKeyAlias: values["hostkeyalias"] ?? "")
    }
}

/// What a remembered "on" was given for, as one string. nil: the machine cannot be told apart, so nothing is remembered and nothing is restored.
public enum SendingIdentity {
    public static func local(host: String?, machine: MachineID, socketPath: String) -> String? {
        guard let host = host, !host.isEmpty, !socketPath.isEmpty else { return nil }
        return encode(["1", "local", host, machine.rawValue, (socketPath as NSString).standardizingPath])
    }

    public static func remote(host: String?, machine: MachineID, spec: RemoteMachineSpec, destination: RemoteDestination?) -> String? {
        guard let host = host, !host.isEmpty, let d = destination, spec.problem == nil else { return nil }
        return encode(["1", "remote", host, machine.rawValue, spec.alias, spec.farSession, spec.farSocket ?? "", d.user, d.host, d.port, d.proxyJump, d.proxyCommand, d.hostKeyAlias])
    }

    /// A JSON array, so no part can run into the next one.
    private static func encode(_ parts: [String]) -> String? {
        (try? JSONSerialization.data(withJSONObject: parts)).map { String(decoding: $0, as: UTF8.self) }
    }
}

/// The saved choices: a dictionary of machine id to the identity sending was turned on for. A machine that is not in it is off.
public enum SendingMemory {
    /// The preferences key.
    public static let defaultsKey = "conn.herdr.sending"
    /// A launch on stand-ins keeps its own, so a check never turns sending on for a real machine and never forgets a real choice.
    public static let standInKey = "conn.herdr.sending.standin"

    /// What was saved. A value of the wrong shape, a key that is no machine id and an entry that is not text are ignored.
    public static func load(from defaults: UserDefaults, key: String = defaultsKey) -> [String: String] {
        var out: [String: String] = [:]
        for (k, v) in defaults.dictionary(forKey: key) ?? [:] {
            if MachineID.valid(k), let s = v as? String, !s.isEmpty { out[k] = s }
        }
        return out
    }

    /// Whether sending was turned on for exactly this machine. False for an unknown identity.
    public static func isOn(_ machine: MachineID, identity: String?, in defaults: UserDefaults, key: String = defaultsKey) -> Bool {
        guard let identity = identity, !identity.isEmpty else { return false }
        return load(from: defaults, key: key)[machine.rawValue] == identity
    }

    /// Remember "on" for one machine. With no identity the machine's record goes: an older one must not stand for a choice made now.
    public static func remember(_ identity: String?, for machine: MachineID, in defaults: UserDefaults, key: String = defaultsKey) {
        var all = load(from: defaults, key: key)
        if let identity = identity, !identity.isEmpty { all[machine.rawValue] = identity } else { all.removeValue(forKey: machine.rawValue) }
        if all.isEmpty { defaults.removeObject(forKey: key) } else { defaults.set(all, forKey: key) }
    }

    public static func forget(_ machine: MachineID, in defaults: UserDefaults, key: String = defaultsKey) { remember(nil, for: machine, in: defaults, key: key) }
}
