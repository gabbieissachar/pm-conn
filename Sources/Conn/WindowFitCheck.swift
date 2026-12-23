// `--ui-check` step `window-fit`: with the Reader column shown, the window's content is as wide as the window, so nothing is cut at
// either side. A content wider than its window is centred and cut on both (the sidebar at the left, the Reader column at the right),
// while the toolbar still looks right. Run at a wide window and at the narrowest, with the Reader column at its default width and at
// the widest a drag gives.
//   CONN_UI_CHECK_ONLY=window-fit ./run.sh --fixture --ui-check
import AppKit
import ConnCore

@MainActor
enum WindowFitCheck {
    static func run(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        guard let win = Capture.mainWindow(), let content = win.contentView else {
            print("ui-check: SKIP window fit (no main window)"); return
        }
        let saved = (size: content.frame.size, mode: model.mode, watch: model.watchOn, sidebar: model.sidebarVisible,
                     explorer: model.explorerVisible, showWeb: model.showWeb, webWidth: model.webWidth)
        defer {
            model.webWidth = saved.webWidth; model.showWeb = saved.showWeb; model.explorerVisible = saved.explorer
            model.sidebarVisible = saved.sidebar; model.mode = saved.mode; model.watchOn = saved.watch; win.setContentSize(saved.size)
        }
        model.watchOn = false
        model.sidebarVisible = true
        model.showWeb = true
        let layouts: [(name: String, mode: CenterMode, explorer: Bool)] = [("Herdr client view", .herdr, false), ("Editor view with the Explorer", .editor, true)]
        for layout in layouts {
            model.mode = layout.mode
            model.explorerVisible = layout.explorer
            for chosen in [480.0, 900.0] {
                model.webWidth = CGFloat(chosen)
                for width in [1500.0, WindowColumns.windowMin] {
                    win.setContentSize(NSSize(width: width, height: 700)); await wait(1.0)
                    // The Editor's Reader column steps aside when narrow; shown again by hand it must still fit.
                    if !model.readerShown { model.readerToggle = true; await wait(1.0) }
                    let tag = "window fit (\(layout.name), Reader column \(Int(chosen))) @\(Int(width))"
                    report("\(tag): the content is as wide as the window, with the Reader column shown",
                           model.readerShown && abs(content.frame.width - width) < 1 && abs(model.windowWidth - content.frame.width) < 1,
                           "content=\(Int(model.windowWidth)) window=\(Int(content.frame.width)) readerShown=\(model.readerShown)")
                    report("\(tag): the Reader column's chosen width is kept", model.webWidth == CGFloat(chosen), "webWidth=\(Int(model.webWidth))")
                    if let d = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"] {
                        await Capture.window(to: URL(fileURLWithPath: d).appendingPathComponent("window-fit-\(layout.mode == .editor ? "editor" : "herdr")-\(Int(chosen))-\(Int(width)).png"), webSnapshots: false)
                    }
                }
            }
        }
    }
}
