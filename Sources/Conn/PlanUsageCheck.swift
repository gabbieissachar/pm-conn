import AppKit
import SwiftUI
import ConnCore
import ConnReader

@MainActor enum PlanUsageCheck {
    static func run(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        guard model.config.fixture, let win = Capture.mainWindow(), win.toolbar != nil else { print("ui-check: SKIP plan usage (a fixture launch with a toolbar only)"); return }
        let saved = (size: win.contentView?.frame.size ?? NSSize(width: 1500, height: 700), appearance: model.appearance,
                     mode: model.mode, watch: model.watchOn, agent: model.agentViewEnabled, machines: model.machineLines,
                     privacy: model.privacy, focusActive: model.focus.session.isActive,
                     shown: AppModel.defaults.object(forKey: PlanUsageModel.shownKey))
        let wasEnabled = model.planUsage.enabled
        defer {
            if model.focus.session.isActive && !saved.focusActive { model.focus.stopEarly() }
            model.machineLines = saved.machines; model.privacy = saved.privacy; model.appearance = saved.appearance
            model.agentViewEnabled = saved.agent; model.mode = saved.mode; model.watchOn = saved.watch
            win.setContentSize(saved.size)
            model.planUsage.disable()
            if wasEnabled { model.planUsage.enable(source: ScriptedPlanSource([.report(PlanUsageFixtures.mixed(now: Date()))]), windowVisible: { true }) }
            if let shown = saved.shown { AppModel.defaults.set(shown, forKey: PlanUsageModel.shownKey) }
            else { AppModel.defaults.removeObject(forKey: PlanUsageModel.shownKey) }
        }
        model.watchOn = false; model.mode = .herdr; model.agentViewEnabled = false; model.privacy = false; model.machineLines = []
        model.planUsage.disable()
        await wait(1.2)
        let plain = ToolbarCheck.items(win).count
        report("usage is off by default", !model.planUsageItemShown, "plainItems=\(plain)")
        model.planUsage.enable(source: ScriptedPlanSource([.report(PlanUsageFixtures.mixed(now: Date()))]), windowVisible: { true })
        await model.planUsage.awaitRead()
        await wait(1.2)
        let base = ToolbarCheck.items(win)
        let row = model.planUsage.shownRow
        report("fixture usage has a shown account", row != nil, "label=\(row?.label ?? "nil")")
        report("fixture usage has two windows", row?.five != nil && row?.week != nil, "5h=\(row?.five?.percent as Any) week=\(row?.week?.percent as Any)")
        report("fixture usage stays out of a live source", !model.planUsage.usesLiveSource, "usesLiveSource=\(model.planUsage.usesLiveSource)")
        let baselineVisible = base.allSatisfy(\.visible)
        report("one usage item is visible and stays before the five tools", base.count == plain + 1 && baselineVisible && base.suffix(5).allSatisfy { $0.minX >= base[base.count - 6].maxX }, "items=\(base.map(\.text))")
        let widths = Dictionary(uniqueKeysWithValues: PlanUsageShape.allCases.map { ($0, PlanUsageMeasure.width(row, shape: $0)) })
        let up = MachineLine.lines([MachineStatus(id: "sigma", label: "sigma-1", sessions: 1)])
        if !saved.focusActive {
            for width in [1500.0, 1300.0, 1200.0, 1100.0, 1000.0] {
                for focusRunning in [false, true] {
                    if focusRunning { model.focus.start(minutes: 180); await model.focus.settled() }
                    for viewButtons in [2, 3] {
                        model.agentViewEnabled = viewButtons == 3
                        for linked in [false, true] {
                            model.machineLines = linked ? up : []
                            win.setContentSize(NSSize(width: width, height: 700)); await wait(1.2)
                            let all = ToolbarCheck.items(win)
                            let tag = "usage room \(Int(width)) focus=\(focusRunning) views=\(viewButtons) linked=\(linked)"
                            let usageIndex = all.count - 6
                            let usageItem = all.indices.contains(usageIndex) ? all[usageIndex] : nil
                            let machineItem = linked && all.indices.contains(usageIndex - 1) ? all[usageIndex - 1] : nil
                            let view = PlanUsageToolbarItem(model: model.planUsage, windowWidth: width, viewButtons: viewButtons,
                                                            focusRunning: focusRunning, machineLines: model.machineLines)
                            let machineWidths = linked ? [
                                MachineForm.wide: LinkedMachinesLine.measuredWidth(up, form: .wide, narrow: width < MachineLine.wideFrom, spare: MachineLine.spare(windowWidth: width)),
                                .short: LinkedMachinesLine.measuredWidth(up, form: .short, narrow: width < MachineLine.wideFrom, spare: MachineLine.spare(windowWidth: width)),
                                .dot: 24.0
                            ] : nil
                            let free = ToolbarShare.free(windowWidth: width, viewButtons: viewButtons, focusRunning: focusRunning)
                            let expected = ToolbarShare.choose(free: free, windowWidth: width, machine: machineWidths, shapes: widths)
                            let noOverflow = all.allSatisfy(\.visible)
                            let correctWidth = usageItem.map { $0.width >= (widths[view.selectedShape] ?? .infinity) - 2 } == true
                            let correctMachine = !linked || machineItem.map { item in
                                let expectedWidth = machineWidths?[expected.machine ?? .dot] ?? .infinity
                                return abs(item.width - expectedWidth) <= 3 && (expected.machine != .dot || item.width <= 26)
                            } == true
                            report("\(tag): real toolbar keeps the chosen shape and machine form visible", noOverflow && correctWidth && correctMachine,
                                   "shape=\(view.selectedShape) machine=\(expected.machine.map { String(describing: $0) } ?? "none") usage=\(usageItem?.text ?? "missing") linked=\(machineItem?.text ?? "none")")
                        }
                    }
                    if focusRunning { model.focus.stopEarly(); await model.focus.settled() }
                }
            }
        } else { print("ui-check: SKIP plan usage room matrix (Focus was already running)") }
        win.setContentSize(NSSize(width: 1500, height: 700)); model.agentViewEnabled = false; model.machineLines = []; await wait(1.2)
        if let item = ToolbarCheck.items(win).dropLast(5).last {
            let clicked = await ToolbarCheck.click(item, in: win, wait: wait)
            report("widget click opens the other account list", clicked && model.planUsage.listShown, "accounts=\(model.planUsage.rows.count)")
            let closed = await ToolbarCheck.click(item, in: win, wait: wait)
            report("a second widget click closes the list", closed && !model.planUsage.listShown, "shown=\(model.planUsage.listShown)")
        }
        if let other = model.planUsage.rows.dropFirst().first {
            model.planUsage.choose(other.id)
            report("choosing another account remembers and closes the list", model.planUsage.shownID == other.id && !model.planUsage.listShown && AppModel.defaults.string(forKey: PlanUsageModel.shownKey) == other.id, "shown=\(model.planUsage.shownID ?? "nil")")
            model.planUsage.choose("work")
        }
        model.planUsage.disable(); model.planUsage.enable(source: ScriptedPlanSource([.report(PlanUsageFixtures.single(now: Date()))]), windowVisible: { true }); await model.planUsage.awaitRead()
        await wait(1.2)
        let single = ToolbarCheck.items(win)
        var clickedSingle = false
        if let item = single.dropLast(5).last { clickedSingle = await ToolbarCheck.click(item, in: win, wait: wait) }
        report("one account has no picker", !model.planUsage.multi && !model.planUsage.listShown && clickedSingle && single.count == plain + 1, "rows=\(model.planUsage.rows.count) items=\(single.map(\.text))")
        model.planUsage.disable(); model.planUsage.enable(source: ScriptedPlanSource([.failed(PlanFailure(reason: "offline", rateLimited: false))]), windowVisible: { true }); await model.planUsage.awaitRead()
        report("whole read failure says no reading", model.planUsage.shownRow.map { PlanUsageWords.text(PlanUsageWords.parts($0, shape: .full, now: Date())) == "Claude usage: no reading" } == true, "row=\(model.planUsage.shownRow.map { PlanUsageWords.text(PlanUsageWords.parts($0, shape: .full, now: Date())) } ?? "nil")")
        model.planUsage.disable(); model.planUsage.enable(source: ScriptedPlanSource([.report(PlanUsageFixtures.mixed(now: Date()))]), windowVisible: { true }); await model.planUsage.awaitRead()
        let privacy = model.privacy
        model.privacy = true; await wait(1.2)
        report("privacy mode leaves usage visible", ToolbarCheck.items(win).count == plain + 1 && ToolbarCheck.items(win).allSatisfy(\.visible), "items=\(ToolbarCheck.items(win).map(\.text))")
        model.privacy = privacy
        for width in [1500.0, 1300.0, 1200.0, 1100.0, 1000.0] {
            win.setContentSize(NSSize(width: width, height: 700)); await wait(1.2)
            report("usage at \(Int(width)) points does not enter overflow", ToolbarCheck.items(win).allSatisfy(\.visible), "items=\(ToolbarCheck.items(win).map(\.text))")
        }
        if let path = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"] {
            let directory = URL(fileURLWithPath: path, isDirectory: true)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var pictures = 0
            for width in [1500.0, 1200.0, 1000.0] {
                for scheme in [ColorScheme.light, .dark] {
                    let theme = scheme == .dark ? "dark" : "light"
                    model.appearance = scheme
                    model.machineLines = []
                    model.agentViewEnabled = false
                    win.setContentSize(NSSize(width: width, height: 700)); await wait(1.2)
                    let target = directory.appendingPathComponent("plan-usage-current-\(Int(width))-\(theme).png")
                    await Capture.window(to: target, webSnapshots: false)
                    if FileManager.default.fileExists(atPath: target.path) { pictures += 1 }
                }
            }
            if let image = await FocusCheck.render(PlanUsageList(model: model.planUsage), opaque: true), let data = image.rep.representation(using: .png, properties: [:]) {
                try? data.write(to: directory.appendingPathComponent("plan-usage-list-current.png"))
                pictures += 1
            }
            report("plan usage pictures were written", pictures == 7, "pictures=\(pictures)/7 directory=\(directory.lastPathComponent)")
        }
        _ = wait
    }
}
