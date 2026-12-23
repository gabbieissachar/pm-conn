// The native reader's permission asks (slice Q11): the list as the reader's server holds it, the one answer in its Undo window, and what each card says. One
// model per reader, as the page keeps one per page (a Watch column is a page of its own). The list is read while the reader is on screen, as the lite page
// reads it with a short request; an answer is held for `PermissionRules.undoSeconds` with the reader's `SendHold` (the page holds an ask with the same
// `makeSendHold` as a message) and then sent as the one answer for that one ask, which the server refuses when the card is not the live ask. With no way to
// write (the writes setting is off) the cards only show. Which asks get a card is the server's choice: what it lists is what is drawn. Foundation only:
// macOS and iOS.
import Foundation

/// The two routes of the permission asks, so a fixture launch, a check and a test can stand in for the reader.
public protocol PermissionBackend: Sendable {
    /// The body of the list route.
    func list() async throws -> Data
    /// Sends one answer. `shown` is the digest of what the card showed; `machine` is set for an ask of another machine.
    func answer(id: String, shown: String, decision: String, machine: String?) async throws
}

struct LivePermissionBackend: PermissionBackend {
    let reader: ReaderRouteSource
    let writer: ReaderWriter?

    func list() async throws -> Data { try await reader.route(ReaderRoutePath.prefix + "permissions?rev=-1") }

    func answer(id: String, shown: String, decision: String, machine: String?) async throws {
        guard let writer else { throw ReaderWriteError.writesOff }
        var body: [String: Any] = ["id": id, "shown": shown, "decision": decision]
        if let machine { body["machine"] = machine }
        _ = try await writer.post("permission-answer", json: body)
    }
}

@MainActor public final class PermissionsModel {
    /// The stand-in a fixture launch, a check or a test sets; none means the reader's own routes through the model's source and writer.
    public var backend: PermissionBackend?
    /// Where the writer comes from for a reader that holds none of its own (a Watch column).
    public var writerSource: (() -> ReaderWriter?)?
    public var pollInterval: Double = 2
    /// How long between looks while the reader says it has no permission asks (404).
    public var offInterval: Double = 10
    /// The clock of the Undo window: the system's; a test gives its own before the first answer.
    var clock: SendClock { didSet { hold = SendHold(clock: clock) } }
    /// Something a card or the message bar says changed.
    var onChange: () -> Void = {}

    private(set) var list = PermissionList()
    private(set) var sending: Set<String> = []
    private(set) var problems: [String: String] = [:]
    private var machines: [MachineStatus] = []
    private var hold: SendHold
    /// The ask whose answer is in its Undo window. This model's own `SendHold`, keyed here by ask id, would take one for each ask; the page holds one answer in all.
    private var heldID: String?
    private var tickHandle: Int?
    private var shownLeft = 0
    private var shownWrites = false
    private var off = false
    private var lastBody: Data?
    /// Reads are numbered so that one that answers late, after a newer one, is dropped.
    private var asked = 0
    private var applied = 0
    private var pollTask: Task<Void, Never>?
    private weak var host: ReaderModel?

    public init() {
        let system = SystemSendClock()
        clock = system
        hold = SendHold(clock: system)
    }

    func attach(_ model: ReaderModel) { host = model }

    private var writer: ReaderWriter? { writerSource?() ?? host?.writer }
    /// The native writes setting lets an answer be sent.
    var writesOn: Bool { writer != nil }

    private var resolved: PermissionBackend? {
        if let backend { return backend }
        guard let reader = host?.source as? ReaderRouteSource else { return nil }
        return LivePermissionBackend(reader: reader, writer: writer)
    }

    // MARK: Reading

    /// Reads the list now. A body like the last one changes nothing, a failed read leaves the list as it was, and 404 (the reader has permission asks
    /// off) empties it.
    public func refresh() async {
        guard let backend = resolved else { return }
        asked += 1
        let mine = asked
        do {
            let body = try await backend.list()
            guard mine > applied else { return }
            applied = mine
            off = false
            var next = list
            if body != lastBody {
                next = try PermissionList.parse(body)
                lastBody = body
            }
            adopt(next)
        } catch ReaderSourceError.status(404) {
            guard mine > applied else { return }
            applied = mine
            off = true
            lastBody = nil
            adopt(PermissionList())
        } catch { /* the list stays; the next look brings it */ }
    }

    /// Which machines answer, from each index the reader reads (`noteIndex`): it can change while the list does not.
    func noteMachines(_ now: [MachineStatus]) {
        guard now != machines else { return }
        machines = now
        if list.asks.contains(where: { $0.machine != nil }) { onChange() }
    }

