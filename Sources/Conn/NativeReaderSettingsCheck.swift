// `--ui-check` steps for the Reader section of Settings (README "The native reader": the Settings switches), a `NativeReaderChecks` entry:
//   CONN_UI_CHECK_ONLY=native-reader-settings CONN_TEST_DEFAULTS=<id> ./run.sh --fixture --ui-check    these steps alone (also part of the full run)
//   CONN_UI_CHECK_SHOT_DIR=DIR                                                                          also writes the section, light and dark, with a relaunch pending
// The Settings scene does not open in a background launch, so the section is hosted alone in a `Form` in a window of its own that is never shown.
// SwiftUI gives the two switches as AppKit controls (`NSSwitch`), which are found and pressed with `performClick`: a press runs the real binding. It draws its Button itself, with no
// AppKit control to find or press (Test notes), so the Relaunch Conn row is seen by the height it adds to the section, and its press is the model call the button makes; the real press
// is part of hand check N189. Everything is written to the launch's own test domain, and what the check changed is put back. A fake relauncher stands in for the real one: nothing
// quits and nothing reopens. The real one is asked once, to show that a scripted launch refuses it.
import SwiftUI
import AppKit
import ConnCore

@MainActor
enum NativeReaderSettingsCheck {
    /// Counts the relaunches it was asked for and answers what it was told; it never quits anything.
    final class FakeRelauncher: AppRelauncher {
        var calls = 0
        var answer: RelaunchResult = .started
        func relaunch() -> RelaunchResult { calls += 1; return answer }
    }

