// The send ids of messages for another machine that no answer has settled (a port of `machines.js` `keptSends`). An id is kept from the moment its
// message leaves until an answer ends the message's story, so the same words with the same photos carry it again after a failed try, after other
// sends and after a restart, and the far node does not type them twice. Kept in the app's storage: at most 20, for the 7 days the far ledger keeps
// an id. The bars of a launch share one of these (`SendHold`): the photo ids of a try are held in memory, as the page holds them.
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
        /// The words left a box and no bar has had them back yet: an app that quits now holds them here and nowhere else.
        public var unreturned: Bool?
        /// The words may be in the pane and their id is done: no Send or Retry carries it again. Kept only until a bar has them back in a box or
        /// the person dismisses them.
        public var finished: Bool?
        /// The answer sheet whose answers these are, with those answers; nil for a message of the bar. A sheet finds its try by this, however the
        /// line's opening reads by then.
        public var sheet: String?

        func carries(session: String, machine: String, text: String) -> Bool { self.session == session && self.machine == machine && self.text == text }
    }

    private let storage: DraftStorage
    private let now: () -> Double
    /// The list while the storage refuses to write it.
    private var held: [Entry]?
    private var imageIDs: [String: [String]] = [:]
    /// The ids this launch has sent. A bar says what became of those itself; the others are left over from an earlier launch.
    private var sent: Set<String> = []

    public init(storage: DraftStorage, now: @escaping () -> Double = { Date().timeIntervalSince1970 }) {
        self.storage = storage; self.now = now
        change { _ in }   // A message older than the far ledger keeps its id does not stay on disk.
    }

    /// The kept send of these words with these photos: a Send of them carries its id again.
    public func find(session: String, machine: String, text: String, photos: [PhotoName]) -> Entry? {
        read().first { $0.finished != true && $0.carries(session: session, machine: machine, text: text) && $0.photos == photos }
    }

    /// The kept send of one sheet's answers that may be in the far pane, under whatever words it went: a Send of them carries its id and those words
    /// again.
    public func find(sheet: String) -> Entry? { read().first { $0.finished != true && $0.unanswered && $0.sheet == sheet } }

    public func entry(_ sendID: String) -> Entry? { read().first { $0.sendID == sendID } }

    /// The newest message for one of these sessions of that machine that an earlier launch left: one whose words no box had back, else one it sent
    /// and never heard about. The words no box had come first: they are nowhere else, and an older doubt stays kept.
    public func leftOver(sessions: [String], machine: String) -> Entry? {
        let left = read().filter { ($0.unanswered || $0.unreturned == true) && !sent.contains($0.sendID) && $0.machine == machine && sessions.contains($0.session) }
        return left.last { $0.unreturned == true } ?? left.last
    }

    /// The words of a message are about to leave the box: they are kept from now, before any upload, so a quit in between cannot lose them.
    /// Nothing is asked of the pane yet, so this makes nothing unanswered. A Retry whose kept send has gone makes none (`deliver` sends nothing).
    public func leaving(_ id: String, session: String, machine: String, text: String, photos: [PhotoName], retry: Bool = false) {
        sent.insert(id)
        change { list in
            if let i = list.firstIndex(where: { $0.sendID == id }) { list[i].unreturned = true; return }
            if !retry { list.append(Entry(sendID: id, session: session, machine: machine, text: text, photos: photos, unanswered: false, at: self.now(), unreturned: true)) }
        }
    }

    /// The words are back in a box, or the person dismissed them: a later launch does not bring them back by itself. A finished id goes with them.
    public func returned(_ sendID: String) {
        change { list in
            guard let i = list.firstIndex(where: { $0.sendID == sendID }) else { return }
            if list[i].finished == true { list.remove(at: i) } else { list[i].unreturned = nil }
        }
    }

    /// A bar is showing a left-over message apart: the rest of this launch leaves it, and the next one offers it again until it is dismissed.
    public func offered(_ sendID: String) { sent.insert(sendID) }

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
                        sheet: String? = nil, timeZone: TimeZone = .current) async -> FarVerdict {
        let id = message.sendID
        let had = entry(id)
        // A Retry whose kept send has gone sends nothing, as the page's does: an id that aged out here is as old as the far ledger keeps it, so
        // another try with it could type the message again.
        if retry && had == nil { return FarVerdict(.back(words: FarSendRules.lookFirst, retry: false), .settled, mayBeThere: true) }
        let before = had?.unanswered ?? false
        // The far ledger counts its days from the try that reached it: a try made with nothing in doubt starts them again.
        let since = had.flatMap { $0.unanswered ? $0.at : nil }
        // Kept as unanswered before it leaves, as the far ledger writes `maybe` first: an app that quits now still knows the words may be there.
        imageIDs[id] = message.images
        sent.insert(id)
        change { list in
            list.removeAll { $0.sendID == id || (sheet != nil && $0.sheet == sheet && !$0.unanswered) }
            list.append(Entry(sendID: id, session: message.session, machine: message.machine, text: message.text, photos: had?.photos ?? photos,
                              unanswered: true, at: since ?? self.now(), unreturned: true, sheet: sheet ?? had?.sheet))
        }
        let reply = await sender.send(message)
        let verdict = FarSendRules.verdict(reply, machine: machine, retry: retry, unanswered: before, now: now(), timeZone: timeZone)
        // `unreturned` stays until the bar has the words back in a box (`returned`): until then they are nowhere else.
        switch verdict.fate {
        case .settled:
            change { list in
                if case .back = verdict.bar, verdict.mayBeThere, let i = list.firstIndex(where: { $0.sendID == id }) { list[i].finished = true }
                else { list.removeAll { $0.sendID == id } }
            }
        // A refusal that may have typed leaves the doubt, as no answer does.
        case .kept: change { list in if let i = list.firstIndex(where: { $0.sendID == id }) { list[i].unanswered = before || verdict.mayBeThere } }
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
