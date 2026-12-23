import Testing
import Foundation
import ConnCore

/// The Reader section of Settings: what decided a launch's value, what is running, what a relaunch gives, the words, the saved value, and the command that reopens Conn (README "The native reader").
@Suite("Reader settings") @BlockingTests struct ReaderSettingsTests {
    private func state(running: ReaderSwitchReading, saved: Bool?, _ which: ReaderSwitch = .native) -> ReaderSwitchState {
        ReaderSwitchState(which: which, running: running, saved: saved)
    }
    private let web = ReaderSwitchReading(value: false, decider: .standard)
    /// What a launch with nothing set reads for the writes switch: on, by the standard value (E13).
    private let writesStandard = ReaderSwitchReading(value: true, decider: .standard)

    // MARK: What a launch read

    @Test func theReadingEqualsTheLaunchRuleForEveryInput() {
        for launch in [nil, true, false] as [Bool?] {
            for environment in [nil, "", "1", "true", "YES", "on", "0", "False", "no", "OFF", "maybe"] as [String?] {
                for saved in [nil, true, false] as [Bool?] {
                    let r = ReaderSwitchReading.read(launch: launch, environment: environment, saved: saved)
                    #expect(r.value == NativeReader.flag(launch: launch, environment: environment, saved: saved), "launch \(String(describing: launch)) env \(String(describing: environment)) saved \(String(describing: saved))")
                    #expect(ReaderSwitchReading.read(.native, launch: launch, environment: environment, saved: saved) == r)
                    let w = ReaderSwitchReading.read(.writes, launch: launch, environment: environment, saved: saved)
                    #expect(w.value == NativeReader.writesFlag(launch: launch, environment: environment, saved: saved))
                    #expect(w == ReaderSwitchReading.read(launch: launch, environment: environment, saved: saved, standard: true))
                    // The two switches differ only where nothing decided: the standard value.
                    #expect((w.decider == .standard) == (r.decider == .standard) && (w.decider == .standard || w.value == r.value))
                }
            }
        }
    }

    @Test func theReadingSaysWhatDecided() {
        #expect(ReaderSwitchReading.read(launch: true, environment: "0", saved: false) == ReaderSwitchReading(value: true, decider: .launchOption))
        #expect(ReaderSwitchReading.read(launch: false, environment: nil, saved: true) == ReaderSwitchReading(value: false, decider: .launchOption))
        #expect(ReaderSwitchReading.read(launch: nil, environment: "on", saved: false) == ReaderSwitchReading(value: true, decider: .environment))
        #expect(ReaderSwitchReading.read(launch: nil, environment: "OFF", saved: true) == ReaderSwitchReading(value: false, decider: .environment))
        #expect(ReaderSwitchReading.read(launch: nil, environment: "maybe", saved: true) == ReaderSwitchReading(value: true, decider: .saved), "a word the rule does not know is not set")
        #expect(ReaderSwitchReading.read(launch: nil, environment: "", saved: false) == ReaderSwitchReading(value: false, decider: .saved))
        #expect(ReaderSwitchReading.read(launch: nil, environment: nil, saved: nil) == ReaderSwitchReading(value: false, decider: .standard))
        #expect(ReaderSwitchReading.read(.native, launch: nil, environment: nil, saved: nil) == ReaderSwitchReading(value: false, decider: .standard), "the native reader is off when nothing is set")
        #expect(ReaderSwitchReading.read(.writes, launch: nil, environment: nil, saved: nil) == ReaderSwitchReading(value: true, decider: .standard), "writes are on when nothing is set (E13)")
        #expect(ReaderSwitch.native.standardValue == false && ReaderSwitch.writes.standardValue == true)
    }

    // MARK: What the section shows

    @Test func theSwitchShowsTheSavedValueAndItsStandardValueWhenNothingIsSaved() {
        #expect(state(running: web, saved: nil).isOn == false)
        #expect(state(running: web, saved: nil, .writes).isOn == true, "writes are on when nothing is saved")
        #expect(state(running: web, saved: false, .writes).isOn == false)
        #expect(state(running: web, saved: true).isOn == true)
        #expect(state(running: ReaderSwitchReading(value: true, decider: .launchOption), saved: false).isOn == false, "a launch option decides this run, not what the switch saves")
    }

