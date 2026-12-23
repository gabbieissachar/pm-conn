import Testing
import Foundation
@testable import ConnCore

/// The net under a recording of Herdr traffic (`RecordingScrub`): a made-up identity, never the real one.
@Suite("Recording scrub") struct RecordingScrubTests {
    private let id = RecordingScrub.Identity(login: "tester9", host: "buildbox.local", home: "/Users/tester9")

    @Test func findsEachKindOnceAndNeverReturnsTheText() {
        let text = "cwd /Users/tester9/work, user TESTER9 on BuildBox: again tester9"
        #expect(RecordingScrub.findings(in: text, identity: id) == ["home folder", "login name", "host name"])
        #expect(RecordingScrub.findings(in: "a fixed lab script, nothing else", identity: id).isEmpty)
        #expect(!RecordingScrub.findings(in: text, identity: id).joined().contains("tester9"))
    }

    @Test func aFrameThatNamesSomeoneIsFoundThroughItsBase64() {
        let frame = TerminalFrame(full: true, width: 40, height: 3, seq: 1, bytes: Array("\u{1b}[2Jtester9@buildbox ~ %".utf8))
        let line = FrameCodec.encode(frame)
        #expect(!String(decoding: line, as: UTF8.self).contains("tester9"))                 // hidden from a plain text search
        #expect(RecordingScrub.findings(inStreamLine: line, identity: id) == ["login name", "host name"])
        let clean = FrameCodec.encode(TerminalFrame(full: true, width: 40, height: 3, seq: 1, bytes: Array("\u{1b}[2Jlab line".utf8)))
        #expect(RecordingScrub.findings(inStreamLine: clean, identity: id).isEmpty)
    }

    @Test func scrubbingReplacesTheHomeFolderTheLoginAndTheHostWithNeutralWords() {
        let json = #"{"cwd":"/Users/tester9/work","title":"tester9@buildbox.local: ~"}"#
        let out = RecordingScrub.scrubbed(json, identity: id)
        #expect(out == #"{"cwd":"/lab/home/work","title":"lab@lab-host: ~"}"#)
        #expect(RecordingScrub.findings(in: out, identity: id).isEmpty)
        #expect((try? JSONSerialization.jsonObject(with: Data(out.utf8))) != nil)         // still the same shape of JSON
    }

    @Test func theTemporaryFolderOfThisMacIsReplacedToo() {
        let json = #"{"cwd":"/private/var/folders/ab/cd1234_xyz/T/conn-stream-lab.AbC123","other":"/var/folders/ef/gh5678/T/x"}"#
        #expect(RecordingScrub.scrubbed(json, identity: id) == #"{"cwd":"/lab/tmp/conn-stream-lab.AbC123","other":"/lab/tmp/x"}"#)
    }

    @Test func aTooShortValueIsNotSearchedFor() {
        let short = RecordingScrub.Identity(login: "al", host: "x", home: "/")
        #expect(RecordingScrub.findings(in: "al x / alpha", identity: short).isEmpty)
        #expect(RecordingScrub.scrubbed("al x / alpha", identity: short) == "al x / alpha")
    }
}
