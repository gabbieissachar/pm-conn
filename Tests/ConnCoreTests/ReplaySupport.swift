import Testing
import Foundation
@testable import ConnCore

/// One recorded Herdr version (`Fixtures/herdr/<version>-p<protocol>/`, README there): what that Herdr said in a throwaway lab session, line by line.
struct HerdrFixture: Sendable, CustomTestStringConvertible {
    let dir: URL
    let version: String
    let protocolVersion: Int
    let pane: String
    let cols: Int, rows: Int
    let harness: String
    let stateBefore: String, stateAfter: String
    let frames: Int, fullFrames: Int, events: Int

    var testDescription: String { dir.lastPathComponent }

    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/herdr")

    /// Every recorded folder, in name order. A new recording is picked up with no change to a test.
    static var all: [HerdrFixture] {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).sorted()
        return names.compactMap { name in
            var isDir: ObjCBool = false
            let dir = root.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { return nil }
            return HerdrFixture(dir: dir)
        }
    }

    init?(dir: URL) {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("manifest.json")),
              let m = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let version = m["herdrVersion"] as? String, let proto = m["protocol"] as? Int, let pane = m["pane"] as? String,
              let cols = m["paneCols"] as? Int, let rows = m["paneRows"] as? Int else { return nil }
        self.dir = dir; self.version = version; self.protocolVersion = proto; self.pane = pane; self.cols = cols; self.rows = rows
        harness = (m["harness"] as? String) ?? ""
        stateBefore = (m["stateBefore"] as? String) ?? ""; stateAfter = (m["stateAfter"] as? String) ?? ""
        frames = (m["frames"] as? Int) ?? -1; fullFrames = (m["fullFrames"] as? Int) ?? -1; events = (m["events"] as? Int) ?? -1
    }

    func data(_ file: String) -> Data { (try? Data(contentsOf: dir.appendingPathComponent(file))) ?? Data() }
    func text(_ file: String) -> String { String(decoding: data(file), as: UTF8.self) }
    /// The non-empty lines of a `.jsonl` file, exactly as recorded.
    func lines(_ file: String) -> [Data] { text(file).split(separator: "\n").map { Data($0.utf8) } }
    func has(_ file: String) -> Bool { FileManager.default.fileExists(atPath: dir.appendingPathComponent(file).path) }

    static let files = ["status.json", "snapshot.json", "snapshot-after.json", "events.jsonl", "stream.jsonl", "screen.txt", "manifest.json"]
}

/// What a stream recording must satisfy for this app's decoder to read it. Returns the problems, empty when the lines are fine; the replay tests assert it is empty for every
/// recording, and one test feeds it damaged copies to show it does fail on drift.
enum StreamCheck {
    /// The frames of a stream: every line the app decodes. A line that is valid JSON with another `type` is not drift: the app ignores it (`FrameCodec`), so it is not counted.
    static func frames(_ lines: [Data]) -> [TerminalFrame] { lines.compactMap { FrameCodec.decode($0) } }

    private static func isOtherEvent(_ line: Data) -> Bool {
        guard let o = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any], let t = o["type"] as? String else { return false }
        return t != "terminal.frame"
    }

    static func problems(_ lines: [Data], cols: Int, rows: Int) -> [String] {
        var out: [String] = []
        var frames: [TerminalFrame] = []
        for (i, line) in lines.enumerated() {
            if isOtherEvent(line) { continue }
            guard let f = FrameCodec.decode(line) else { out.append("line \(i + 1) is not a frame this app decodes"); continue }
            if !f.isSane { out.append("frame \(i + 1) has a geometry outside what the app accepts") }
            frames.append(f)
        }
        guard let first = frames.first else { return out + ["no frame decoded"] }
        if !first.full { out.append("the first frame is not a full one") }
        if first.full, (first.width, first.height) != (cols, rows) { out.append("the full frame is \(first.width) by \(first.height), the manifest says \(cols) by \(rows)") }
        for (a, b) in zip(frames, frames.dropFirst()) where b.seq != a.seq &+ 1 && !b.full { out.append("sequence jumps from \(a.seq) to \(b.seq)") }
        return out
    }
}

/// The text of the screen as the replay tests compare it: no trailing spaces (the grid keeps a no-break space where Herdr's read drops it) and no trailing blank rows.
/// `withoutMarks` drops combining marks from the text first, for the cell-grid engine, which does not draw them (found by the first replay: the recording's "e" with an
/// acute accent came out as a bare "e"; the default engine, SwiftTerm, keeps the mark and is compared exactly in `HerdrReplayTerminalTests`).
enum ScreenText {
    static func trimRight(_ s: String) -> String {
        var u = Substring(s)
        while let l = u.unicodeScalars.last, CharacterSet.whitespaces.contains(l) || l == "\u{00A0}" { u = u.dropLast() }
        return String(u)
    }

