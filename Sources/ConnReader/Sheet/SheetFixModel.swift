// The marks and the panel of the reply's Sheet button (slice Q9 task 1): the page's `sheetFlags` list and its `.sheetfix` panel. The reader keeps the marked
// replies (`GET` and `POST sheet-flags`) and builds its pages again on `POST rerender`. The words, the rule and the bodies are `Text/SheetFix.swift`.
// Foundation and Combine only: macOS and iOS.
import Foundation
import Combine

public protocol SheetFlagsBackend: Sendable {
    /// The body of a read of the marked replies (`{ status, rev, flags }`).
    func read() async throws -> Data
    /// One mark or unmark, answered with the list after it.
    func change(_ body: [String: Any]) async throws -> Data
    /// Builds the reader's pages again; returns once they are built.
    func rerender() async throws
}

/// The real thing: the route source reads, the writer writes. Either may be missing (a folder source has no routes; the writes setting is off).
struct LiveSheetFlagsBackend: SheetFlagsBackend {
    let reader: ReaderRouteSource?
    let writer: ReaderWriter?
    /// The reader answers once the pages are built. It gives a build 3 minutes (`api.js` `ONE_SHOT_MS`) and first waits for one already running, so this
    /// covers two of them and a little more.
    static let rerenderWait: TimeInterval = 390

    func read() async throws -> Data {
        guard let reader else { throw MarksError.noRoutes }
        return try await reader.route(ReaderRoutePath.prefix + "sheet-flags")
    }

    func change(_ body: [String: Any]) async throws -> Data {
        guard let writer else { throw ReaderWriteError.writesOff }
        return try await writer.post("sheet-flags", json: body).body
    }

    func rerender() async throws {
        guard let writer else { throw ReaderWriteError.writesOff }
        _ = try await writer.post("rerender", json: [:], timeout: Self.rerenderWait)
    }
}

@MainActor public final class SheetFixModel: ObservableObject {
    /// One marked reply, as the reader keeps it.
    public struct Flag: Decodable, Equatable, Sendable {
        public let key: String
        public let conv: String
        public let at: Double
        /// `wrong` (its sheet is wrong) or `missing` (it should have one).
        public let kind: String
        public let flagged: Double
    }

    /// What the last write or Re-render said.
    public struct Status: Equatable, Sendable {
        public let text: String
        public let bad: Bool
    }

    /// What the open panel shows.
    public struct Panel: Equatable {
        /// The title: the page draws the panel inside the reply's card, this one lies over the column, so it names the reply by its time.
        public let title: String
        public let line: String
        public let marked: Bool
        /// The primary button of an unmarked reply.
        public let markLabel: String
        /// A Re-render is under way: the buttons wait.
        public let busy: Bool
        public let status: Status?
        /// False while the writes switch is off.
        public let writable: Bool
    }

    /// The reply whose panel is open.
    @Published public private(set) var openUID: String?
    @Published public private(set) var flags: [Flag] = []
    @Published private var said: [String: Status] = [:]
    @Published private var drawing: Set<String> = []
    /// Set by a fixture launch and a test; nil: the reader's own routes.
    public var backend: SheetFlagsBackend?
    private weak var host: ReaderModel?
    /// False in a reader without the marks: it has no Sheet button, so it reads nothing.
    private var on = false
    private var changes = 0
    private var marksPanel: AnyCancellable?

    public init() {}

    /// `on` false: a reader without the marks, which has no Sheet button.
    func attach(_ model: ReaderModel, on: Bool) {
        host = model
        self.on = on
        guard on else { return }
        model.register(keyProvider: { [weak self] _ in MainActor.assumeIsolated { self?.keys() ?? [:] } })
        model.register(turnAction: SheetFix.action) { [weak self] a in self?.togglePanel(uid: a.uid) }
        // A mark made on the web page or the phone shows here as the other marks do.
        model.marks.alsoPoll = { [weak self] in await self?.refresh() }
        // One panel at a time over the column: a marks list that opens takes this one's place.
        marksPanel = model.marks.$panel.sink { [weak self] panel in if panel != nil { self?.openUID = nil } }
    }

    private func keys() -> [String: Set<String>] {
        var out: [String: Set<String>] = [:]
        for flag in flags { if let uid = Self.uid(ofKey: flag.key) { out[uid] = [SheetFix.flaggedKey] } }
        return out
    }

