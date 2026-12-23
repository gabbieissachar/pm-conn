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
        let widths = Dictionary(uniqueKeysWithValues: PlanUsageShape.allCases.map { ($0, PlanUsageMeasure.width(row, shape: $0, multi: model.planUsage.multi)) })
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
                            let drawn = Double(NSHostingView(rootView: view).fittingSize.width)
                            let correctWidth = usageItem.map { abs(Double($0.width) - drawn) <= 3 } == true
                            let correctMachine = !linked || machineItem.map { item in
                                let expectedWidth = machineWidths?[expected.machine ?? .dot] ?? .infinity
                                return abs(item.width - expectedWidth) <= 3 && (expected.machine != .dot || item.width <= 26)
                            } == true
                            // Neither item draws over its neighbour.
                            let nextItem = all.indices.contains(usageIndex + 1) ? all[usageIndex + 1] : nil
                            let apart = usageItem.flatMap { usage in nextItem.map { usage.maxX <= $0.minX + 0.5 && (machineItem.map { $0.maxX <= usage.minX + 0.5 } ?? true) } } == true
                            report("\(tag): real toolbar keeps the chosen shape and machine form visible", noOverflow && correctWidth && correctMachine && apart,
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
        if !saved.focusActive { await drawnWhole(model: model, win: win, report: report, wait: wait) }
        if !saved.focusActive { await longestWords(model: model, win: win, report: report, wait: wait) }
        _ = wait
    }

    /// The real toolbar with a machine line, accounts that do not have the same windows and reads that stay open. The usage item is as wide as what it
    /// draws, so no figure is cut to "…", and the machine line has the form the two were planned with. The window gets narrower and then
    /// wider again, because the toolbar once kept an item's old width when only the item's shape changed.
    private static func drawnWhole(model: AppModel, win: NSWindow, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        let shots = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        model.agentViewEnabled = false; model.privacy = false; model.appearance = .light
        model.machineLines = MachineLine.lines([MachineStatus(id: "sigma", label: "sigma-1", sessions: 9)])
        for (shown, alone) in [("second", false), ("second", true), ("team", false)] {
            model.planUsage.disable()
            AppModel.defaults.removeObject(forKey: PlanUsageModel.shownKey)
            let all = PlanUsageFixtures.uneven(now: Date()).accounts
            let accounts = all.filter { $0.id == shown } + (alone ? [] : all.filter { $0.id != shown })
            let source = HeldPlanSource(.report(PlanReport(accounts: accounts, receivedAt: Date())))
            func measure(_ state: String, _ width: Double, picture: Bool = false) async {
                await wait(1.0)
                let items = ToolbarCheck.items(win)
                let usage = items.dropLast(5).last, line = items.dropLast(6).last, next = items.dropLast(4).last
                let view = PlanUsageToolbarItem(model: model.planUsage, windowWidth: width, viewButtons: model.viewPolicy.modes.count,
                                                focusRunning: false, machineLines: model.machineLines)
                let drawn = Double(NSHostingView(rootView: view).fittingSize.width)
                let planned = LinkedMachinesLine.measuredWidth(model.machineLines, form: view.machineForm, narrow: width < MachineLine.wideFrom, spare: MachineLine.spare(windowWidth: width))
                let tag = "usage whole \(shown) \(alone ? "alone" : "among others") \(Int(width)) \(state)"
                let said = "item=\(usage.map { String(format: "%.1f", Double($0.width)) } ?? "missing") drawn=\(String(format: "%.1f", drawn)) shape=\(view.selectedShape) line=\(line.map { String(format: "%.1f", Double($0.width)) } ?? "missing") planned=\(String(format: "%.1f", planned)) machine=\(view.machineForm)"
                report("\(tag): the item is as wide as what it draws and is in the bar", usage.map { abs(Double($0.width) - drawn) <= 3 } == true && items.allSatisfy(\.visible), said)
                report("\(tag): the machine line has the form it was planned with", line.map { abs(Double($0.width) - planned) <= 3 } == true, said)
                let apart = line.flatMap { line in usage.flatMap { usage in next.map { line.maxX <= usage.minX + 0.5 && usage.maxX <= $0.minX + 0.5 } } } == true
                report("\(tag): neither item draws over its neighbour", apart, "line=\(line?.text ?? "missing") usage=\(usage?.text ?? "missing") next=\(next?.text ?? "missing")")
                if picture, let shots {
                    await Capture.window(to: shots.appendingPathComponent("whole-\(shown)-\(alone ? "alone" : "multi")-\(Int(width))-\(state.replacingOccurrences(of: " ", with: "-")).png"), webSnapshots: false)
                }
            }
            win.setContentSize(NSSize(width: 1500, height: 700))
            model.planUsage.enable(source: source, windowVisible: { true })
            await measure("first read", 1500)
            source.release(); await model.planUsage.awaitRead()
            await measure("read", 1500, picture: true)
            model.planUsage.readNow()
            await measure("reading again", 1500, picture: true)
            source.release(); await model.planUsage.awaitRead()
            await measure("read again", 1500)
            for width in [1300.0, 1200.0, 1100.0, 1000.0, 1100.0, 1200.0, 1300.0, 1500.0] {
                win.setContentSize(NSSize(width: width, height: 700))
                await measure("idle", width, picture: width == 1000 || width == 1300)
                model.planUsage.readNow()
                await measure("reading", width, picture: width == 1000)
                source.release(); await model.planUsage.awaitRead()
            }
        }
        // Choosing another account changes what there is room for, and nothing else in the window changes with it.
        win.setContentSize(NSSize(width: 1300, height: 700)); await wait(1.0)
        for id in ["second", "team", "second"] {
            model.planUsage.choose(id); await wait(1.0)
            let items = ToolbarCheck.items(win)
            let usage = items.dropLast(5).last, line = items.dropLast(6).last
            let view = PlanUsageToolbarItem(model: model.planUsage, windowWidth: 1300, viewButtons: model.viewPolicy.modes.count, focusRunning: false, machineLines: model.machineLines)
            let drawn = Double(NSHostingView(rootView: view).fittingSize.width)
            let planned = LinkedMachinesLine.measuredWidth(model.machineLines, form: view.machineForm, narrow: false, spare: MachineLine.spare(windowWidth: 1300))
            report("usage chose \(id): both items follow", usage.map { abs(Double($0.width) - drawn) <= 3 } == true && line.map { abs(Double($0.width) - planned) <= 3 } == true && items.allSatisfy(\.visible),
                   "item=\(usage.map { String(format: "%.1f", Double($0.width)) } ?? "missing") drawn=\(String(format: "%.1f", drawn)) line=\(line.map { String(format: "%.1f", Double($0.width)) } ?? "missing") planned=\(String(format: "%.1f", planned)) machine=\(view.machineForm)")
        }
    }

    /// The states with the longest words in the narrowest toolbar: a window of 1,000 pt, Focus running, three view buttons and a machine line.
    /// No shape may fit there; the item must still be in the bar and draw over nothing.
    private static func longestWords(model: AppModel, win: NSWindow, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        let shots = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        let now = Date()
        func account(_ id: String, five: Double, week: Double) -> PlanAccount {
            PlanAccount(id: id, label: id, primary: false, five: PlanWindow(kind: .fiveHour, percentUsed: five, resetsAt: now.addingTimeInterval(3600)),
                        week: PlanWindow(kind: .week, percentUsed: week, resetsAt: now.addingTimeInterval(3 * 86400)), readAt: now)
        }
        let limit = PlanReport(accounts: [account("team", five: 42, week: 100), account("other", five: 10, week: 10)], receivedAt: now)
        let failed = PlanReadOutcome.failed(PlanFailure(reason: "offline", rateLimited: false))
        let states: [(String, [PlanReadOutcome])] = [("limit", [.report(limit)]), ("old", [.report(PlanUsageFixtures.mixed(now: now)), failed]), ("unread", [failed])]
        model.privacy = false; model.appearance = .light; model.agentViewEnabled = true
        model.machineLines = MachineLine.lines([MachineStatus(id: "sigma", label: "sigma-1", sessions: 9)])
        model.focus.start(minutes: 180); await model.focus.settled()
        win.setContentSize(NSSize(width: 1000, height: 700))
        for (name, script) in states {
            model.planUsage.disable()
            AppModel.defaults.removeObject(forKey: PlanUsageModel.shownKey)
            model.planUsage.enable(source: ScriptedPlanSource(script), windowVisible: { true })
            await model.planUsage.awaitRead()
            if script.count > 1 { model.planUsage.readNow(); await model.planUsage.awaitRead() }
            await wait(1.2)
            let items = ToolbarCheck.items(win)
            let usage = items.dropLast(5).last, line = items.dropLast(6).last, next = items.dropLast(4).last, before = items.dropLast(7).last
            let view = PlanUsageToolbarItem(model: model.planUsage, windowWidth: 1000, viewButtons: model.viewPolicy.modes.count, focusRunning: true, machineLines: model.machineLines)
            let drawn = Double(NSHostingView(rootView: view).fittingSize.width)
            let apart = before.flatMap { before in line.flatMap { line in usage.flatMap { usage in next.map {
                before.maxX <= line.minX + 0.5 && line.maxX <= usage.minX + 0.5 && usage.maxX <= $0.minX + 0.5 } } } } == true
            report("usage longest words, \(name): the item is whole, in the bar and over nothing", usage.map { abs(Double($0.width) - drawn) <= 3 } == true && items.allSatisfy(\.visible) && apart,
                   "drawn=\(String(format: "%.1f", drawn)) shape=\(view.selectedShape) machine=\(view.machineForm) items=\(items.map(\.text))")
            if let shots { await Capture.window(to: shots.appendingPathComponent("longest-\(name).png"), webSnapshots: false) }
        }
        model.focus.stopEarly(); await model.focus.settled()
        model.agentViewEnabled = false
    }
}
