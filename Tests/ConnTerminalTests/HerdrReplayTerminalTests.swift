import Testing
import Foundation
import AppKit
import ConnCore
@testable import ConnTerminal

/// The recorded Herdr stream (Tests/ConnCoreTests/Fixtures/herdr, ROADMAP L20) through SwiftTerm, the engine the app draws with by default: its screen must end on the text
/// Herdr itself reported, with no mark lost (the cell-grid engine, compared in ConnCoreTests, does not draw combining marks).
extension SwiftTermMainActorTests {
@Suite("SwiftTerm replay of recorded Herdr traffic") @MainActor struct HerdrReplayTerminalTests {
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("ConnCoreTests/Fixtures/herdr")

    private func normalized(_ s: String) -> String {
        func trim(_ r: String) -> String {
            var u = Substring(r)
            while let l = u.unicodeScalars.last, CharacterSet.whitespaces.contains(l) || l == "\u{00A0}" { u = u.dropLast() }
            return String(u)
        }
        var rows = s.split(separator: "\n", omittingEmptySubsequences: false).map { trim(String($0)) }
        while let last = rows.last, last.isEmpty { rows.removeLast() }
        return rows.joined(separator: "\n")
    }

    @Test func everyRecordingEndsOnTheScreenHerdrReported() throws {
        // A recording is a folder with a manifest; Finder's .DS_Store and the README are not.
        let names = try FileManager.default.contentsOfDirectory(atPath: Self.root.path).filter { FileManager.default.fileExists(atPath: Self.root.appendingPathComponent($0).appendingPathComponent("manifest.json").path) }.sorted()
        #expect(!names.isEmpty)
        for name in names {
            let dir = Self.root.appendingPathComponent(name)
            let engine = SwiftTermEngine()
            let lines = try String(contentsOf: dir.appendingPathComponent("stream.jsonl"), encoding: .utf8).split(separator: "\n")
            #expect(!lines.isEmpty)
            for l in lines {
                guard let f = FrameCodec.decode(Data(l.utf8)) else { Issue.record("\(name): a line does not decode"); continue }
                engine.apply(f)
            }
            let oracle = try String(contentsOf: dir.appendingPathComponent("screen.txt"), encoding: .utf8)
            let shown = normalized((0..<engine.rows).map { engine.rowText($0) }.joined(separator: "\n"))
            #expect(shown == normalized(oracle), "\(name)")
            #expect(engine.unhandledSequenceCount == 0, "\(name)")
        }
    }
}
}
