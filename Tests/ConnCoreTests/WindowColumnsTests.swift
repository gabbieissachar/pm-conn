import Testing
import ConnCore

/// The columns' least widths, against the narrowest window.
@Suite("Window columns: the narrowest window") struct WindowColumnsTests {
    @Test func theLeastColumnsFitTheNarrowestWindow() {
        for editorWithExplorer in [false, true] {
            // Sidebar and its line, the centre, the handle's line, the Reader column.
            let least = ExplorerLayout.sidebarSpan + WindowColumns.centreMin(editorWithExplorer: editorWithExplorer) + 1 + WindowColumns.readerMin
            #expect(least <= WindowColumns.windowMin, "Explorer \(editorWithExplorer): \(least)")
        }
    }

    @Test func aSqueezedColumnKeepsTheChosenWidthUnlessADragNarrowsIt() {
        func drag(_ new: Double, chosen: Double, drawn: Double) -> Double { WindowColumns.chosenReaderWidth(dragged: new, chosen: chosen, drawn: drawn) }
        // Chosen 900, drawn 328: an upright drag, a small one and a widening one change nothing; a narrowing one does.
        #expect(drag(328, chosen: 900, drawn: 328) == 900)
        #expect(drag(326, chosen: 900, drawn: 328) == 900)
        #expect(drag(600, chosen: 900, drawn: 328) == 900)
        #expect(drag(310, chosen: 900, drawn: 328) == 310)
        // Drawn as chosen: the handle's width is taken as it is.
        #expect(drag(600, chosen: 480, drawn: 480) == 600)
        #expect(drag(300, chosen: 480, drawn: 480) == 300)
        // A drag past the room: the first event beyond it chose 550, the column stays at 528, and the drag goes on to 600.
        #expect(drag(600, chosen: 550, drawn: 528) == 600)
        #expect(drag(540, chosen: 550, drawn: 528) == 550)
    }

    @Test func anEditorWithItsExplorerNeedsRoomForBoth() {
        #expect(WindowColumns.centreMin(editorWithExplorer: false) == 420)
        #expect(WindowColumns.centreMin(editorWithExplorer: true) == 441)
    }
}
