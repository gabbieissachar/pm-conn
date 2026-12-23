// Which answers each sheet has sent, so a second tap cannot send the same text again, and the one send in flight (a port of `makeSendOnce`,
// `prototype/sendonce.js`, the answer sheet's own; `sendonce.test.js` is the page's test of it). The hosted copy's `relabel` and `forget`, which
// turn a queued line into a sent one or take a refused one back, have no use here: a send is answered at once. Foundation only: macOS and iOS.
import Foundation

struct SendOnce: Equatable {
    /// What a sheet sent last, and how the sheet reads it: the word on the button ("Sent") and the time.
    struct Record: Equatable {
        var text: String
        var word: String
        var at: String
    }

    private var sent: [String: Record] = [:]
    private var flying = false

    /// Takes the send for `text` on `key`. False when another send is in flight or this exact text already went, so the caller can stop before it asks anything.
    mutating func begin(_ key: String, _ text: String) -> Bool {
        if flying || sentFor(key, text) != nil { return false }
        flying = true
        return true
    }

    var busy: Bool { flying }

    /// The send went through: `word` and `at` are what the sheet shows for it.
    mutating func done(_ key: String, _ text: String, word: String, at: String) {
        flying = false
        sent[key] = Record(text: text, word: word, at: at)
    }

    /// The send failed: it can be tried again at once.
    mutating func failed() { flying = false }

    /// The record when `text` is exactly what `key` sent last; a changed answer has none, so Send is on again.
    func sentFor(_ key: String, _ text: String) -> Record? {
        guard let s = sent[key], s.text == text else { return nil }
        return s
    }
}
