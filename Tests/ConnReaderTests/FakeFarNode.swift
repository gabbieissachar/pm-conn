// The far half of the stand-in reader: what a `POST send` or `upload` that names a `machine` answers, as the reader, the far machine's send ledger
// and its checks do (`api.js` `sendToMachine`, `sendPrompt`, `checkPhotos`, `sendledger.js`). The answers are the ones whole nodes of the real
// server gave. A test chooses the fate of the next try; what was typed into the far pane is recorded. It keeps the ledger and the photo ids in
// memory and writes no file. `FakeReaderServer` holds one under its lock.
import Foundation

struct FakeFarNode {
    /// What happens to a try that gets past the checks and the ledger.
    enum Fate: Equatable {
        case delivered
        /// Typed, and the far log never took it: the ledger cannot call it sent.
        case notDelivered
        /// A check refused it before the pane was touched: the id is freed.
        case refused(status: Int, code: String, message: String)
        /// The link is down: the request never reaches the far node.
        case machineDown
        /// Typed, and the link broke before the answer came back.
        case cutAfterTyping
        /// The far Herdr did not answer in time: nothing says whether it was typed.
        case herdrSilent
        /// Typed, and this Mac's reader drops the app's connection with no answer.
        case dropped
    }

    struct Typed: Equatable {
        var machine: String
        var session: String
        var text: String
        var images: [String]
    }

    /// The label of the far pane, and when the far node typed (seconds): 14:02 UTC.
    static let pane = "alpha"
    static let typedAt: Double = 1_796_997_720
    /// The one session every machine lists.
    static let session = "aaaaaaaa-0000-4000-8000-000000000001"

    var fates: [Fate] = []
    private(set) var typed: [Typed] = []
    private var ledger: [String: (fingerprint: String, sent: Bool)] = [:]
    /// The photo ids saved on each machine.
    private var photos: [String: Set<String>] = [:]
    private var saved = 0

    /// The answer to an `upload` body that names a machine: the photo is saved there, under an id only that machine knows.
    mutating func upload(_ body: [String: Any]) -> (status: Int?, body: [String: Any]) {
        guard Set(body.keys).isSubset(of: ["name", "data", "machine"]), let machine = body["machine"] as? String,
              let data = (body["data"] as? String).flatMap({ Data(base64Encoded: $0) }) else { return Self.error(400, "error", "Unknown field.") }
        saved += 1
        let hex = String(saved, radix: 16)
        let id = String(repeating: "0", count: 32 - hex.count) + hex + ".png"
        photos[machine, default: []].insert(id)
        return (200, ["status": "ok", "id": id, "bytes": data.count, "type": "image/png", "machine": machine])
    }

    /// The machine's photo folder was emptied.
    mutating func losePhotos(_ machine: String) { photos[machine] = nil }

    private static func error(_ status: Int, _ code: String, _ message: String) -> (status: Int, body: [String: Any]) {
        (status, ["status": "error", "code": code, "message": message])
    }

    /// The answer to a `send` body that names a machine; a nil status is a connection closed with no answer.
    mutating func answer(_ body: [String: Any]) -> (status: Int?, body: [String: Any]) {
        guard Set(body.keys).isSubset(of: ["session_id", "text", "images", "machine", "send_id"]) else { return Self.error(400, "error", "Unknown field.") }
        guard let machine = body["machine"] as? String, let id = body["send_id"] as? String,
              id.range(of: "^[0-9A-Za-z_-]{16,64}\\z", options: .regularExpression) != nil else {
            return Self.error(400, "bad_send_id", "A message for another machine needs a send id.")
        }
        guard let session = body["session_id"] as? String,
              session.range(of: "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\\z", options: .regularExpression) != nil else {
            return Self.error(400, "error", "Invalid session id.")
        }
        guard session == Self.session else { return Self.error(409, "not_listed", "That session is not on the reading list of \(machine).") }
        let text = body["text"] as? String ?? "", images = body["images"] as? [String] ?? []
        let fate = fates.isEmpty ? .delivered : fates.removeFirst()
        if fate == .machineDown { return Self.error(503, "peer_down", "\(machine) is not reachable, so nothing was sent. Nothing is queued for a machine that is down.") }

        let fingerprint = [session, text, images.joined(separator: ",")].joined(separator: "\n")
        var success: [String: Any] = ["status": "idle", "label": Self.pane, "herdr": "work", "machine": machine]
        // With photos, the answer carries the text as the far node typed it: the words and each photo's path.
        if !images.isEmpty {
            let paths = images.map { "Attached image: /far/uploads/\($0)" }.joined(separator: "\n")
            success["text"] = [text, paths].filter { !$0.isEmpty }.joined(separator: "\n\n")
        }
        if let had = ledger[id] {
            if had.fingerprint != fingerprint { return Self.error(409, "send_id_reused", "That send id was used for another message, so nothing was sent.") }
            guard had.sent else {
                return Self.error(409, "maybe_sent", "A message with this id was being typed at 14:02 UTC and it is not known whether it reached the pane, so nothing was typed again. Look at the pane; send it again only if it is not there.")
            }
            success["already"] = true; success["at"] = Self.typedAt
            success["delivery"] = ["state": "delivered"]
            return (200, success)
        }
        // The far node's own checks, before the pane: a photo id it did not give, one it no longer has, and words that are not there.
        for image in images {
            guard image.range(of: "^[0-9a-f]{32}\\.(png|jpg|gif|webp)\\z", options: .regularExpression) != nil else { return Self.error(400, "error", "Invalid photo id.") }
            guard photos[machine]?.contains(image) == true else {
                return Self.error(409, "image_gone", "A photo is no longer on the laptop, so nothing was sent. Add it again.")
            }
        }
        if images.isEmpty && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return Self.error(400, "error", "Write a message first.") }
        if case .refused(let status, let code, let words) = fate { return Self.error(status, code, words) }
        if fate == .herdrSilent {
            ledger[id] = (fingerprint, false)
            return Self.error(502, "herdr_failed", "Herdr did not answer in time; check the pane before sending again.")
        }
        typed.append(Typed(machine: machine, session: session, text: text, images: images))
        ledger[id] = (fingerprint, fate != .notDelivered)
        if fate == .cutAfterTyping { return Self.error(504, "peer_unconfirmed", "Not confirmed: \(machine) did not answer. It may have been sent.") }
        if fate == .dropped { return (nil, [:]) }
        success["delivery"] = ["state": fate == .notDelivered ? "not_delivered" : "delivered"]
        return (200, success)
    }
}