    private func adopt(_ next: PermissionList) {
        let writes = writesOn
        let changed = next != list || writes != shownWrites
        list = next
        shownWrites = writes
        let known = Set(next.asks.map(\.id))
        problems = problems.filter { known.contains($0.key) }
        if changed { onChange() }
    }

    /// The reader is on screen (or not): only one on screen asks, so only one on screen counts as a page that is looking.
    func setVisible(_ visible: Bool) {
        pollTask?.cancel(); pollTask = nil
        guard visible else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                guard let wait = self?.wait else { return }
                try? await Task.sleep(nanoseconds: UInt64(max(0.01, wait) * 1_000_000_000))
            }
        }
    }

    private var wait: Double { off ? offInterval : pollInterval }

    // MARK: Answering

    /// A click on Allow once or Deny (the page's `answerAsk`): held for the Undo window, then sent. Nothing happens while another answer is held or out.
    func answer(_ id: String, _ decision: String) {
        guard list.write, writesOn, sending.isEmpty, heldID == nil, let ask = list.asks.first(where: { $0.id == id }), ask.state == "open",
              !(ask.partial && decision == "allow"), PermissionRules.away(machines, ask.machine, clock: { BarPointer.time($0) }).isEmpty else { return }
        let held = HeldMessage(sid: id, message: OutgoingMessage(text: decision), at: clock.now())
        // The job holds the ask as it was on the card when the button was pressed: its digest is what the answer names.
        guard hold.begin(held, owner: self, seconds: PermissionRules.undoSeconds, job: { [weak self] in self?.send(ask, decision) }) else { return }
        heldID = id
        problems[id] = nil
        shownLeft = hold.secondsLeft(in: [id])
        tick()
        onChange()
    }

    /// Takes the held answer back before it is sent. False when there is none.
    @discardableResult func undo() -> Bool {
        guard let id = heldID, hold.undo(in: [id]) else { return false }
        heldID = nil
        stopTick()
        onChange()
        return true
    }

    private func send(_ ask: PermissionAsk, _ decision: String) {
        // The request is followed here, in `sending`: the hold's part ends with the window.
        hold.drop(by: self)
        heldID = nil
        stopTick()
        // The writer went in the window: nothing is sent.
        guard writesOn else { onChange(); return }
        sending.insert(ask.id)
        problems[ask.id] = nil
        onChange()
        let backend = resolved
        Task { [weak self] in
            var problem: String?
            do {
                guard let backend else { throw ReaderWriteError.writesOff }
                try await backend.answer(id: ask.id, shown: ask.digest, decision: decision, machine: ask.machine)
            } catch { problem = Self.words(error) }
            await self?.answered(ask.id, problem)
        }
    }

    private func answered(_ id: String, _ problem: String?) async {
        if let problem { problems[id] = problem }
        // The card says "Sending" until it can say what the server now holds.
        lastBody = nil
        await refresh()
        sending.remove(id)
        onChange()
    }

    /// The page's words for an answer that failed: another machine's "not known" speaks for itself, and so does an answer that may have run.
    static func words(_ error: Error) -> String {
        guard let e = error as? ReaderWriteError else { return "Not answered: \(error.localizedDescription)" }
        if case .rejected(_, "peer_unconfirmed", let message) = e { return message }
        if case .mayHaveRun = e { return e.plain }
        return "Not answered: \(e.plain)"
    }

    /// The countdown: a card is drawn again only when the seconds left change.
    private func tick() {
        tickHandle = clock.after(0.25) { [weak self] in
            guard let self, let id = self.heldID else { return }
            let left = self.hold.secondsLeft(in: [id])
            if left != self.shownLeft {
                self.shownLeft = left
                self.onChange()
            }
            self.tick()
        }
    }

    private func stopTick() {
        if let tickHandle { clock.cancel(tickHandle) }
        tickHandle = nil
    }

    // MARK: What is drawn

    /// The asks of a conversation, in the order they happened.
    func asks(of ids: [String]) -> [PermissionAsk] { PermissionRules.asks(list.asks, of: ids) }

    /// Whether an ask of the conversation is waiting for an answer.
    func openAsk(of ids: [String]) -> Bool { asks(of: ids).contains { $0.state == "open" } }

    func card(_ ask: PermissionAsk) -> PermissionCard {
        let held = heldID.flatMap { hold.send(in: [$0])?.meta }.map { (id: $0.sid, decision: $0.message.text, left: hold.secondsLeft(in: [$0.sid])) }
        return PermissionRules.card(ask, PermissionContext(write: list.write, writesOn: writesOn, held: held, sending: sending, problems: problems, machines: machines))
    }
}
