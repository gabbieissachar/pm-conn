import Testing
import Foundation
@testable import ConnReader

/// How a reply's mention of a keyed question is found: the reader page's rules (`setup/transcript-reader/keyrefs.test.js`). The build decides
/// which keys a reply may link and to which reply (`Turn.keyLinks`); this finds the keys in the reply's prose.
@Suite("Native reader: keys a reply names") struct KeyRefsTests {
    static let links = ["E1": "uid-e1", "E3": "uid-e3", "F2": "uid-f2"]
    func found(_ text: String, _ links: [String: String] = KeyRefsTests.links) -> [[String]] {
        let ns = text as NSString
        return KeyRefs.scan(text, links).map { [ns.substring(with: NSRange(location: $0.start, length: $0.end - $0.start)), $0.uid] }
    }

    @Test func everyFormAReminderUsesLinksTheKeysItNames() {
        #expect(found("Your answers to E1-E3 (console theme) are still open.") == [["E1", "uid-e1"], ["E3", "uid-e3"]])
        #expect(found("Answer as E1=a; F2=b.") == [["E1", "uid-e1"], ["F2", "uid-f2"]])
        #expect(found("Open: E1, E3 and F2.") == [["E1", "uid-e1"], ["E3", "uid-e3"], ["F2", "uid-f2"]])
        #expect(found("**E1** is open") == [["E1", "uid-e1"]])
    }

    @Test func aKeyWithNoLinkALongerWordThatEndsLikeAKeyAndAWordThatOnlyLooksLikeOneStayText() {
        #expect(found("E2 and G9 are not asked.").isEmpty)
        #expect(found("HR2, v2, E10 and E1x and xE1 are not the key E1.").map { $0[0] } == ["E1"], "only the one that is a word of its own")
        #expect(found("E123 and E1_ are no keys").isEmpty)
        #expect(found("").isEmpty)
        #expect(found("E1", [:]).isEmpty)
    }

    @Test func aLinkNamesTheReplyThatAskedTheKeyAndNothingElse() {
        #expect(found("E1", ["E1": ""]).isEmpty, "a key the map holds as nothing is no link")
        #expect(found("E1 E1", ["E1": "u"]) == [["E1", "u"], ["E1", "u"]])
    }

    @Test func offsetsAreUTF16SoAKeyAfterAnAccentedWordOrAnEmojiIsFoundWhereItIs() {
        let text = "café 🙂 E3 done"
        let hit = KeyRefs.scan(text, Self.links)
        #expect(hit.count == 1 && (text as NSString).substring(with: NSRange(location: hit[0].start, length: hit[0].end - hit[0].start)) == "E3")
        #expect(found("éE1") == [["E1", "uid-e1"]], "a non-ASCII letter before is not an ASCII word character, as on the page")
    }
}
