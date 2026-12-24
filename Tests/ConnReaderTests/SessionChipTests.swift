// The native reader's session chip (parity row 83): its words against what the page's own module answers (`SessionChipParityData`), the entry's
// `runs_on`, and what a reader with a stand-in `state` route hands the bar. Every name and value here is made up.
import Foundation
import Testing
#if os(macOS)
import AppKit
#endif
@testable import ConnReader

private struct PageCase: Decodable {
    struct Input: Decodable {
        var runsOn: RunsOn?
        var folder: String?
        var live: Bool?
        var far: String?
    }
    struct Said: Decodable {
        var account, folder, model, short, modelId, effort, context, contextText, contextNote, source: String
        var rolls, summaries: Int?
        var dim: Bool
    }
    struct Parts: Decodable { var account, model, more: String }
    var name: String
    var input: Input
    var said: Said?
    var wide, narrow: Parts?
    var label: String?
}

@Suite struct SessionChipRulesTests {
    @Test func theWordsAreThePagesOwn() throws {
        struct Page: Decodable { var cases: [PageCase] }
        let cases = try JSONDecoder().decode(Page.self, from: Data(SessionChipParityData.json.utf8)).cases
        #expect(cases.count > 60)
        for c in cases {
            let said = SessionChip.view(runsOn: c.input.runsOn, folder: c.input.folder ?? "", live: c.input.live ?? false, far: c.input.far ?? "")
            guard let want = c.said else { #expect(said == nil, "\(c.name)"); continue }
            guard let got = said else { Issue.record("\(c.name): no chip"); continue }
            #expect(got == SessionChip.Said(account: want.account, folder: want.folder, model: want.model, short: want.short, modelId: want.modelId, effort: want.effort,
                                            context: want.context, contextText: want.contextText, contextNote: want.contextNote, rolls: want.rolls,
                                            summaries: want.summaries, dim: want.dim, source: want.source), "\(c.name)")
            for (narrow, parts) in [(false, c.wide), (true, c.narrow)] {
                #expect(SessionChip.parts(got, narrow: narrow) == parts.map { SessionChip.Parts(account: $0.account, model: $0.model, more: $0.more) }, "\(c.name), narrow \(narrow)")
            }
            #expect(SessionChip.label(got) == c.label, "\(c.name)")
        }
    }

    @Test func aFieldOfAnotherKindIsNotKnown() throws {
        let runs = try JSONDecoder().decode(RunsOn.self, from: Data(#"{"folder": 7, "model": "claude-opus-5-6", "effort": null, "tokens": -1, "percent": 12.5, "window": "200000", "rolls": 0, "summaries": 9007199254740992, "extra": true}"#.utf8))
        #expect(runs == RunsOn(model: "claude-opus-5-6", rolls: 0))
    }

    @Test func theEntryCarriesRunsOnAndDoesWithout() throws {
        func entry(_ runs: String) throws -> LiveIndex.Entry {
            try JSONDecoder().decode(LiveIndex.Entry.self, from: Data(#"{"id": "a", "object": "o", "stamp": "s"\#(runs)}"#.utf8))
        }
        #expect(try entry(#", "runs_on": {"folder": "~/.claude", "percent": 73}"#).runsOn == RunsOn(folder: "~/.claude", percent: 73))
        #expect(try entry("").runsOn == nil)
        #expect(try entry(#", "runs_on": "no""#).runsOn == nil)
        #expect(try entry(#", "runs_on": {"percent": 73}"#) != entry(#", "runs_on": {"percent": 74}"#), "a new percentage is a new entry")
    }

    @Test @MainActor func aLongModelNameIsCutWhereThePageCutsIt() {
        #expect(SessionChipView.short("sonn5.6") == "sonn5.6")
        #expect(SessionChipView.short(String(repeating: "m", count: 22)).count == 22)
        #expect(SessionChipView.short(String(repeating: "m", count: 30)) == String(repeating: "m", count: 21) + "\u{2026}")
    }
}

/// A folder's reader that also answers `state`, as the server does.
private final class StateSource: ReaderRouteSource, @unchecked Sendable {
    let folder: FolderReaderSource
    private let lock = NSLock()
    private var answer: String?
    private var count = 0

    init(_ folder: URL, answer: String?) { self.folder = FolderReaderSource(folder: folder); self.answer = answer }

    var reads: Int { lock.withLock { count } }
    func say(_ state: String?) { lock.withLock { answer = state } }

    func index() async throws -> LiveIndex { try await folder.index() }
    func object(_ path: String) async throws -> Data { try await folder.object(path) }
    func route(_ path: String) async throws -> Data {
        let said: String? = lock.withLock { count += 1; return answer }
        guard path == "/api/transcript-reader/state", let said else { throw ReaderSourceError.status(503) }
        return Data(said.utf8)
    }
}

@Suite @MainActor struct SessionChipReaderTests {
    typealias FX = FakeReaderData
    static let session = "session-runs"

    static func runs(percent: Int = 73, rolls: Int = 2) -> [String: Any] {
        ["folder": "~/.claude-second", "model": "claude-sonnet-5-6", "effort": "xhigh", "percent": percent, "tokens": 293_000, "rolls": rolls]
    }

    static func panes(_ folder: String?) -> String {
        let pane = folder.map { #"{"label": "Atlas", "status": "idle", "folder": "\#($0)"}"# } ?? #"{"label": "Atlas", "status": "idle"}"#
        return #"{"status": "ok", "panes": {"\#(session)": \#(pane)}}"#
    }

    private struct Made {
        let model: ReaderModel
        let chip: SessionChipExtension
        let source: StateSource
        let folder: URL
        let write: ([String: Any]?) throws -> Void
    }

    /// A reader with a bar on one made-up conversation, its `state` answering `state` (nil: the read fails).
    private func open(runs: [String: Any]?, state: String?, paneLive: Bool = true, machine: String? = nil, column: Bool = false) async throws -> Made {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("conn-session-chip-\(UUID().uuidString)")
        let write: ([String: Any]?) throws -> Void = { runs in
            try FX.write([FX.Conversation(id: Self.session, pane: "Atlas", exchanges: FX.exchanges(id: Self.session, turns: 2, seed: 3), paneLive: paneLive,
                                          entryFields: runs.map { ["runs_on": $0] } ?? [:], machine: machine)], to: folder)
        }
        try write(runs)
        let source = StateSource(folder, answer: state)
        let model = ReaderModel(source: source, cacheDir: nil)
        if column { model.hasPicker = false }
        model.bar = MessageBarModel()
        let chip = try #require(model.bar?.extensions.compactMap { $0 as? SessionChipExtension }.first)
        model.setVisible(false)
        model.show(session: Self.session)
        for _ in 0..<600 where model.phase != .ready || !model.whole { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(model.phase == .ready)
        await model.readPanes()
        return Made(model: model, chip: chip, source: source, folder: folder, write: write)
    }

    private func close(_ made: Made) {
        made.model.release()
        try? FileManager.default.removeItem(at: made.folder)
    }

    @Test func theRunningFolderNamesTheAccount() async throws {
        let made = try await open(runs: Self.runs(), state: Self.panes("~/.claude"))
        defer { close(made) }
        #expect(made.chip.said?.account == "work")
        #expect(made.chip.said?.dim == false)
        #expect(made.chip.said?.source.hasPrefix("From the running process in the pane.") == true)
    }

    @Test func aPaneWithNoFolderKeepsTheLogs() async throws {
        let made = try await open(runs: Self.runs(), state: Self.panes(nil))
        defer { close(made) }
        #expect(made.chip.said?.account == "second")
        #expect(made.chip.said?.source.hasPrefix("From the session log.") == true)
    }

    @Test func noListedPaneReadsDimWithTheLastWords() async throws {
        let made = try await open(runs: Self.runs(), state: #"{"status": "ok", "panes": {}}"#)
        defer { close(made) }
        let said = try #require(made.chip.said)
        #expect(said.dim && said.account == "second" && said.short == "sonn5.6" && said.context == "73%")
        #expect(said.source == "Last seen in the session log")
    }

    @Test func withNoAnswerTheEntrysPaneIsGoneBy() async throws {
        let live = try await open(runs: Self.runs(), state: nil)
        let gone = try await open(runs: Self.runs(), state: nil, paneLive: false)
        defer { close(live); close(gone) }
        #expect(live.chip.said?.dim == false)
        #expect(gone.chip.said?.dim == true)
    }

    @Test func aNewSessionShowsTheAccountAloneAndAnUnknownOneNothing() async throws {
        let new = try await open(runs: ["folder": "~/.claude-second"], state: Self.panes(nil))
        let unknown = try await open(runs: nil, state: Self.panes(nil))
        defer { close(new); close(unknown) }
        let said = try #require(new.chip.said)
        #expect(SessionChip.parts(said, narrow: false) == SessionChip.Parts(account: "second", model: "", more: ""))
        #expect(unknown.chip.said == nil)
        #expect(unknown.model.bar.flatMap { unknown.chip.view(in: .actions, for: $0) } == nil)
    }

    @Test func aNewPercentageAndRollOverArriveByThemselves() async throws {
        let made = try await open(runs: Self.runs(percent: 73, rolls: 2), state: Self.panes(nil))
        defer { close(made) }
        #expect(made.chip.said?.context == "73%")
        // The home's record changed and no log did: the list says it, with the conversation's stamp as it was.
        try made.write(Self.runs(percent: 9, rolls: 3))
        await made.model.pollOnce()
        #expect(made.chip.said?.context == "9%" && made.chip.said?.rolls == 3)
    }

    @Test func theStateIsReadOnTheBeatAndAFailedReadKeepsTheLast() async throws {
        let made = try await open(runs: Self.runs(), state: Self.panes("~/.claude"))
        defer { close(made) }
        made.source.say(nil)
        await made.model.readPanes()
        #expect(made.chip.said?.account == "work" && made.chip.said?.dim == false)
        made.source.say(#"{"status": "ok", "panes": {}}"#)
        let before = made.source.reads
        made.model.beatPanes()
        for _ in 0..<600 where made.chip.said?.dim != true { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(made.source.reads == before + 1 && made.chip.said?.dim == true && made.chip.said?.account == "second")
    }

    @Test func aWatchColumnHasNoChip() async throws {
        let made = try await open(runs: Self.runs(), state: Self.panes(nil), column: true)
        defer { close(made) }
        #expect(made.chip.said == nil)
        let before = made.source.reads
        made.model.beatPanes()
        #expect(!made.model.readingPanes, "and it asks nothing for one")  // the flag goes up in the call, the read itself later
        await Task.yield()
        #expect(made.source.reads == before)
    }

    /// No call by hand: the reader's own look, on screen, asks `state` and the chip follows.
    @Test func theReadersOwnBeatAsksState() async throws {
        let made = try await open(runs: Self.runs(), state: Self.panes("~/.claude"))
        defer { close(made) }
        made.source.say(#"{"status": "ok", "panes": {}}"#)
        #expect(made.chip.said?.dim == false)
        made.model.pollInterval = 0.02
        made.model.setVisible(true)
        for _ in 0..<600 where made.chip.said?.dim != true { try await Task.sleep(nanoseconds: 10_000_000) }
        made.model.setVisible(false)
        #expect(made.chip.said?.dim == true)
    }

    @Test func anotherMachinesSessionIsAsItsListSays() async throws {
        let made = try await open(runs: Self.runs(), state: #"{"status": "ok", "panes": {}}"#, machine: "studio")
        defer { close(made) }
        let said = try #require(made.chip.said)
        #expect(!said.dim && said.account == "second")
        #expect(said.source.hasPrefix("As studio reports it."))
    }

    @Test func theCardOpensOnAClickOrTheRestingPointerAndShuts() async throws {
        let made = try await open(runs: Self.runs(), state: Self.panes(nil))
        defer { close(made) }
        let chip = made.chip
        chip.leaveDelay = 0.02
        chip.press()
        #expect(chip.isOpen && chip.pinned)
        chip.press()
        #expect(!chip.isOpen)
        chip.pointer(on: "chip", inside: true)
        #expect(chip.isOpen && !chip.pinned)
        chip.pointer(on: "chip", inside: false)
        chip.pointer(on: "card", inside: true)
        try await Task.sleep(nanoseconds: 80_000_000)
        #expect(chip.isOpen, "the pointer crossed to the card")
        chip.pointer(on: "card", inside: false)
        for _ in 0..<600 where chip.isOpen { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(!chip.isOpen)
        chip.press()
        chip.show(chip.said, of: "another")
        #expect(!chip.isOpen, "another conversation shuts it")
    }

    @Test func aPhonesWidthShowsTheModelAndContext() async throws {
        let made = try await open(runs: Self.runs(), state: Self.panes(nil))
        defer { close(made) }
        made.chip.measure(width: 366, end: 378)
        #expect(made.chip.narrow)
        made.chip.measure(width: SessionChipExtension.narrowRow + 1, end: 440)
        #expect(!made.chip.narrow)
    }

    #if os(macOS)
    /// Events are made and handed to the watch, never posted: nothing reaches another window or app.
    @Test func aPressElsewhereOrEscShutsTheCard() async throws {
        let made = try await open(runs: Self.runs(), state: Self.panes(nil))
        defer { close(made) }
        let window = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: 800, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
        let under = NSView(frame: NSRect(x: 300, y: 10, width: 60, height: 18)), card = NSView(frame: NSRect(x: 60, y: 40, width: 300, height: 200))
        window.contentView?.addSubview(under)
        window.contentView?.addSubview(card)
        let watch = SessionCardWatch()
        watch.chipView = under
        watch.cardView = card
        func press(_ x: CGFloat, _ y: CGFloat) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                            context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        func key(_ code: UInt16) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                          characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code))
        }
        made.chip.press()
        #expect(!watch.takes(try press(320, 18), chip: made.chip) && made.chip.isOpen, "a press on the chip is the chip's to answer")
        #expect(!watch.takes(try press(100, 100), chip: made.chip) && made.chip.isOpen, "a press on the card leaves it")
        #expect(!watch.takes(try key(36), chip: made.chip) && made.chip.isOpen, "another key is not the card's")
        #expect(!watch.takes(try press(10, 280), chip: made.chip) && !made.chip.isOpen, "a press elsewhere shuts it, and goes on")
        made.chip.press()
        #expect(watch.takes(try key(53), chip: made.chip) && !made.chip.isOpen, "Esc shuts the card and nothing else gets it")

        // The keyboard's holder decides. The row is the reader's column; a second column beside it stands for a terminal.
        let row = NSView(frame: NSRect(x: 40, y: 30, width: 330, height: 0))
        let box = NSTextView(frame: NSRect(x: 60, y: 0, width: 200, height: 24)), beside = NSTextView(frame: NSRect(x: 500, y: 0, width: 200, height: 200))
        for view in [row, box, beside] { window.contentView?.addSubview(view) }
        made.chip.rowView = row
        made.chip.press()
        #expect(window.makeFirstResponder(beside))
        #expect(!watch.takes(try key(53), chip: made.chip) && made.chip.isOpen, "another column's Esc is its own")
        #expect(window.makeFirstResponder(box))
        box.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(!watch.takes(try key(53), chip: made.chip) && made.chip.isOpen, "an input method's Esc is its own")
        box.unmarkText()
        #expect(watch.takes(try key(53), chip: made.chip) && !made.chip.isOpen, "the message box's Esc shuts the card")
    }
    #endif
}