    static func uid(ofKey key: String) -> String? { key.hasSuffix(":reply") ? String(key.dropLast(":reply".count)) : nil }

    private var resolved: SheetFlagsBackend { backend ?? LiveSheetFlagsBackend(reader: host?.source as? ReaderRouteSource, writer: host?.marks.writer) }
    public var canWrite: Bool { (host?.marks.writesEnabled ?? false) && (backend != nil || host?.marks.writer != nil) }
    public func isMarked(_ uid: String) -> Bool { flags.contains { $0.key == SheetFix.key(uid) } }

    public var panel: Panel? {
        guard let uid = openUID, let t = host?.turn(uid) else { return nil }
        let flag = flags.first { $0.key == SheetFix.key(uid) }
        let when = TurnTextMaker.when(t.replyAt ?? t.at)
        return Panel(title: when.isEmpty ? SheetFix.button : "\(SheetFix.button) \u{00B7} \(when)",
                     line: SheetFix.line(t, flag: flag.map { (kind: $0.kind, at: $0.flagged) }), marked: flag != nil,
                     markLabel: t.sheet.isEmpty ? SheetFix.markMissing : SheetFix.markWrong,
                     busy: drawing.contains(uid), status: drawing.contains(uid) ? Status(text: SheetFix.drawing, bad: false) : said[uid], writable: canWrite)
    }

    /// A click on a reply's Sheet: opens its panel, or closes it.
    func togglePanel(uid: String) {
        if openUID == uid { openUID = nil; return }
        host?.marks.closePanel()
        openUID = uid
        refreshSoon()
    }

    public func closePanel() { openUID = nil }

    /// Reads the list. A read that fails leaves the list as it was.
    public func refresh() async {
        guard on else { return }
        let started = changes
        guard let data = try? await resolved.read(), let list = Self.list(data), started == changes else { return }
        adopt(list)
    }

    func refreshSoon() { Task { await self.refresh() } }

    static func list(_ data: Data) -> [Flag]? {
        struct Answer: Decodable { let flags: [Flag] }
        return (try? JSONDecoder().decode(Answer.self, from: data))?.flags
    }

    /// Takes a new list in: the turns whose mark came or went are built again.
    private func adopt(_ next: [Flag]) {
        guard next != flags else { return }
        let before = Set(flags.map(\.key)), after = Set(next.map(\.key))
        flags = next
        host?.marksChanged(Set(before.symmetricDifference(after).compactMap(Self.uid(ofKey:))))
    }

    /// Mark (`true`) or Clear mark (`false`) on the open panel's reply.
    public func setMarked(_ on: Bool) async {
        guard let host, let uid = openUID, let t = host.turn(uid), let conversation = host.entry?.id, canWrite else { return }
        said[uid] = nil
        guard on != isMarked(uid) else { return }
        changes += 1
        do {
            let data = try await resolved.change(on ? SheetFix.flag(t, conversation: conversation) : SheetFix.unflag(uid))
            changes += 1
            if let list = Self.list(data) { adopt(list) }
        } catch {
            said[uid] = Status(text: MarksModel.plain(error), bad: true)
            // The change may have been saved although no answer came: the list is read again, and a read that was already out is dropped.
            changes += 1
            await refresh()
        }
    }

    /// Re-render: the reader builds its pages again, the conversation is read again, and the panel says what the finder made of the reply.
    public func rerender() async {
        guard let host, let uid = openUID, host.entry != nil, canWrite, !drawing.contains(uid) else { return }
        let session = host.session
        said[uid] = nil
        drawing.insert(uid)
        defer { drawing.remove(uid) }
        do {
            try await resolved.rerender()
            // Another conversation on screen, before the read or during it: there is nothing to say about this one's reply.
            guard host.session == session else { return }
            let read = await host.readAgain()
            guard host.session == session else { return }
            said[uid] = read ? Status(text: SheetFix.drawn(host.turn(uid)), bad: false)
                             : Status(text: SheetFix.failed("the conversation could not be read again"), bad: true)
        } catch {
            said[uid] = Status(text: SheetFix.failed(MarksModel.plain(error)), bad: true)
        }
    }
}
