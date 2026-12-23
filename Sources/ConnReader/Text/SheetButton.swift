// The "Answer sheet" button of a reply that has an answer sheet (slice C4, ROADMAP N135): the page's link under the asking box, as a reply button
// of the turn (P0's seam, `TurnButtons`). Its argument is the turn's own sheet id (`<8 characters of the session>:<epoch>`), which fits the
// action's argument rules, and its label says whether the ask is still open. Clicking it is the model's `sheet` handler, which opens the native answer
// sheet (slice D4, `ReaderModel+Sheet.swift`) on the Mac and on the iPhone. Foundation only: macOS and iOS.
import Foundation

extension TurnButton {
    /// A reply whose ask is settled (a needs-you verdict with ask state `settled`, the page's `askState(ex) === "settled"`).
    static func isSettled(_ t: Turn) -> Bool { t.verdict == "needs-you" && t.askState == "settled" }

    /// The two entries of the button, one for each label, with exclusive `shows`: a turn has at most one of them.
    static let sheetEntries: [TurnButton] = [
        TurnButton(name: "sheet", part: .sheet, label: { _ in "Answer sheet \u{2192}" }, shows: { !$0.sheet.isEmpty && !isSettled($0) }, argFor: { $0.sheet }, look: { _ in .sheet }),
        TurnButton(name: "sheet", part: .sheet, label: { _ in "Answered \u{00B7} open the answer sheet" }, shows: { !$0.sheet.isEmpty && isSettled($0) }, argFor: { $0.sheet }, look: { _ in .sheetDone }),
    ]

    /// What `TurnButtons.all` takes: on every platform, since the native sheet opens on the iPhone as well.
    static let sheet: [TurnButton] = sheetEntries
}