    @Test func aRelaunchIsNeededOnlyWhenItWouldChangeWhatRuns() {
        let on = ReaderSwitchReading(value: true, decider: .saved)
        #expect(state(running: web, saved: nil).needsRelaunch == false)
        #expect(state(running: web, saved: false).needsRelaunch == false)
        #expect(state(running: web, saved: true).needsRelaunch == true)
        #expect(state(running: on, saved: true).needsRelaunch == false)
        #expect(state(running: on, saved: false).needsRelaunch == true)
        #expect(state(running: on, saved: nil).needsRelaunch == true, "a value running from a saved preference that was since removed would be off after a relaunch")
        // A launch option that disagrees with the saved value: a relaunch is a normal launch, so it would change what runs.
        #expect(state(running: ReaderSwitchReading(value: true, decider: .launchOption), saved: nil).needsRelaunch == true)
        #expect(state(running: ReaderSwitchReading(value: true, decider: .launchOption), saved: true).needsRelaunch == false)
    }

    @Test func theSectionNeedsARelaunchWhenEitherSwitchDoes() {
        let on = ReaderSwitchReading(value: true, decider: .saved)
        let none = ReaderSettingsState(running: (web, writesStandard), saved: (nil, nil))
        #expect(none.needsRelaunch == false, "a launch with nothing set and nothing saved: the native reader is off and writes are on, and a relaunch changes neither")
        #expect(ReaderSettingsState(running: (web, writesStandard), saved: (true, nil)).needsRelaunch)
        #expect(ReaderSettingsState(running: (web, writesStandard), saved: (nil, false)).needsRelaunch, "turning writes off saved while they run on")
        #expect(ReaderSettingsState(running: (web, web), saved: (nil, nil)).needsRelaunch, "writes off now (a guarded launch) and on after a relaunch")
        #expect(ReaderSettingsState(running: (on, writesStandard), saved: (true, true)).needsRelaunch == false)
        #expect(ReaderSettingsState(running: (on, web), saved: (true, true)).needsRelaunch)
        #expect(ReaderSettingsState(running: (on, on), saved: (true, true)).needsRelaunch == false)
        #expect(none.state(of: .native).which == .native && none.state(of: .writes).which == .writes)
    }

    // MARK: The words

    @Test func theStateLineSaysWhatRunsAndWhatARelaunchGives() {
        let on = ReaderSwitchReading(value: true, decider: .saved)
        #expect(state(running: web, saved: nil).stateLine == "Running now: web reader. After relaunch: web reader.")
        #expect(state(running: web, saved: true).stateLine == "Running now: web reader. After relaunch: native reader.")
        #expect(state(running: on, saved: true).stateLine == "Running now: native reader. After relaunch: native reader.")
        #expect(state(running: on, saved: false).stateLine == "Running now: native reader. After relaunch: web reader.")
        #expect(state(running: writesStandard, saved: nil, .writes).stateLine == "Running now: sending and changes allowed. After relaunch: sending and changes allowed.")
        #expect(state(running: writesStandard, saved: false, .writes).stateLine == "Running now: sending and changes allowed. After relaunch: sending and changes off.")
        #expect(state(running: web, saved: nil, .writes).stateLine == "Running now: sending and changes off. After relaunch: sending and changes allowed.", "a scripted launch the guard turned off")
        #expect(state(running: ReaderSwitchReading(value: false, decider: .saved), saved: false, .writes).stateLine == "Running now: sending and changes off. After relaunch: sending and changes off.")
        #expect(state(running: on, saved: true, .writes).stateLine == "Running now: sending and changes allowed. After relaunch: sending and changes allowed.")
    }

    @Test func aLaunchOptionOrTheEnvironmentVariableIsNamedAndTheSavedValueIsSaidToApplyOnANormalLaunch() {
        let option = ReaderSwitchReading(value: true, decider: .launchOption)
        let env = ReaderSwitchReading(value: true, decider: .environment)
        #expect(state(running: option, saved: nil).stateLine == "Running now: native reader (set by the launch option). After relaunch: web reader. A normal launch uses the saved value.")
        #expect(state(running: option, saved: true).stateLine == "Running now: native reader (set by the launch option). After relaunch: native reader. A normal launch uses the saved value.")
        #expect(state(running: env, saved: false).stateLine == "Running now: native reader (set by the CONN_NATIVE_READER environment variable). After relaunch: web reader. A normal launch uses the saved value.")
        #expect(state(running: env, saved: false, .writes).stateLine == "Running now: sending and changes allowed (set by the CONN_NATIVE_READER_WRITES environment variable). After relaunch: sending and changes off. A normal launch uses the saved value.")
        #expect(state(running: ReaderSwitchReading(value: false, decider: .launchOption), saved: true).stateLine == "Running now: web reader (set by the launch option). After relaunch: native reader. A normal launch uses the saved value.")
    }

