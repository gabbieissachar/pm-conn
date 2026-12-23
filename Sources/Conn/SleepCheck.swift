// `--ui-check` steps for the bottom-bar SleepDisabled status and toggle. Fixture launches use the in-memory runner,
// so this exercises the status bar action path without changing the Mac's power settings or showing an administrator prompt.
// A click on the bar item goes straight to the change (no dialog of Conn's own); the steps call the button's own action, `toggleSleep()`.
import SwiftUI
import ConnCore

@MainActor
enum SleepCheck {
    typealias Report = (String, Bool, String) -> Void
    typealias Wait = (Double) async -> Void

    static func run(model: AppModel, report: Report, wait: Wait) async {
        guard model.config.fixture else {
            print("ui-check: SKIP SleepDisabled status and toggle (requires --fixture)")
            return
        }

        func until(_ timeout: Double = 3, _ done: () -> Bool) async {
            var elapsed = 0.0
            while !done() && elapsed < timeout {
                await wait(0.05)
                elapsed += 0.05
            }
        }

        func shot(_ name: String) async {
            guard let dir = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"] else { return }
            let url = URL(fileURLWithPath: dir).appendingPathComponent(name)
            await wait(0.2)
            await Capture.window(to: url)
            report("fixture screenshot \(name) is saved", FileManager.default.fileExists(atPath: url.path), "path=\(url.path)")
        }

        await model.sleep.refresh()
        report("the bottom bar shows the readable Sleep: allowed state", model.sleep.displayText == "Sleep: allowed",
               "text=\(model.sleep.displayText) raw=\(model.sleep.state.rawLine ?? "nil")")
        report("the Sleep status tooltip keeps the raw SleepDisabled line", model.sleep.tooltip.contains("SleepDisabled 0"),
               "tooltip=\(model.sleep.tooltip)")
        report("the fixture Sleep status uses an in-memory runner", model.sleep.runner is FixtureSleepDisabledRunner,
               "runner=\(String(describing: type(of: model.sleep.runner)))")
        report("the Sleep status tooltip says a click goes straight to Touch ID, and to the password if that does not work",
               model.sleep.route == .touchID && model.sleep.tooltip.contains("A click goes straight to Touch ID") && model.sleep.tooltip.contains("your password"),
               "route=\(model.sleep.route) tooltip=\(model.sleep.tooltip)")
        report("no change has been made yet, so the tooltip names no last change",
               model.sleep.lastChange == nil && !model.sleep.tooltip.contains("last change"),
               "lastChange=\(String(describing: model.sleep.lastChange))")
        await shot("sleep-allowed.png")

        let runner = model.sleep.runner as? FixtureSleepDisabledRunner
        let before = await runner?.recordedRequests() ?? []

        // A click: the bar button's action is one call, `toggleSleep()` (SleepViews.swift), and this calls it. A SwiftUI button is not
        // reachable by an accessibility press in a test launch (its tree is not built without an accessibility client), and no synthesised
        // input is allowed, so the press on the real button is hand check N129. The click must go straight to the privileged call's
        // stand-in, with no dialog of Conn's own in between.
        model.toggleSleep()
        await until { model.sleep.state.isDisabled == true && !model.sleep.isChanging }
        let afterFirst = await runner?.recordedRequests()
        report("toggleSleep() on Sleep: allowed asks the stand-in privileged call for the target true, once",
               afterFirst == before + [true], "requests=\(String(describing: afterFirst))")
        report("the click changes the status to Sleep: disabled",
               model.sleep.state.isDisabled == true && model.sleep.displayText == "Sleep: disabled",
               "text=\(model.sleep.displayText) raw=\(model.sleep.state.rawLine ?? "nil")")
        report("disabled Sleep status warns about the lid and carrying the Mac in a bag",
               model.sleep.tooltip.contains("lid closed") && model.sleep.tooltip.contains("bag"),
               "tooltip=\(model.sleep.tooltip)")
        report("the disabled tooltip says a click allows sleep again, and that it goes straight to Touch ID",
               model.sleep.tooltip.contains("Click to allow sleep again.") && model.sleep.tooltip.contains("A click goes straight to Touch ID"),
               "tooltip=\(model.sleep.tooltip)")
        report("after the change the tooltip says the last change used Touch ID",
               model.sleep.lastChange == .touchID && model.sleep.tooltip.contains("The last change from Conn used Touch ID."),
               "lastChange=\(String(describing: model.sleep.lastChange)) tooltip=\(model.sleep.tooltip)")
        await shot("sleep-disabled.png")

        model.toggleSleep()
        await until { model.sleep.state.isDisabled == false && !model.sleep.isChanging }
        let afterSecond = await runner?.recordedRequests()
        report("toggleSleep() on Sleep: disabled asks the stand-in privileged call for the target false, once",
               afterSecond == before + [true, false], "requests=\(String(describing: afterSecond))")
        report("the second click restores Sleep: allowed", model.sleep.state.isDisabled == false,
               "text=\(model.sleep.displayText) raw=\(model.sleep.state.rawLine ?? "nil")")
    }
}
