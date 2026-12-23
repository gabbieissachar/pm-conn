// One machine of the merged index's `machines` block (the reader's README, "One list"): this machine and each linked one, with whether it
// answers. Decoded leniently like the rest of the index: a field that is missing or of the wrong shape is nil, an unknown status reads as
// `down`, and an element with no valid machine id is left out of the list. Foundation only: macOS and iOS.
import Foundation

public struct MachineStatus: Decodable, Equatable {
    public enum Status: String, Equatable { case up, down, needsUpdate = "needs_update" }

    public let id: String
    public let label: String
    public let tier: String?
    /// True for the machine that wrote the index.
    public let isSelf: Bool
    public let status: Status
    /// When the machine stopped answering (seconds), when it is not up.
    public let since: Double?
    /// When its list was last read, and when it last changed (seconds).
    public let asOf: Double?
    public let listedAt: Double?
    public let reason: String?
    public let sessions: Int
    public let shadowed: Int
    /// The versions of this node and of that machine (set when they differ or the machine needs an update).
    public let mine: Version?
    public let theirs: Version?
    /// How far that machine's clock is from this one's, in seconds (nil when not measured).
    public let skew: Double?
    /// Another machine, in the index served to a phone.
    public let phone: Bool
    /// What that machine's node can do (its hello's), for example `files`.
    public let caps: [String]

    public struct Version: Decodable, Equatable {
        public let api: Int?
        public let commit: String?
        public init(api: Int? = nil, commit: String? = nil) { self.api = api; self.commit = commit }
        enum CodingKeys: String, CodingKey { case api, commit }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            api = (try? c.decode(LooseInt.self, forKey: .api))?.value
            commit = try? c.decode(String.self, forKey: .commit)
        }
    }

    enum CodingKeys: String, CodingKey { case id, label, tier, self_ = "self", status, since, asOf = "as_of", listedAt = "listed_at", reason, sessions, shadowed, mine, theirs, skew, phone, caps }

    public init(id: String, label: String? = nil, tier: String? = nil, isSelf: Bool = false, status: Status = .up, since: Double? = nil, asOf: Double? = nil, listedAt: Double? = nil,
                reason: String? = nil, sessions: Int = 0, shadowed: Int = 0, mine: Version? = nil, theirs: Version? = nil, skew: Double? = nil,
                phone: Bool = false, caps: [String] = []) {
        self.id = id; self.label = label ?? id; self.tier = tier; self.isSelf = isSelf; self.status = status; self.since = since; self.asOf = asOf; self.listedAt = listedAt
        self.reason = reason; self.sessions = sessions; self.shadowed = shadowed; self.mine = mine; self.theirs = theirs; self.skew = skew
        self.phone = phone; self.caps = caps
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawID = try c.decode(LooseString.self, forKey: .id).value
        guard ObjectPath.validMachine(rawID) else { throw DecodingError.dataCorruptedError(forKey: .id, in: c, debugDescription: "not a machine id") }
        id = rawID
        let name = (try? c.decode(LooseString.self, forKey: .label).value) ?? ""
        label = name.isEmpty ? rawID : name
        tier = try? c.decode(String.self, forKey: .tier)
        isSelf = (try? c.decode(LooseBool.self, forKey: .self_).value) ?? false
        status = ((try? c.decode(String.self, forKey: .status)).flatMap(Status.init(rawValue:))) ?? .down
        since = (try? c.decode(LooseDouble.self, forKey: .since))?.value
        asOf = (try? c.decode(LooseDouble.self, forKey: .asOf))?.value
        listedAt = (try? c.decode(LooseDouble.self, forKey: .listedAt))?.value
        reason = try? c.decode(String.self, forKey: .reason)
        sessions = (try? c.decode(LooseInt.self, forKey: .sessions))?.value ?? 0
        shadowed = (try? c.decode(LooseInt.self, forKey: .shadowed))?.value ?? 0
        mine = try? c.decode(Version.self, forKey: .mine)
        theirs = try? c.decode(Version.self, forKey: .theirs)
        skew = (try? c.decode(LooseDouble.self, forKey: .skew))?.value
        phone = (try? c.decode(LooseBool.self, forKey: .phone).value) ?? false
        caps = (try? c.decode([String].self, forKey: .caps)) ?? []
    }
}
