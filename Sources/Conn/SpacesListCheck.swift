// `--ui-check` steps for the sidebar's SPACES list: it shows whole rows or none. Found in review of the 4 pt grid: with rows 2 points shorter a sixth row showed as half a
// line of text under "space 5". The list is drawn on its own for 1 to 8 spaces (and 12 and 24), light and dark, at the sidebar's width and a narrower one, and the pixels
// are read: every row's two lines of text are inside the list, and nothing is drawn in the last 3 points of its bottom edge, where a cut row would show.
// The old layout (a scroll view cut at a height, rows of their own height) is drawn too, so the reading is shown to find a cut row where there is one.
//
//   CONN_UI_CHECK_ONLY=spaces ./run.sh --fixture --ui-check
import SwiftUI
import ConnCore

@MainActor
enum SpacesListCheck {
    private static func workspaces(_ n: Int) -> [Workspace] {
        let states: [AgentState] = [.blocked, .done, .working, .idle, .blocked, .done]
        return (1...n).map { Workspace(id: "w\($0)", label: "space \($0)", number: $0, state: states[($0 - 1) % states.count], tabCount: 4, paneCount: 4) }
    }

    /// The view as pixels, in the given appearance, on the sidebar's own background, with the first layout pass and the scroll view's settling given time.
    private static func render<V: View>(_ view: V, width: CGFloat, dark: Bool) async -> (rep: NSBitmapImageRep, size: CGSize)? {
        let ground = Color(nsColor: .controlBackgroundColor)
        let host = NSHostingView(rootView: AnyView(view.frame(width: width).background(ground).environment(\.colorScheme, dark ? .dark : .light).ignoresSafeArea()))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        // Sized on its own, then put in a window of its own that is never ordered onto a screen (in the main window it would also draw the title bar's separator line
        // and count its inset), and given time to lay out and settle.
        let size = host.fittingSize
        let own = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: true)
        own.isReleasedWhenClosed = false
        own.appearance = host.appearance
        own.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        try? await Task.sleep(nanoseconds: 350_000_000)
        host.layoutSubtreeIfNeeded()
        guard size.width > 0, size.height > 0,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)
        return (rep, size)
    }

    struct Reading {
        /// Rows of pixels that hold text, grouped into lines: (first y, last y) in points from the top.
        var lines: [(top: Double, bottom: Double)] = []
        /// Whether anything is drawn within the last 3 points of the bottom edge.
        var inkAtBottomEdge = false
        var height: Double = 0
    }

    /// Reads the label column (from 34 points in, clear of the state glyph) for lines of text, and the whole width of the last 3 points for any ink.
    private static func readLines(_ rep: NSBitmapImageRep, _ size: CGSize) -> Reading? {
        guard let px = StarredBarCheck.Pixels(rep) else { return nil }
        let scale = Double(px.width) / Double(size.width)
        let bg = px.rgb(px.width - 3, 2)
        func ink(_ x: Int, _ y: Int) -> Bool {
            let c = px.rgb(x, y)
            return abs(c[0] - bg[0]) + abs(c[1] - bg[1]) + abs(c[2] - bg[2]) > 0.30
        }
        var r = Reading(); r.height = Double(size.height)
        var start: Int?
        let x0 = Int(34 * scale), x1 = px.width - Int(12 * scale)
        for y in 0..<px.height {
            let on = (x0..<x1).contains { ink($0, y) }
            if on, start == nil { start = y }
            if !on, let s = start { r.lines.append((Double(s) / scale, Double(y) / scale)); start = nil }
        }
        if let s = start { r.lines.append((Double(s) / scale, Double(px.height) / scale)) }
        let edge = Int(3 * scale)
        r.inkAtBottomEdge = ((px.height - edge)..<px.height).contains { y in (0..<px.width).contains { ink($0, y) } }
        return r
    }

    /// The layout before the fix: rows of their own height in a scroll view that is cut at a height.
    private struct OldLayout: View {
        let workspaces: [Workspace]
        var body: some View {
            ScrollView {
                LazyVStack(spacing: 1) {
                    ForEach(workspaces) { w in
                        SidebarRow(selected: false, action: {}) {
                            StateGlyph(state: w.state, size: 11)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(w.label).font(.system(size: 13, weight: .medium)).lineLimit(1)
                                Text("\(w.tabCount) tabs").font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                    }
                }
                .padding(.horizontal, 4)
            }
            .frame(maxHeight: 211)     // the section's 236 points minus its header: what the list was given before
        }
    }

    static func run(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        let shots = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"].map { URL(fileURLWithPath: $0) }
        func png(_ name: String, _ rep: NSBitmapImageRep) {
            guard let d = shots, let data = rep.representation(using: .png, properties: [:]) else { return }
            try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            try? data.write(to: d.appendingPathComponent(name))
        }
        guard Capture.mainWindow() != nil else { report("the SPACES list can be drawn", false, "no main window"); return }

        var failures: [String] = []
        var checked = 0
        for dark in [false, true] {
            for width in [250.0, 200.0] {
                for n in [1, 2, 3, 4, 5, 6, 7, 8, 12, 24] {
                    let ws = workspaces(n)
                    guard let r = await render(SpacesList(workspaces: ws, selectedID: nil, privacy: false, open: { _ in }), width: width, dark: dark), let read = readLines(r.rep, r.size) else {
                        failures.append("\(n) spaces, \(Int(width)) wide, \(dark ? "dark" : "light"): not drawn"); continue
                    }
                    checked += 1
                    let fit = SidebarLayout.spacesList(count: n)
                    let wantLines = fit.rows * 2
                    let first = read.lines.first?.top ?? -1, last = read.lines.last?.bottom ?? -1
                    let whole = abs(Double(r.size.height) - fit.height) < 0.5 && read.lines.count == wantLines && first > 0 && last < read.height - 3 && !read.inkAtBottomEdge
                    if !whole { failures.append("\(n) spaces, \(Int(width)) wide, \(dark ? "dark" : "light"): height \(r.size.height) want \(fit.height), \(read.lines.count) text lines want \(wantLines), ink at bottom edge \(read.inkAtBottomEdge)") }
                    if n == 6, width == 250 { png("spaces-6-\(dark ? "dark" : "light").png", r.rep) }
                }
            }
        }
        report("the SPACES list shows whole rows only: 1 to 8, 12 and 24 spaces, light and dark, at 250 and 200 points wide: every row's two text lines are inside the list and nothing is drawn at its bottom edge (\(checked) drawings)",
               failures.isEmpty && checked == 40, "failures=\(failures.prefix(4))")

        // The reading finds a cut row in the old layout (so that a pass above means something).
        var cutCount = 0
        var notes: [String] = []
        for n in [6, 7, 8] {
            if let r = await render(OldLayout(workspaces: workspaces(n)), width: 250, dark: false), let read = readLines(r.rep, r.size) {
                if n == 6 { png("spaces-6-old-layout.png", r.rep) }
                // 5 whole rows are 10 lines; a cut sixth row adds a line (it showed half a line of text), or ink at the edge
                if read.lines.count > 10 || read.inkAtBottomEdge { cutCount += 1 }
                notes.append("\(n): \(read.lines.count) lines, edge ink \(read.inkAtBottomEdge), height \(Int(r.size.height))")
            }
        }
        report("the same reading finds a row cut through at the bottom edge in the old layout (6, 7 and 8 spaces)", cutCount == 3, "\(notes)")

        // The list in the window: the scroll view of the sidebar's SPACES section is as tall as the rule says, and the section stays inside its 236 points.
        let savedSidebar = model.sidebarVisible, savedMode = model.mode
        defer { model.sidebarVisible = savedSidebar; model.mode = savedMode }
        model.sidebarVisible = true; model.watchOn = false
        if let w = Capture.mainWindow() { w.setContentSize(NSSize(width: 1500, height: 900)) }
        await wait(1.0)
        var found: [NSScrollView] = []
        func collect(_ v: NSView) { if let sv = v as? NSScrollView { found.append(sv) }; v.subviews.forEach(collect) }
        if let content = Capture.mainWindow()?.contentView { collect(content) }
        let inSidebar = found.map { (sv: $0, f: $0.convert($0.bounds, to: nil)) }.filter { $0.f.minX < 5 && abs($0.f.width - 250) < 6 }.sorted { $0.f.maxY > $1.f.maxY }
        let n = model.snapshot.workspaces.count
        let fit = SidebarLayout.spacesList(count: n)
        let top = inSidebar.first?.f
        report("the sidebar's SPACES list in the window is \(Int(fit.height)) points tall (\(fit.rows) whole rows of \(n) spaces) and its section is inside 236 points",
               top != nil && abs(Double(top!.height) - fit.height) < 0.5 && 25 + fit.height + 4 <= 236,
               "scroll views in the sidebar=\(inSidebar.count) top height=\(top.map { Int($0.height) } ?? -1) rule=\(fit.height) spaces=\(n)")
    }
}