    @Test func theLabelsAndTheRelaunchWordsAreTheOnesTheDocsName() {
        #expect(ReaderSwitch.native.title == "Use the native reader")
        #expect(ReaderSwitch.writes.title == "Let the native reader send and change things")
        #expect(ReaderSwitch.native.help.contains("web reader page") && ReaderSwitch.native.help.contains("Watch columns follow it"))
        for word in ["send", "star", "pin", "hide", "queue", "answer sheet", "On unless you turn it off", "only matters with the native reader on", "applies at once"] { #expect(ReaderSwitch.writes.help.contains(word), "\(word)") }
        #expect(ReaderSettingsState.relaunchNote == "Relaunch Conn to apply")
        #expect(ReaderSettingsState.relaunchButton == "Relaunch Conn")
    }

    // MARK: The saved value

    private func scratch(_ name: String) -> UserDefaults {
        let n = "dev.local.conn.test.readersettings.\(name)"
        let d = UserDefaults(suiteName: n)!
        d.removePersistentDomain(forName: n)
        return d
    }

    @Test func eachSwitchSavesUnderItsOwnKeyAndOffIsWrittenNotRemoved() {
        #expect(ReaderSwitch.native.key == "conn.reader.native" && ReaderSwitch.writes.key == "conn.reader.native.writes")
        #expect(ReaderSwitch.native.environmentName == "CONN_NATIVE_READER" && ReaderSwitch.writes.environmentName == "CONN_NATIVE_READER_WRITES")
        let d = scratch("keys")
        #expect(ReaderSwitchStorage.saved(.native, in: d) == nil && ReaderSwitchStorage.saved(.writes, in: d) == nil)
        ReaderSwitchStorage.save(true, for: .native, in: d)
        #expect(ReaderSwitchStorage.saved(.native, in: d) == true && ReaderSwitchStorage.saved(.writes, in: d) == nil, "the reader's switch leaves the writes setting alone")
        ReaderSwitchStorage.save(true, for: .writes, in: d)
        ReaderSwitchStorage.save(false, for: .native, in: d)
        #expect(ReaderSwitchStorage.saved(.native, in: d) == false && d.object(forKey: "conn.reader.native") != nil, "off is a saved false, not an absent key")
        #expect(ReaderSwitchStorage.saved(.writes, in: d) == true)
    }

    @Test func aStoredValueThatIsNotABoolReadsAsNotSaved() {
        let d = scratch("notbool")
        d.set("YES", forKey: "conn.reader.native")
        #expect(ReaderSwitchStorage.saved(.native, in: d) == nil, "as the app's own launch read treats it")
    }

    @Test func aRelaunchReadsWhatTheSwitchesSaved() {
        let d = scratch("relaunch")
        ReaderSwitchStorage.save(true, for: .native, in: d)
        let before = ReaderSettingsState(running: (web, writesStandard), saved: (ReaderSwitchStorage.saved(.native, in: d), ReaderSwitchStorage.saved(.writes, in: d)))
        #expect(before.needsRelaunch)
        // The next launch is a normal one: it reads the saved values with no launch option and no variable.
        let next = (native: ReaderSwitchReading.read(.native, launch: nil, environment: nil, saved: ReaderSwitchStorage.saved(.native, in: d)), writes: ReaderSwitchReading.read(.writes, launch: nil, environment: nil, saved: ReaderSwitchStorage.saved(.writes, in: d)))
        #expect(next.native.value == true && next.writes.value == true, "nothing saved for writes: on")
        #expect(ReaderSettingsState(running: next, saved: (true, nil)).needsRelaunch == false)
        ReaderSwitchStorage.save(false, for: .writes, in: d)
        let off = ReaderSwitchReading.read(.writes, launch: nil, environment: nil, saved: ReaderSwitchStorage.saved(.writes, in: d))
        #expect(off == ReaderSwitchReading(value: false, decider: .saved), "off is a saved false, and it beats the standard value")
    }

    // MARK: The relaunch command

    @Test func aScriptedLaunchAndAnythingButAnAppBundleAreRefused() {
        #expect(RelaunchPlan.command(processID: 4242, bundlePath: "/tmp/x/build/Conn.app", scripted: true) == .failure(.scriptedLaunch))
        #expect(RelaunchPlan.command(processID: 4242, bundlePath: "/tmp/x/.build/release", scripted: false) == .failure(.notAnAppBundle))
        #expect(RelaunchPlan.command(processID: 4242, bundlePath: "Conn.app", scripted: false) == .failure(.notAnAppBundle), "a relative path is not a bundle to open")
        #expect(RelaunchPlan.command(processID: 0, bundlePath: "/Applications/Conn.app", scripted: false) == .failure(.badProcess))
        #expect(RelaunchPlan.command(processID: 1, bundlePath: "/Applications/Conn.app", scripted: false) == .failure(.badProcess))
        for r in [RelaunchRefusal.scriptedLaunch, .notAnAppBundle, .badProcess] { #expect(!r.words.isEmpty && !r.words.contains("\u{2014}")) }
    }

    @Test func theCommandReopensTheRunningBundleAndNeverSplicesItIntoTheScript() throws {
        // A main checkout's bundle, a worktree build, and a path with a space and a quote: each is passed as an argument of its own.
        for path in ["/Applications/Conn.app", "/work/tree/build/Conn.app", "/Users/someone/My Apps/it's Conn.app"] {
            let c = try #require(try? RelaunchPlan.command(processID: 4242, bundlePath: path, scripted: false).get())
            #expect(c.executable == "/bin/sh")
            #expect(c.arguments.count == 7 && c.arguments[0] == "-c")
            #expect(c.arguments[3] == "4242" && c.arguments[4] == path && c.arguments[5] == "/usr/bin/open" && c.arguments[6] == "36000")
            #expect(!c.arguments[1].contains(path) && !c.arguments[1].contains("4242"), "the script text is a constant")
            #expect(c.arguments[1].contains(#"exec "$3" -n "$2""#), "a new instance of that bundle")
        }
    }

    /// Runs the script the way the app does, with `/bin/echo` as the opener so the argument it would open is printed and nothing is opened (the script passes `-n`, which echo takes as its own
    /// flag, so the output is the path alone with no newline: an output with a newline or a `-n` in it means the opener was not asked for a new instance).
    private func runScript(waitingFor child: Process?, path: String, maxWaitTenths: Int) throws -> (output: String, seconds: Double) {
        let pid = child?.processIdentifier ?? 999_999   // a process id nothing has, when there is no child
        let c = try #require(try? RelaunchPlan.command(processID: pid, bundlePath: path, scripted: false, opener: "/bin/echo", maxWaitTenths: maxWaitTenths).get())
        let p = Process()
        p.executableURL = URL(fileURLWithPath: c.executable)
        p.arguments = c.arguments
        let out = Pipe()
        p.standardOutput = out
        let start = Date()
        try p.run()
        p.waitUntilExit()
        let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return (text, Date().timeIntervalSince(start))
    }

    @Test func theHelperWaitsForTheProcessToEndAndThenOpensTheBundle() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["1.5"]
        let started = Date()
        try child.run()
        defer { if child.isRunning { child.terminate() } }
        let path = "/tmp/a folder/it's Conn.app"
        let r = try runScript(waitingFor: child, path: path, maxWaitTenths: 36000)
        #expect(r.output == path, "the opener got `-n` (echo takes it as its own flag and prints no newline) and the bundle path as one argument")
        // Measured from the child's own start, so a slow start of the script on a busy machine cannot make it look as if the script did not wait.
        #expect(Date().timeIntervalSince(started) >= 1.4 && !child.isRunning, "it returned only after the process ended")
    }

    @Test func theHelperOpensAtOnceWhenTheProcessIsAlreadyGone() throws {
        let r = try runScript(waitingFor: nil, path: "/Applications/Conn.app", maxWaitTenths: 300)
        #expect(r.output == "/Applications/Conn.app", "echo -n: the path alone, no newline")
    }

    @Test func theHelperGivesUpWithoutOpeningAnythingWhenTheProcessNeverEnds() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        defer { if child.isRunning { child.terminate() } }
        let r = try runScript(waitingFor: child, path: "/Applications/Conn.app", maxWaitTenths: 5)
        #expect(r.output.isEmpty, "a quit that never happens does not reopen Conn later")
        #expect(child.isRunning)
    }
}
