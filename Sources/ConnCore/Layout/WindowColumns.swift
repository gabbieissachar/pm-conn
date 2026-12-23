// The least width of each column of the main window (MainView). Together they must fit the narrowest window: a row wider than its
// window is centred, so the sidebar and the Reader column are both cut at the edges.
import Foundation

public enum WindowColumns {
    /// The narrowest window (`App.swift`).
    public static let windowMin = 1000.0
    /// The centre column: the Herdr client, the Agent view, the Editor or Watch.
    public static let centreMin = 420.0
    /// The Reader column, and the narrowest its handle drags it to (`ColumnHandle`).
    public static let readerMin = 300.0

    /// The centre's least width. An Editor with its Explorer needs both of them and the line between.
    public static func centreMin(editorWithExplorer: Bool) -> Double {
        editorWithExplorer ? max(centreMin, ExplorerLayout.minWidth + 1 + editorMin) : centreMin
    }

    /// The chosen Reader width after its handle says `new`. A column drawn narrower than chosen, for lack of room, keeps the
    /// choice unless the drag narrows it, and takes a wider one still: a small or upright drag must not overwrite the wider width,
    /// and a drag past the room stores how far it went, however its events are spaced.
    public static func chosenReaderWidth(dragged new: Double, chosen: Double, drawn: Double) -> Double {
        drawn < chosen - 1 && new > drawn - 4 ? max(chosen, new) : new
    }

    /// The Editor column beside the Explorer (`EditorArea`).
    public static let editorMin = 280.0
}
