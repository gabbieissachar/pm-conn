import Testing
import Foundation
@testable import ConnReader

@Suite("Message bar: the send rules and the pointer") struct SendRulesTests {
    @Test func theRouteLimitsAreTheReaders() {
        #expect(SendRules.problem("") == .empty && SendRules.problem("  \n ") == .empty)
        #expect(SendRules.problem("", hasImages: true) == nil, "photos may go with no words")
        #expect(SendRules.problem(String(repeating: "a", count: 4000)) == nil)
        #expect(SendRules.problem(String(repeating: "a", count: 4001)) == .tooLong)
        #expect(SendRules.problem("-rf") == .leadingDash && SendRules.problem("  - item") == .leadingDash, "the route trims first, then reads the dash")
        #expect(SendRules.problem("a\u{0007}b") == .controlCharacters && SendRules.problem("a\u{007f}") == .controlCharacters && SendRules.problem("a\u{001b}[0m") == .controlCharacters)
        #expect(SendRules.problem("a\tb\nc\r\nd") == nil, "a tab and new lines are allowed")
        #expect(SendRules.Problem.tooLong.plain == "The message is over 4000 characters.")
        #expect(SendRules.Problem.empty.plain == "Write a message first.")
    }

    @Test func aSlashMessageGoesAloneWithoutThePointer() {
        #expect(SendRules.isCommand("/clear") && SendRules.isCommand("  /compact now") && !SendRules.isCommand("see /clear"))
        #expect(SendRules.outgoing(pointer: "Re your reply: ", typed: "/clear") == "/clear")
        #expect(SendRules.outgoing(pointer: "Re your reply: ", typed: "  yes\r\n") == "Re your reply: yes")
    }

    @Test func theSixCommandsAskAndNothingElseDoes() {
        for c in ["/clear", "/exit", "/quit", "/compact", "/logout", "/rewind"] { #expect(SessionCommand.of(c)?.command == c && SessionCommand.of(c + " now")?.command == c, "\(c)") }
        for t in ["/bearings", "/clearall", "/compactify", "clear", "/skill-x go", ""] { #expect(SessionCommand.of(t) == nil, "\(t)") }
        #expect(CommandAsk.words(name: "Atlas", text: "/clear") == "Send /clear to Atlas? It starts that session over. Press Confirm, or Keep to leave it.")
    }
}

@Suite("Message bar: pointers") struct PointerTests {
    static let utc = TimeZone(identifier: "UTC")!
    /// 2026-12-15 14:02:00 UTC and the day after, as "now".
    static let at: Double = 1_797_343_320
    static let sameDay = Date(timeIntervalSince1970: at + 3600)
    static let nextDay = Date(timeIntervalSince1970: at + 86_400 + 3600)

    @Test func aReplyIsNamedByItsTimeAndOpeningWords() {
        let p = BarPointer.reply(at: Self.at, reply: "## Plan\n\nWe ship **Friday**.", now: Self.sameDay, timeZone: Self.utc)
        #expect(p == "Re your reply at 14:02 (\"Plan\"): ")
        let day = BarPointer.reply(at: Self.at, reply: "- 1) first thing", now: Self.nextDay, timeZone: Self.utc)
        #expect(day == "Re your reply at Tue 15 Dec 14:02 (\"first thing\"): ")
        #expect(BarPointer.reply(at: nil, reply: "Hello", now: Self.sameDay, timeZone: Self.utc) == "Re your reply (\"Hello\"): ", "no time: named by its words alone")
    }

    @Test func aPassageIsQuotedAndShellCharactersAreDropped() {
        let p = BarPointer.reply(at: Self.at, reply: "Run `ls $HOME \\n`", passage: "the part\n  with $x and `y`", now: Self.sameDay, timeZone: Self.utc)
        #expect(p == "Re your reply at 14:02 (\"Run ls HOME n\"), the part \"the part with x and y\": ")
        #expect(!p.contains("$") && !p.contains("`") && !p.contains("\\"))
    }

    @Test func quotesAreClippedWithAnEllipsis() {
        let long = String(repeating: "word ", count: 40)
        let p = BarPointer.reply(at: Self.at, reply: long, now: Self.sameDay, timeZone: Self.utc)
        let quoted = p.split(separator: "\"")[1]
        #expect(quoted.count == 60 && quoted.hasSuffix("\u{2026}"))
        #expect(BarPointer.clip("short", 10) == "short")
    }

    @Test func aQuoteIsCountedAsThePageCountsItAndNeverEndsInHalfACharacter() {
        let face = "\u{1F642}"  // two UTF-16 units, one character
        let fits = "a" + String(repeating: face, count: 29)  // 59 units
        #expect(BarPointer.clip(fits, 60) == fits)
        // 80 units: the 59th is the first half of the thirtieth face, which is left out whole (the page would send half of it).
        #expect(BarPointer.clip(String(repeating: face, count: 40), 60) == String(repeating: face, count: 29) + "\u{2026}")
    }

    @Test func aReplyTheSessionNoLongerHoldsGivesWhatItAskedOrItsStart() {
        let asked = BarPointer.reply(at: Self.at, reply: "Which?\nOr that?", unheld: true, asks: ["Which one?", "Or *that*?"], now: Self.sameDay, timeZone: Self.utc)
        #expect(asked == "Re your reply at 14:02 (\"Which?\"), which asked: \"Which one? / Or that?\": ")
        let began = BarPointer.reply(at: Self.at, reply: "# Title\nbody _text_", unheld: true, now: Self.sameDay, timeZone: Self.utc)
        #expect(began == "Re your reply at 14:02, which began: \"Title\nbody text\": ".replacingOccurrences(of: "\n", with: " "))
    }

    @Test func aStepIsNamedByItsKindAndSummary() {
        #expect(BarPointer.step(at: Self.at, kind: "Ran", summary: "git status $(x)", timeZone: Self.utc) == "Re your step at 14:02 (Ran \"git status (x)\"): ")
        #expect(BarPointer.step(at: nil, kind: "Tool", summary: "", timeZone: Self.utc) == "Re your step (Tool \"\"): ")
        let s = BarPointer.step(at: Self.at, kind: "Edited", summary: String(repeating: "x", count: 200), timeZone: Self.utc)
        #expect(s.contains(String(repeating: "x", count: 79) + "\u{2026}"))
    }
}
