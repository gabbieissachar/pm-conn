// The terminal view of the embedded Herdr client: SwiftTerm's local-process view with one change, the second layer of the keyboard lock (ROADMAP N5).
//
// The first layer is the event filter in `FallbackTerminalController`, which drops key and mouse events aimed at the view before it sees them. SwiftTerm also feeds hover motion
// to a view from a window monitor of its own (macOS 26), and a monitor that runs before the filter's would send motion reports to the client while the chip says the keyboard is
// locked. So while it is locked this view does not send the reports a terminal makes for the mouse (`ClientMouseReport`). Keys, Conn's own navigation bytes and the terminal's
// replies to Herdr (its capability queries) go through untouched.
import AppKit
import SwiftTerm
import ConnCore

final class ClientTerminalView: LocalProcessTerminalView {
    /// True while the keyboard is locked.
    var dropsMouseReports = true

    override func send(source: TerminalView, data: ArraySlice<UInt8>) {
        if dropsMouseReports, ClientMouseReport.isReport(data) { return }
        super.send(source: source, data: data)
    }
}
