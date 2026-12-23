// `--ui-check` step `machine-line` (fixture only): the toolbar has no linked-machines item until there is a line, one item left of the
// five tools when there is, and nothing goes to the overflow menu. With `CONN_UI_CHECK_SHOT_DIR` it writes the window, light and dark.
//   CONN_UI_CHECK_ONLY=machine-line ./run.sh --fixture --ui-check
import AppKit
import ConnCore
import ConnReader

@MainActor
enum MachineLineCheck {
    static func run(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        guard model.config.fixture, let win = Capture.mainWindow(), win.toolbar != nil else {
            print("ui-check: SKIP linked machines line (a fixture launch with a toolbar only)"); return
        }
        let saved = (size: win.contentView?.frame.size ?? NSSize(width: 1500, height: 900), appearance: model.appearance, mode: model.mode, watch: model.watchOn)
        defer { model.machineLines = []; model.appearance = saved.appearance; model.mode = saved.mode; model.watchOn = saved.watch; win.setContentSize(saved.size) }
        model.watchOn = false
        model.mode = .herdr
        let up = MachineStatus(id: "sigma", label: "sigma-1", sessions: 1)
        let down = MachineStatus(id: "sigma", label: "sigma-1", status: .down, since: 1_797_000_000, listedAt: 1_797_000_000, sessions: 2)
        let update = MachineStatus(id: "sigma", label: "sigma-1", status: .needsUpdate, mine: .init(api: 2), theirs: .init(api: 1))
        // Names longer than the room: the words must still fit.
        let long = MachineStatus(id: "sigma", label: "build-server-in-the-office-01", status: .down, since: 1_797_000_000)
        let wide = MachineStatus(id: "mbp", label: "WWWWWWWWWWWWWWWWWWWWWWWW", status: .needsUpdate, mine: .init(api: 2), theirs: .init(api: 1))
        let states: [(name: String, machines: [MachineStatus])] = [
            ("up", [up]), ("down", [down]), ("update", [update]),
            ("pair", [up, MachineStatus(id: "mbp", label: "macbook", sessions: 2)]),
            ("two", [down, MachineStatus(id: "mbp", label: "macbook", status: .needsUpdate, mine: .init(api: 2), theirs: .init(api: 1))]),
            ("long", [long]), ("longtwo", [long, wide]),
        ]
        var plain = 0
        // 1200 is the narrowest window with the wide words.
        for width in [1500.0, 1200.0, 1000.0] {
            win.setContentSize(NSSize(width: width, height: 700))
            model.machineLines = []
            await wait(1.2)
            let before = ToolbarCheck.items(win)
            plain = before.count
            for state in states {
                let lines = MachineLine.lines(state.machines)
                model.showMachineLines(lines)
                await wait(1.2)
                let all = ToolbarCheck.items(win)
                let tag = "linked machines (\(state.name)) @\(Int(width))"
                let tools = all.suffix(5)
                let item = all.count == before.count + 1 && all.count > 5 ? all[all.count - 6] : nil
                report("\(tag): one more toolbar item, just left of the five tools, and nothing in the overflow menu",
                       item.map { i in i.visible && tools.allSatisfy { $0.minX >= i.maxX } } == true && all.allSatisfy(\.visible),
                       "before=\(before.count) items=\(all.map(\.text))")
                // An item narrower than its words has cut them.
                let words = LinkedMachinesLine.words(lines, narrow: width < MachineLine.wideFrom, spare: MachineLine.spare(windowWidth: width))
                let font = NSFont.systemFont(ofSize: 12, weight: lines.contains { $0.tone == .bad } ? .semibold : .regular)
                // The words plus the dot, its gap and the side padding, less 2 for rounding.
                let needs = (words as NSString).size(withAttributes: [.font: font]).width + 8 + Space.xs + 2 * Space.sm - 2
                report("\(tag): the words are not cut", item.map { $0.maxX - $0.minX >= needs } == true,
                       "needs=\(Int(needs)) has=\(Int(item.map { $0.maxX - $0.minX } ?? 0)) words=\(words)")
                guard let dir = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"] else { continue }
                for dark in [false, true] {
                    model.appearance = dark ? .dark : .light
                    await wait(0.8)
                    await Capture.window(to: URL(fileURLWithPath: dir).appendingPathComponent("machine-line-\(state.name)-\(Int(width))-\(dark ? "dark" : "light").png"), webSnapshots: false)
                }
            }
        }
        model.showMachineLines(MachineLine.lines([up]))
        let privacy = model.privacy
        model.privacy = true
        await wait(1.2)
        report("linked machines: privacy mode takes the item off the toolbar", ToolbarCheck.items(win).count == plain, "items=\(ToolbarCheck.items(win).map(\.text))")
        model.privacy = privacy
        model.machineLines = []
        await wait(1.2)
        let without = ToolbarCheck.items(win)
        report("linked machines: with no line the toolbar has no item for it", without.count == plain, "items=\(without.map(\.text))")
    }
}
