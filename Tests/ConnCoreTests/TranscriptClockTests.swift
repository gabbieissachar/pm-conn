// The second clock of the quiet rule (ROADMAP L8): finding an agent's session log in a scratch home and reading when it was written. Nothing outside that folder.
import Testing
import Foundation
import ConnCore

private let sid = "00000000-0000-4000-8000-000000000001"
private let claude = TranscriptID(harness: "claude", sessionID: sid)
private let codex = TranscriptID(harness: "codex", sessionID: sid)
private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private struct Home {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("conn-clock-\(UUID().uuidString)")
    init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }

    @discardableResult
    func log(_ path: String, at: Date) throws -> URL {
        let file = url.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{}\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: at], ofItemAtPath: file.path)
        return file
    }
}

/// One look, waited for.
private func look(_ clock: TranscriptClock, _ id: TranscriptID, now: Date = t0) -> Date? {
    let done = DispatchSemaphore(value: 0)
    clock.look(at: [id], now: now) { done.signal() }
    done.wait()
    return clock.writtenAt(id)
}

@Suite("TranscriptClock") struct TranscriptClockTests {
    @Test func theLogOfAClaudeSessionIsFoundByItsIdAndALaterWriteIsSeen() throws {
        let home = try Home()
        let file = try home.log(".claude/projects/-work-proj/\(sid).jsonl", at: t0)
        let clock = TranscriptClock(home: home.url)
        #expect(clock.writtenAt(claude) == nil, "nothing is read before a look")
        #expect(look(clock, claude) == t0)
        try FileManager.default.setAttributes([.modificationDate: t0.addingTimeInterval(90)], ofItemAtPath: file.path)
        #expect(look(clock, claude, now: t0.addingTimeInterval(5)) == t0.addingTimeInterval(90))
    }

    @Test func aSecondConfigFolderIsSearchedToo() throws {
        let home = try Home()
        try home.log(".claude/projects/-work-other/unrelated.jsonl", at: t0)
        try home.log(".claude-personal-2/projects/-work-proj/\(sid).jsonl", at: t0.addingTimeInterval(7))
        #expect(look(TranscriptClock(home: home.url), claude) == t0.addingTimeInterval(7))
    }

    @Test func twoDifferentLogsOfOneIdGiveNoTime() throws {
        let home = try Home()
        try home.log(".claude/projects/-work-proj/\(sid).jsonl", at: t0)
        try home.log(".claude-personal/projects/-work-proj/\(sid).jsonl", at: t0.addingTimeInterval(60))
        #expect(look(TranscriptClock(home: home.url), claude) == nil)
    }

    @Test func oneLogReachedByTwoFoldersIsOneLog() throws {
        let home = try Home()
        try home.log(".claude/projects/-work-proj/\(sid).jsonl", at: t0)
        try FileManager.default.createDirectory(at: home.url.appendingPathComponent(".claude-work"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: home.url.appendingPathComponent(".claude-work/projects"), withDestinationURL: home.url.appendingPathComponent(".claude/projects"))
        #expect(look(TranscriptClock(home: home.url), claude) == t0)
    }

    @Test func noLogAHostileIdOrAnotherHarnessGiveNoTime() throws {
        let home = try Home()
        try home.log(".claude/projects/-work-proj/\(sid).jsonl", at: t0)
        try home.log(".claude/projects/outside.jsonl", at: t0)
        let clock = TranscriptClock(home: home.url)
        #expect(look(clock, TranscriptID(harness: "claude", sessionID: "11111111-0000-4000-8000-000000000001")) == nil)
        #expect(look(clock, TranscriptID(harness: "claude", sessionID: "../outside")) == nil)
        #expect(look(clock, TranscriptID(harness: "gemini", sessionID: sid)) == nil)
        #expect(look(TranscriptClock(home: nil), claude) == nil)
    }

    @Test func aCodexRolloutIsFoundByTheIdAtTheEndOfItsName() throws {
        let home = try Home()
        try home.log(".codex/sessions/2027/01/15/rollout-2027-01-15T08-00-00-\(sid).jsonl", at: t0.addingTimeInterval(3))
        #expect(look(TranscriptClock(home: home.url), codex) == t0.addingTimeInterval(3))
    }

    @Test func aCopyThatAppearsLaterEndsTheTimeAtTheNextSearch() throws {
        let home = try Home()
        try home.log(".claude/projects/-work-proj/\(sid).jsonl", at: t0)
        let clock = TranscriptClock(home: home.url)
        #expect(look(clock, claude) == t0)
        try home.log(".claude-personal/projects/-work-proj/\(sid).jsonl", at: t0)
        #expect(look(clock, claude, now: t0.addingTimeInterval(30)) == t0, "the folders are not searched again yet")
        #expect(look(clock, claude, now: t0.addingTimeInterval(TranscriptClock.searchAgainAfter)) == nil)
    }

    @Test func aLogIsNeverOpened() throws {
        let home = try Home()
        let file = try home.log(".claude/projects/-work-proj/\(sid).jsonl", at: t0)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        #expect((try? Data(contentsOf: file)) == nil, "the file cannot be opened")
        #expect(look(TranscriptClock(home: home.url), claude) == t0)
    }
}