    static func stripMarks(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        for u in s.decomposedStringWithCanonicalMapping.unicodeScalars where !(0x300...0x36F).contains(u.value) { out.append(u) }
        return String(out)
    }

    static func normalized(_ s: String, withoutMarks: Bool = false) -> String {
        var rows = (withoutMarks ? stripMarks(s) : s).split(separator: "\n", omittingEmptySubsequences: false).map { trimRight(String($0)) }
        while let last = rows.last, last.isEmpty { rows.removeLast() }
        return rows.joined(separator: "\n")
    }

    static func of(_ e: TerminalEngine, withoutMarks: Bool = false) -> String { normalized((0..<e.rows).map { e.rowText($0) }.joined(separator: "\n"), withoutMarks: withoutMarks) }
}

/// Plays a recording's frames as a pane stream, on the queue the session gives it.
final class ReplayStreamSource: PaneStreamSource {
    let frames: [TerminalFrame]
    var processID: Int32? { nil }
    private(set) var starts = 0
    init(lines: [Data]) { frames = lines.compactMap { FrameCodec.decode($0) } }

    func start(pane: String, cols: Int, rows: Int, queue: DispatchQueue, onFrame: @escaping (TerminalFrame, UInt64) -> Void, onEnd: @escaping (StreamEnd) -> Void) {
        starts += 1
        let fs = frames
        queue.async { for f in fs { onFrame(f, monotonicNanos()) } }
    }
    func stop() {}
}

/// A Herdr JSON API that answers from a recording: `ping`, `session.snapshot` (the recorded one, then the one after the change) and `events.subscribe` (the recorded
/// acknowledgement, then, when the test calls `playEvents()`, the recorded events). Every other call is refused: a replay never invents an answer.
final class ReplayHerdrServer: @unchecked Sendable {
    let endpoint: HerdrEndpoint
    private let listener: UnixListener
    private let before: Data, after: Data, ack: Data, eventLines: [Data]
    private let lock = NSCondition()
    private var changed = false
    private var eventsReleased = false
    private(set) var snapshotsServed = 0
    private(set) var refused: [String] = []

    init(fixture: HerdrFixture, session: String = "replay1") throws {
        let dir = shortSocketDir()
        try FileManager.default.createDirectory(atPath: "\(dir)/\(session)", withIntermediateDirectories: true)
        guard let l = UnixListener(path: "\(dir)/\(session)/herdr.sock") else { throw HerdrError.unreachable("cannot listen") }
        listener = l
        endpoint = HerdrEndpoint(session: session, socketDirectory: dir, binaryPath: "")
        before = fixture.lines("snapshot.json").first ?? Data()
        after = fixture.lines("snapshot-after.json").first ?? Data()
        let ev = fixture.lines("events.jsonl")
        ack = ev.first ?? Data()
        eventLines = Array(ev.dropFirst())
        Thread.detachNewThread { [weak self] in
            while let c = l.accept() {
                guard let self = self else { return }
                Thread.detachNewThread { self.serve(c) }
            }
        }
    }

    func stop() { listener.close() }

    /// Lets the subscribed store receive the recorded events; the snapshot it reads after them is the one recorded after the change.
    func playEvents() { lock.lock(); eventsReleased = true; lock.broadcast(); lock.unlock() }

    private func serve(_ c: UnixLineSocket) {
        defer { c.close() }
        while let req = c.readJSON() {
            switch (req["method"] as? String) ?? "" {
            case "ping":
                c.writeLine(["id": req["id"] ?? "", "result": ["type": "pong"]])
            case "session.snapshot":
                lock.lock(); let useAfter = changed; snapshotsServed += 1; lock.unlock()
                c.writeRawLine(useAfter ? after : before)
            case "events.subscribe":
                c.writeRawLine(ack)
                lock.lock()
                while !eventsReleased { lock.wait() }
                changed = true
                lock.unlock()
                for e in eventLines { c.writeRawLine(e) }
                while c.readLine() != nil {}       // stay subscribed until the client leaves
                return
            default:
                lock.lock(); refused.append((req["method"] as? String) ?? "?"); lock.unlock()
                c.writeLine(["id": req["id"] ?? "", "error": ["code": "replay_refused", "message": "a replay answers only what was recorded"]])
            }
        }
    }
}
