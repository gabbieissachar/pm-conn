// The model's part of the native answer sheet (slice D4, ROADMAP N138): the handler of a click on a reply's "Answer sheet" link (the turn button of slice C4), and
// what the sheet needs of the reader that shows it. The sheet's own state is `AnswerSheetModel` (`let answerSheet` in `ReaderModel.swift`'s slice block); it is
// told of every index the reader reads (`noteIndex`) and closed when another conversation is shown. Foundation and SwiftUI: macOS and iOS.
import SwiftUI

extension ReaderModel {
    /// Called from `setUpSlices()`.
    func setUpAnswerSheet() {
        answerSheet.host = self
        register(turnAction: "sheet") { [weak self] action in self?.openAnswerSheet(action) }
    }

    /// A click on "Answer sheet": the sheet with the link's id, in the conversation on screen. A step's sheet, which sits over the same column, is taken
    /// away first. A link with no id opens nothing. Another machine's sheet is read from and sent to that machine (`AnswerSheetModel`).
    func openAnswerSheet(_ action: TurnAction) {
        guard let id = action.arg else { return }
        closeStep()
        answerSheet.open(id)
    }

    /// Another conversation (or none) is on screen: its sheets are not these.
    func resetAnswerSheet() { answerSheet.close() }
}

extension ReaderModel: AnswerSheetHost {
    public var sheetSource: ReaderSource { source }
    public var sheetBar: MessageBarModel? { bar }
    public var sheetEntry: LiveIndex.Entry? { entry }
    public func copyToPasteboard(_ text: String) { controller.copyText(toPasteboard: text) }
}