    /// The section alone in a window nobody sees, at Settings' width.
    @MainActor private final class Host {
        let window: NSWindow
        let hosting: NSHostingView<AnyView>
        init(settings: ReaderSettings, model: AppModel, dark: Bool, height: CGFloat = 380) {
            let view = Form { ReaderSettingsSection(settings: settings) }.formStyle(.grouped).frame(width: 520, height: height).environmentObject(model)
            hosting = NSHostingView(rootView: AnyView(view))
            window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 520, height: height), styleMask: [.titled], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = hosting
            window.orderFront(nil)
        }
        /// The switches, top first.
        var switches: [NSSwitch] { NativeReaderSettingsCheck.descendants(of: hosting).compactMap { $0 as? NSSwitch }.sorted { top($0) > top($1) } }
        private func top(_ v: NSView) -> CGFloat { v.convert(v.bounds, to: nil).maxY }
        func close() { window.orderOut(nil) }
    }

    fileprivate static func descendants(of view: NSView) -> [NSView] { view.subviews + view.subviews.flatMap { descendants(of: $0) } }

    /// How tall the section's own content is at Settings' width (no scroll view round it): the Relaunch Conn row is one more row, so a section with a relaunch pending is taller.
    private static func contentHeight(of settings: ReaderSettings, model: AppModel, wait: NativeReaderCheck.Wait) async -> CGFloat {
        let hosting = NSHostingView(rootView: AnyView(VStack(alignment: .leading, spacing: 0) { ReaderSettingsSection(settings: settings) }.frame(width: 480).environmentObject(model)))
        hosting.frame = NSRect(x: 0, y: 0, width: 480, height: 10)
        await wait(0.3)
        hosting.layoutSubtreeIfNeeded()
        return hosting.fittingSize.height
    }

    static func run(model: AppModel, report: NativeReaderCheck.Report, wait: NativeReaderCheck.Wait) async {
        guard model.config.runsInBackground else { print("ui-check: SKIP the Reader settings steps (they write settings: run them in a scripted launch, which has a test domain of its own)"); return }
        let d = AppModel.defaults
        let standard = UserDefaults.standard
        let keys = ReaderSwitch.allCases.map(\.key)
        // The check's own domain, and the person's: what is there now comes back at the end, and the person's is read before and after.
        let before = keys.map { d.object(forKey: $0) }
        let standardBefore = keys.map { standard.object(forKey: $0) as? Bool }
        defer {
            for (k, v) in zip(keys, before) { if let v { d.set(v, forKey: k) } else { d.removeObject(forKey: k) } }
            // The app's own settings object keeps what it last read. With `CONN_UI_CHECK_SHOT_DIR` set, the whole Settings window pictured below shows that object, so it
            // reads the domain while writes are saved as off. It reads again here, or `native-reader-q1` later finds Settings' switch off while the reader writes (ROADMAP N222).
            model.readerSettings.reload()
        }
        func saved(_ s: ReaderSwitch) -> Bool? { d.object(forKey: s.key) as? Bool }
        let web = ReaderSwitchReading(value: false, decider: .standard)
        let writesStandard = ReaderSwitchReading(value: true, decider: .standard)   // what a launch with nothing set reads for writes: on (E13)

        // 1. The app's own settings object: what it read at launch is what the launch's configuration reads, its writes go to the launch's own domain, and the real relauncher refuses here.
        let live = model.readerSettings
        report("Reader settings: what this launch read for the two switches is what its configuration reads",
               live.running.native.value == model.config.nativeReader && live.running.writes == AppModel.writesReading(config: model.config, defaults: d),
               "native=\(live.running.native) writes=\(live.running.writes) config=\(model.config.nativeReader)/\(AppModel.writesReading(config: model.config, defaults: d))")
        let liveFake = FakeRelauncher()
        let realRelauncher = live.relauncher
        report("Reader settings: the app's relauncher is the real one until a check swaps it", realRelauncher is SystemRelauncher, "\(type(of: realRelauncher))")
        live.relauncher = liveFake
        defer { live.relauncher = realRelauncher }
        d.removeObject(forKey: ReaderSwitch.native.key); d.removeObject(forKey: ReaderSwitch.writes.key)
        live.reload()
        live.set(.native, true)
        report("Reader settings: the app's own object writes the reader switch to the launch's test domain and leaves the writes key alone",
               saved(.native) == true && saved(.writes) == nil && live.saved.native == true, "native=\(String(describing: saved(.native))) writes=\(String(describing: saved(.writes)))")
        d.removeObject(forKey: ReaderSwitch.native.key)
        d.set(true, forKey: ReaderSwitch.writes.key)
        live.reload()
        report("Reader settings: a value written outside Settings (defaults write) shows after the section reloads", live.saved.writes == true && live.saved.native == nil, "saved=\(live.saved)")
        d.removeObject(forKey: ReaderSwitch.writes.key)
        live.reload()
        let refused = SystemRelauncher().relaunch()
        report("Reader settings: the real relauncher refuses in a scripted launch and Conn is still here", refused == .refused(RelaunchRefusal.scriptedLaunch.words) && liveFake.calls == 0, "answer=\(refused)")

        // 2. A section whose launch read the web reader and the standard writes, at the start: the reader off, writes on, nothing pending.
        let fake = FakeRelauncher()
        d.removeObject(forKey: ReaderSwitch.native.key); d.removeObject(forKey: ReaderSwitch.writes.key)
        let settings = ReaderSettings(running: (web, writesStandard), defaults: d, relauncher: fake)
        let host = Host(settings: settings, model: model, dark: false)
        await wait(1.0)
        host.hosting.layoutSubtreeIfNeeded()
        let switches = host.switches
        let baseHeight = await contentHeight(of: settings, model: model, wait: wait)
        report("Reader settings: the Reader section has two switches, the reader off and writes on, and no relaunch row when nothing is saved",
               switches.count == 2 && switches.map({ $0.state }) == [.off, .on] && !settings.state.needsRelaunch,
               "switches=\(switches.map { $0.state.rawValue }) pending=\(settings.state.needsRelaunch) height=\(baseHeight) controls=\(descendants(of: host.hosting).map { String(describing: type(of: $0)) }.filter { $0.contains("Switch") })")
        guard switches.count == 2 else { host.close(); return }
        report("Reader settings: the state lines say the web reader and sending run and a relaunch changes nothing",
               settings.state.native.stateLine == "Running now: web reader. After relaunch: web reader." && settings.state.writes.stateLine == "Running now: sending and changes allowed. After relaunch: sending and changes allowed.",
               "\(settings.state.native.stateLine) | \(settings.state.writes.stateLine)")

        // 3. The reader switch: pressed, it saves its own key, the state line changes and the relaunch row appears (the section is one row taller).
        switches[0].performClick(nil)
        await wait(0.6)
        host.hosting.layoutSubtreeIfNeeded()
        let pendingHeight = await contentHeight(of: settings, model: model, wait: wait)
        report("Reader settings: pressing Use the native reader saves conn.reader.native = true in the test domain and leaves the writes key alone",
               saved(.native) == true && saved(.writes) == nil && ReaderSwitch.native.key == "conn.reader.native", "native=\(String(describing: saved(.native))) writes=\(String(describing: saved(.writes)))")
        report("Reader settings: the state line now says a relaunch gives the native reader",
               settings.state.native.stateLine == "Running now: web reader. After relaunch: native reader.", settings.state.native.stateLine)
        report("Reader settings: the Relaunch Conn row appears (the section is taller by a row) and nothing was relaunched",
               settings.state.needsRelaunch && pendingHeight > baseHeight + 16 && fake.calls == 0, "pending=\(settings.state.needsRelaunch) height \(baseHeight) -> \(pendingHeight) calls=\(fake.calls)")

        // 4. The writes switch is its own key. This section has no live hook (the app's own object has: the `native-reader-q1` check), so it keeps the relaunch rule.
        host.switches[1].performClick(nil)
        await wait(0.6)
        report("Reader settings: pressing Let the native reader send and change things (on) saves conn.reader.native.writes = false and keeps the reader switch",
               saved(.writes) == false && saved(.native) == true && ReaderSwitch.writes.key == "conn.reader.native.writes", "native=\(String(describing: saved(.native))) writes=\(String(describing: saved(.writes)))")
        report("Reader settings: the switches show on and off and the writes state line follows",
               host.switches.map { $0.state } == [.on, .off] && settings.state.writes.stateLine == "Running now: sending and changes allowed. After relaunch: sending and changes off.", "\(host.switches.map { $0.state.rawValue }) | \(settings.state.writes.stateLine)")
        if let dir = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"].map({ URL(fileURLWithPath: $0) }) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for dark in [false, true] {
                let shot = Host(settings: settings, model: model, dark: dark)
                await wait(1.2)
                await Capture.window(to: dir.appendingPathComponent("reader-settings-\(dark ? "dark" : "light").png"), webSnapshots: false, of: shot.window)
                shot.close()
                // The whole Settings window as the scene builds it (Reader first), for a look at where the section sits; nothing is read from it.
                let whole = NSHostingView(rootView: ConnSettingsView().environmentObject(model))
                let wholeWindow = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 520, height: 760), styleMask: [.titled], backing: .buffered, defer: false)
                wholeWindow.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                wholeWindow.contentView = whole
                wholeWindow.orderFront(nil)
                await wait(1.5)
                await Capture.window(to: dir.appendingPathComponent("settings-window-\(dark ? "dark" : "light").png"), webSnapshots: false, of: wholeWindow)
                wholeWindow.orderOut(nil)
            }
        }

        // 5. What the Relaunch Conn button calls asks the relauncher, once per press; a cancelled quit says Conn is still running and leaves the row.
        settings.relaunch()
        report("Reader settings: Relaunch Conn's action asks the relauncher once", fake.calls == 1 && settings.relaunchNote == "Relaunching Conn...", "calls=\(fake.calls) note=\(settings.relaunchNote ?? "nil")")
        fake.answer = .cancelled
        settings.relaunch()
        report("Reader settings: a cancelled quit says Conn is still running and the change is still pending", fake.calls == 2 && settings.relaunchNote == "Relaunch cancelled. Conn is still running." && settings.state.needsRelaunch, "calls=\(fake.calls) note=\(settings.relaunchNote ?? "nil")")
        fake.answer = .refused("A test launch does not relaunch.")
        settings.relaunch()
        report("Reader settings: a refusal shows its reason", settings.relaunchNote == "A test launch does not relaunch.", "note=\(settings.relaunchNote ?? "nil")")

        // 6. Turning one off saves false (not a removed key) and clears only its own pending change.
        host.switches[0].performClick(nil)
        await wait(0.6)
        report("Reader settings: turning the reader switch off saves false, and only the writes change is still pending",
               saved(.native) == false && d.object(forKey: ReaderSwitch.native.key) != nil && !settings.state.native.needsRelaunch && settings.state.writes.needsRelaunch && host.switches.map { $0.state } == [.off, .off] && settings.relaunchNote == nil,
               "native=\(String(describing: saved(.native))) pending=\(settings.state.native.needsRelaunch)/\(settings.state.writes.needsRelaunch) note=\(settings.relaunchNote ?? "nil")")
        host.switches[1].performClick(nil)
        await wait(0.6)
        let backHeight = await contentHeight(of: settings, model: model, wait: wait)
        report("Reader settings: with both back to what runs, the relaunch row goes", saved(.writes) == true && !settings.state.needsRelaunch && abs(backHeight - baseHeight) < 1, "writes=\(String(describing: saved(.writes))) height=\(backHeight) (was \(baseHeight))")
        host.close()

        // 7. A relaunch reads what was saved: a section made from it has nothing pending.
        ReaderSwitchStorage.save(true, for: .native, in: d)
        let relaunched = ReaderSettings(running: (ReaderSwitchReading.read(.native, launch: nil, environment: nil, saved: ReaderSwitchStorage.saved(.native, in: d)), ReaderSwitchReading.read(.writes, launch: nil, environment: nil, saved: ReaderSwitchStorage.saved(.writes, in: d))),
                                        defaults: d, relauncher: fake)
        report("Reader settings: after a relaunch the saved values run and nothing is pending",
               relaunched.state.native.stateLine == "Running now: native reader. After relaunch: native reader." && !relaunched.state.needsRelaunch, relaunched.state.native.stateLine)

        // 8. A launch option decides the run: the line says so, the switch shows the saved value, and a relaunch is offered because it would change what runs.
        d.removeObject(forKey: ReaderSwitch.native.key)
        let optioned = ReaderSettings(running: (ReaderSwitchReading.read(.native, launch: true, environment: nil, saved: nil), writesStandard), defaults: d, relauncher: fake)
        let optionHost = Host(settings: optioned, model: model, dark: false)
        await wait(1.0)
        optionHost.hosting.layoutSubtreeIfNeeded()
        report("Reader settings: with a launch option the line names it, says a normal launch uses the saved value, and the switch shows the saved (off) value with the relaunch offered",
               optioned.state.native.stateLine == "Running now: native reader (set by the launch option). After relaunch: web reader. A normal launch uses the saved value."
                   && optionHost.switches.first?.state == .off && optioned.state.needsRelaunch,
               "\(optioned.state.native.stateLine) switch=\(optionHost.switches.first?.state.rawValue ?? 99)")
        optionHost.close()

        // 9. The person's own domain was never written: the standard domain holds what it held.
        let standardAfter = keys.map { standard.object(forKey: $0) as? Bool }
        report("Reader settings: the standard domain (the person's own settings) is as it was", standardAfter == standardBefore, "before=\(standardBefore) after=\(standardAfter)")
    }
}
