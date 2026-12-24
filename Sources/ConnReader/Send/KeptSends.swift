// The send ids of messages for another machine that no answer has settled (a port of `machines.js` `keptSends`). An id is kept from the moment its
// message leaves until an answer ends the message's story, so the same words with the same photos carry it again after a failed try, after other
// sends and after a restart, and the far node does not type them twice. Kept in the app's storage: at most 20, for the 7 days the far ledger keeps
// an id. The app makes one of these and gives it to every bar: the photo ids of a try are held in memory, as the page holds them.
// Foundation only: macOS and iOS.
import Foundation

@MainActor public final class KeptSends {
    public static let key = "conn.reader.farsends"
    public static let maxEntries = 20
    public static let days = 7.0

    /// A photo as a kept send knows it: the same files picked again are the same message.
    public struct PhotoName: Codable, Equatable, Sendable {
        public let name: String
        public let size: Int
        public init(name: String, size: Int) { self.name = name; self.size = size }
    }

    public struct Entry: Codable, Equatable, Sendable {
        public let sendID: String
        public let session: String
        public let machine: String
        public let text: String
        public let photos: [PhotoName]
        /// A try may be in the far pane: it got no answer, or has had none yet.
        public var unanswered: Bool
        /// What its days count from, seconds since the epoch: the first try that may be in the far pane, else the last try.
        public let at: Double

        func carries(session: String, machine: String, text: String) -> Bool { self.session == session && self.machine == machine && self.text == text }
    }

    private let storage: DraftStorage
    private let now: () -> Double
    /// The list while the storage refuses to write it.
    private var held: [Entry]?
    private var imageIDs: [String: [String]] = [:]

    public init(storage: DraftStorage, now: @escaping () -> Double = { Date().timeIntervalSince1970 }) {
        self.storage = storage; self.now = now
        change { _ in }   // A message older than the far ledger keeps its id does not stay on disk.
    }

    /// The kept send of these words with these photos: a Send of them carries its id again.
    public func find(session: String, machine: String, text: String, photos: [PhotoName]) -> Entry? {
        read().first { $0.carries(session: session, machine: machine, text: text) && $0.photos == photos }
    }

    public func entry(_ sendID: String) -> Entry? { read().first { $0.sendID == sendID } }

    /// The photo ids of the last try of this id, so a Retry sends them again with no new upload: none for a message without photos, nil when it has
    /// photos and their ids are gone (they are held only while the app runs, and a machine that lost a photo ends them).
    public func images(_ sendID: String) -> [String]? {
        guard let kept = entry(sendID) else { return nil }
        return imageIDs[sendID] ?? (kept.photos.isEmpty ? [] : nil)
    }

    /// Whether these words may already be there with other photos.
    public func otherPhotos(session: String, machine: String, text: String, photos: [PhotoName]) -> Bool {
        read().contains { $0.unanswered && $0.carries(session: session, machine: machine, text: text) && $0.photos != photos }
    }

    /// One try, in the order that keeps a message from being typed twice: keep its id, send it, judge the answer by what was known before the
    /// try, then settle the id or leave it. `machine` is the machine's name, for the words.
    public func deliver(_ message: FarSend, photos: [PhotoName], retry: Bool = false, machine: String, using sender: FarReaderSending,
                        timeZone: TimeZone = .current) async -> FarVerdict {
        let id = message.sendID
        let had = entry(id)
        // A Retry whose kept send has gone sends nothing, as the page's does: an id that aged out here is as old as the far ledger keeps it, so
        // another try with it could type the message again.
        if retry && had == nil { return FarVerdict(.back(words: FarSendRules.lookFirst, retry: false), .settled) }
        let before = had?.unanswered ?? false
        // The far ledger counts its days from the try that reached it: a try made with nothing in doubt starts them again.
        let since = had.flatMap { $0.unanswered ? $0.at : nil }
        // Kept as unanswered before it leaves, as the far ledger writes `maybe` first: an app that quits now still knows the words may be there.
        imageIDs[id] = message.images
        change { list in
            list.removeAll { $0.sendID == id }
            list.append(Entry(sendID: id, session: message.session, machine: message.machine, text: message.text, photos: had?.photos ?? photos,
                              unanswered: true, at: since ?? self.now()))
        }
        let reply = await sender.send(message)
        let verdict = FarSendRules.verdict(reply, machine: machine, retry: retry, unanswered: before, now: now(), timeZone: timeZone)
        switch verdict.fate {
        case .settled: change { list in list.removeAll { $0.sendID == id } }
        case .kept: change { list in if let i = list.firstIndex(where: { $0.sendID == id }) { list[i].unanswered = before } }
        case .unanswered: break
        }
        if verdict.photosGone { imageIDs[id] = nil }
        return verdict
    }

    private func read() -> [Entry] {
        let list = held ?? storage.get(Self.key).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
        return list.filter { now() - $0.at < Self.days * 86_400 }
    }

    private func change(_ edit: (inout [Entry]) -> Void) {
        var list = read()
        edit(&list)
        list = Array(list.suffix(Self.maxEntries))
        imageIDs = imageIDs.filter { id, _ in list.contains { $0.sendID == id } }
        held = nil
        if list.isEmpty { storage.remove(Self.key); return }
        do { try storage.set(Self.key, try JSONEncoder().encode(list)) } catch { held = list }
    }
}
