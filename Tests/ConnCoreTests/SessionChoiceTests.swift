import Testing
import Foundation
import ConnCore
import FakeHerdrKit

/// Which Herdr session Conn opens on, the list the chooser shows and the saved choice (README "Choosing the Herdr session").
@Suite("Session choice") @BlockingTests struct SessionChoiceTests {
    // MARK: the list

    /// The shape `herdr session list --json` prints on Herdr 0.9.5, with invented names.
    private let realShape = """
    {"sessions":[
      {"default":true,"name":"default","running":false,"session_dir":"/h/sessions","socket_path":"/h/herdr.sock"},
      {"default":false,"name":"-h","running":false,"session_dir":"/h/sessions/-h","socket_path":"/h/sessions/-h/herdr.sock"},
      {"default":false,"name":"Misc","running":false,"session_dir":"/h/sessions/Misc","socket_path":"/h/sessions/Misc/herdr.sock"},
      {"default":false,"name":"work","running":true,"session_dir":"/h/sessions/work","socket_path":"/h/sessions/work/herdr.sock"},
      {"default":false,"name":"alpha","running":true,"session_dir":"/h/sessions/alpha","socket_path":"/h/sessions/alpha/herdr.sock"}
    ]}
    """

    @Test func theListIsParsedRunningFirstThenByName() {
        let rows = HerdrSessions.parse(Data(realShape.utf8))
        #expect(rows?.map(\.name) == ["alpha", "work", "-h", "Misc"])
        #expect(rows?.map(\.running) == [true, true, false, false])
        #expect(rows?.map(\.stateLabel) == ["running", "running", "stopped", "stopped"])
    }

    @Test func theUnnamedDefaultSessionIsNotListed() {
        let rows = HerdrSessions.parse(Data(realShape.utf8)) ?? []
        #expect(!rows.contains { $0.name == "default" })
        // Also when it is only marked by the flag, whatever it is called.
        let flagged = HerdrSessions.parse(Data(#"{"sessions":[{"name":"main","default":true,"running":true},{"name":"b","default":false,"running":true}]}"#.utf8))
        #expect(flagged?.map(\.name) == ["b"])
    }

    @Test func aListUnderResultIsReadToo() {
        let wrapped = HerdrSessions.parse(Data(#"{"result":{"sessions":[{"name":"b","running":true},{"name":"a","running":false}]}}"#.utf8))
        #expect(wrapped?.map(\.name) == ["b", "a"])
    }

    @Test func rowsWithoutANameAndRepeatedNamesAreLeftOut() {
        let rows = HerdrSessions.parse(Data(#"{"sessions":[{"running":true},{"name":"","running":true},{"name":"a","running":true},{"name":"a","running":false},7,"x"]}"#.utf8))
        #expect(rows == [HerdrSessionInfo(name: "a", running: true)])
    }

    @Test func textThatIsNotTheListIsRefused() {
        for text in ["", "not json", "[]", "{}", #"{"sessions":"none"}"#, #"{"result":{"sessions":3}}"#] {
            #expect(HerdrSessions.parse(Data(text.utf8)) == nil, "\(text)")
        }
        #expect(HerdrSessions.parse(Data(#"{"sessions":[]}"#.utf8)) == [])
    }

    @Test func orderingIgnoresCaseAndKeepsRunningFirst() {
        let sorted = HerdrSessions.ordered([("b", false), ("C", true), ("a", false), ("B", true), ("c", true)].map { HerdrSessionInfo(name: $0.0, running: $0.1) })
        #expect(sorted.map(\.name) == ["B", "C", "c", "a", "b"])
    }

    @Test func onlyARunningSessionWithAUsableNameCanBePicked() {
        #expect(HerdrSessionInfo(name: "work", running: true).selectable)
        #expect(!HerdrSessionInfo(name: "work", running: false).selectable)
        // A name Herdr would read as an option (a session can be called "-h"), and names with characters the endpoint refuses.
        #expect(!HerdrSessionInfo(name: "-h", running: true).selectable)
        #expect(!HerdrSessionInfo(name: "a b", running: true).selectable)
        #expect(!HerdrSessionInfo(name: "", running: true).selectable)
        #expect(!HerdrSessionInfo(name: String(repeating: "x", count: 65), running: true).selectable)
        #expect(HerdrSessionInfo(name: "x_y.z-1", running: true).selectable)
    }

    @Test func aRowSaysWhyItCannotBePicked() {
        #expect(HerdrSessionInfo(name: "work", running: true).whyNotSelectable == nil)
        #expect(HerdrSessionInfo(name: "work", running: false).whyNotSelectable?.hasPrefix("Not running") == true)
        #expect(HerdrSessionInfo(name: "-h", running: false).whyNotSelectable?.contains("option") == true)
        #expect(HerdrSessionInfo(name: "a b", running: true).whyNotSelectable == "Conn cannot use this name")
    }

    // MARK: the launch rule

    private func listing(_ rows: [(String, Bool)]) -> SessionListing { .sessions(rows.map { HerdrSessionInfo(name: $0.0, running: $0.1) }) }

    @Test func anExplicitSessionWinsAndTheListIsNeverRead() {
        var read = false
        let start = SessionChoice.start(explicit: "given", remembered: ["other"], listing: { read = true; return .failed("boom") }())
        #expect(start == .use("given"))
        #expect(!read)
        // Also when it is not running: the status bar then says so, as it always did.
        #expect(SessionChoice.start(explicit: "gone", remembered: [], listing: listing([("a", true)])) == .use("gone"))
    }

    @Test func anEmptyExplicitNameIsNoSession() {
        #expect(SessionChoice.start(explicit: "", remembered: [], listing: listing([("a", true)])) == .use("a"))
        #expect(SessionChoice.start(explicit: nil, remembered: [], listing: listing([("a", true)])) == .use("a"))
    }

    @Test func theSessionChosenLastTimeWinsWhenItIsRunning() {
        #expect(SessionChoice.start(explicit: nil, remembered: ["b"], listing: listing([("a", true), ("b", true), ("c", true)])) == .use("b"))
        // Also over the only running session.
        #expect(SessionChoice.start(explicit: nil, remembered: ["b"], listing: listing([("a", true), ("b", true)])) == .use("b"))
    }

    @Test func aRememberedSessionThatIsStoppedIsNotPicked() {
        #expect(SessionChoice.start(explicit: nil, remembered: ["b"], listing: listing([("a", true), ("b", false)])) == .use("a"))
        #expect(SessionChoice.start(explicit: nil, remembered: ["b"], listing: listing([("b", false)])) == .ask(.noneRunning(gone: "b")))
    }

    @Test func ofSeveralRememberedNamesTheFirstRunningOneIsUsed() {
        #expect(SessionChoice.start(explicit: nil, remembered: ["x", "b", "c"], listing: listing([("c", true), ("b", true), ("a", true)])) == .use("b"))
    }

    @Test func theOnlyRunningSessionIsUsedWhenNothingIsRemembered() {
        #expect(SessionChoice.start(explicit: nil, remembered: [], listing: listing([("a", false), ("b", true), ("c", false)])) == .use("b"))
    }

    @Test func theOnlyRunningSessionIsUsedWhenTheRememberedOneIsGone() {
        #expect(SessionChoice.start(explicit: nil, remembered: ["old"], listing: listing([("a", true), ("c", false)])) == .use("a"))
    }

    @Test func severalRunningAndNothingRememberedAsks() {
        #expect(SessionChoice.start(explicit: nil, remembered: [], listing: listing([("a", true), ("b", true)])) == .ask(.several(gone: nil)))
    }

    @Test func severalRunningAndTheRememberedOneGoneAsksAndNamesIt() {
        #expect(SessionChoice.start(explicit: nil, remembered: ["old"], listing: listing([("a", true), ("b", true)])) == .ask(.several(gone: "old")))
    }

    @Test func nothingRunningAsks() {
        #expect(SessionChoice.start(explicit: nil, remembered: [], listing: listing([("a", false)])) == .ask(.noneRunning(gone: nil)))
        #expect(SessionChoice.start(explicit: nil, remembered: [], listing: listing([])) == .ask(.noneRunning(gone: nil)))
        #expect(SessionChoice.start(explicit: nil, remembered: ["old"], listing: listing([])) == .ask(.noneRunning(gone: "old")))
    }

    @Test func aNameConnCannotUseIsNeverPickedEvenWhenItIsTheOnlyOneRunning() {
        #expect(SessionChoice.start(explicit: nil, remembered: ["-h"], listing: listing([("-h", true)])) == .ask(.noneRunning(gone: "-h")))
    }

    @Test func aListThatCouldNotBeReadAsks() {
        #expect(SessionChoice.start(explicit: nil, remembered: ["a"], listing: .failed("Herdr did not answer in time")) == .ask(.listFailed("Herdr did not answer in time")))
    }

    // MARK: the words

    @Test func theWordsSayWhatIsWrongAndWhatToDo() {
        #expect(SessionAskReason.noneRunning(gone: nil).title == "No Herdr session running")
        #expect(SessionAskReason.noneRunning(gone: nil).detail == "Start a session in Herdr, then choose it here.")
        #expect(SessionAskReason.noneRunning(gone: "old").title == "No Herdr session running")
        #expect(SessionAskReason.noneRunning(gone: "old").detail == "The session you used last, old, is not running. Start a session in Herdr, then choose it here.")
        #expect(SessionAskReason.several(gone: nil).title == "Choose a Herdr session")
        #expect(SessionAskReason.several(gone: nil).detail == "More than one session is running. Pick the one Conn should show.")
        #expect(SessionAskReason.several(gone: "old").title == "Session old is not running")
        #expect(SessionAskReason.several(gone: "old").detail == "Pick one of the running sessions for Conn to show.")
        #expect(SessionAskReason.listFailed("The herdr command was not found").title == "Could not list Herdr sessions")
        #expect(SessionAskReason.listFailed("The herdr command was not found").detail == "The herdr command was not found. Check that Herdr is installed, then try again.")
    }

    // MARK: the saved choice

    private func scratchDefaults() -> UserDefaults {
        let name = "conn.tests.session.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    @Test func theChoiceIsSavedAsAListOfNames() {
        let d = scratchDefaults()
        #expect(SessionMemory.load(from: d) == [])
        SessionMemory.save(["work"], to: d)
        #expect(d.array(forKey: SessionMemory.defaultsKey) as? [String] == ["work"])
        #expect(SessionMemory.defaultsKey == "conn.herdr.sessions")
        #expect(SessionMemory.load(from: d) == ["work"])
        // The saved format already holds several names: loading several sessions at once needs no new format.
        SessionMemory.save(["work", "alpha"], to: d)
        #expect(SessionMemory.load(from: d) == ["work", "alpha"])
    }

    @Test func aLaunchOnStandInsKeepsItsOwnList() {
        let d = scratchDefaults()
        #expect(SessionMemory.standInKey != SessionMemory.defaultsKey)
        SessionMemory.save(["fake"], to: d, key: SessionMemory.standInKey)
        #expect(SessionMemory.load(from: d, key: SessionMemory.standInKey) == ["fake"])
        #expect(SessionMemory.load(from: d) == [])                                         // the real list is not touched
        SessionMemory.save(["work"], to: d)
        SessionMemory.save([], to: d, key: SessionMemory.standInKey)
        #expect(SessionMemory.load(from: d) == ["work"] && SessionMemory.load(from: d, key: SessionMemory.standInKey) == [])
    }

    @Test func savingNothingRemovesTheKey() {
        let d = scratchDefaults()
        SessionMemory.save(["work"], to: d)
        SessionMemory.save([], to: d)
        #expect(d.object(forKey: SessionMemory.defaultsKey) == nil)
        SessionMemory.save(["-h"], to: d)
        #expect(d.object(forKey: SessionMemory.defaultsKey) == nil)
    }

    @Test func aSavedValueThatIsNotAListOfUsableNamesIsIgnored() {
        let d = scratchDefaults()
        d.set("work", forKey: SessionMemory.defaultsKey)                                   // a string, not a list
        #expect(SessionMemory.load(from: d) == [])
        d.set(["work", 3, "-h", "a b", "work", "alpha", ""] as [Any], forKey: SessionMemory.defaultsKey)
        #expect(SessionMemory.load(from: d) == ["work", "alpha"])
        d.set(Array(repeating: "x", count: 5) + (0..<60).map { "n\($0)" }, forKey: SessionMemory.defaultsKey)
        #expect(SessionMemory.load(from: d).count == SessionMemory.limit)
    }

    // MARK: several sessions at once

    @Test func aSavedListOfOneNameLoadsNothingBesideTheSessionShown() {
        // The single-session behaviour, the renamed session included: the saved name is gone and another one opens, so nothing of the old name stays in the window.
        #expect(LoadedSessions.atLaunch(remembered: ["work"], shown: "work") == [])
        #expect(LoadedSessions.atLaunch(remembered: ["old"], shown: "work") == [])
        #expect(LoadedSessions.atLaunch(remembered: [], shown: "work") == [])
    }

    @Test func theNamesAfterTheFirstAreTheTickedOnes() {
        #expect(LoadedSessions.atLaunch(remembered: ["main", "work", "lab"], shown: "main") == ["work", "lab"])
        // The shown session is gone: a ticked one is shown in its place and is not loaded twice; the gone one is not loaded.
        #expect(LoadedSessions.atLaunch(remembered: ["main", "work", "lab"], shown: "work") == ["lab"])
        // `--session` names a session that was not saved.
        #expect(LoadedSessions.atLaunch(remembered: ["main", "work"], shown: "other") == ["work"])
        #expect(LoadedSessions.atLaunch(remembered: ["main", "-h", "work", "work"], shown: "main") == ["work"])
    }

    @Test func pickingATickedSessionSwapsItWithTheShownOne() {
        #expect(LoadedSessions.afterPick("work", shown: "main", ticked: ["work", "lab"]) == ["main", "lab"])
        #expect(LoadedSessions.afterPick("lab", shown: "main", ticked: ["work", "lab"]) == ["work", "main"])
        // Nothing was shown (Conn was asking): the picked one leaves the ticks.
        #expect(LoadedSessions.afterPick("work", shown: nil, ticked: ["work", "lab"]) == ["lab"])
    }

    @Test func pickingAnUntickedSessionReplacesTheShownOneAndKeepsTheTicks() {
        #expect(LoadedSessions.afterPick("new", shown: "main", ticked: ["work"]) == ["work"])
        #expect(LoadedSessions.afterPick("new", shown: "main", ticked: []) == [])
        #expect(LoadedSessions.afterPick("new", shown: nil, ticked: ["work"]) == ["work"])
    }

    @Test func aTickedSessionHerdrNoLongerListsStillHasARow() {
        let listed = [HerdrSessionInfo(name: "main", running: true), HerdrSessionInfo(name: "work", running: false)]
        #expect(LoadedSessions.rows(listed: listed, ticked: ["work"]) == listed)
        #expect(LoadedSessions.rows(listed: listed, ticked: ["gone"]) == listed + [HerdrSessionInfo(name: "gone", running: false)])
        #expect(LoadedSessions.rows(listed: listed, ticked: []) == listed)
    }

    @Test func namesPastTheLimitAreHandedBackNotDroppedUnsaid() {
        #expect(LoadedSessions.fitting(["a", "b", "c"], limit: 2).loaded == ["a", "b"])
        #expect(LoadedSessions.fitting(["a", "b", "c"], limit: 2).leftOut == ["c"])
        #expect(LoadedSessions.fitting(["a"], limit: 7).loaded == ["a"])
        #expect(LoadedSessions.fitting(["a"], limit: 7).leftOut == [])
        #expect(LoadedSessions.fitting(["a"], limit: -1).loaded == [])
        #expect(LoadedSessions.fitting(["a"], limit: -1).leftOut == ["a"])
    }

    @Test func tickBoxesShowOnlyWhenThereIsSomethingToTick() {
        let one = [HerdrSessionInfo(name: "main", running: true), HerdrSessionInfo(name: "idle", running: false)]
        let two = one + [HerdrSessionInfo(name: "work", running: true)]
        #expect(!LoadedSessions.offersTicks(listed: one, ticked: []))
        #expect(LoadedSessions.offersTicks(listed: two, ticked: []))
        #expect(LoadedSessions.offersTicks(listed: one, ticked: ["gone"]))
        // A name Conn cannot hand to Herdr is not a second choice.
        #expect(!LoadedSessions.offersTicks(listed: one + [HerdrSessionInfo(name: "-h", running: true)], ticked: []))
    }

    // MARK: running Herdr's list

    /// A stand-in `herdr` that is a shell script in a scratch folder (made-up content, nothing credential-shaped).
    private func stand(in body: String) throws -> String {
        let dir = shortSocketDir()
        let path = "\(dir)/herdr"
        try ("#!/bin/sh\n" + body + "\n").write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        return path
    }

    @Test func theListerRunsSessionListAndParsesItsAnswer() throws {
        let bin = try stand(in: #"[ "$1 $2 $3" = "session list --json" ] || exit 9; echo '{"sessions":[{"name":"b","running":false},{"name":"a","running":true}]}'"#)
        #expect(HerdrSessionLister.list(binaryPath: bin, socketDirectory: "/nowhere", timeout: testPatience) == .sessions([HerdrSessionInfo(name: "a", running: true), HerdrSessionInfo(name: "b", running: false)]))
    }

    @Test func theListerPassesTheSocketFolderAndDropsThePaneContext() throws {
        // The stand-in answers with the values it was started with, as session names, so the test reads them back. The test process does not set the Herdr variables itself (that would
        // reach every test running beside it); where it runs inside a Herdr pane they are there to be dropped, and elsewhere the answer is the same.
        let bin = try stand(in: #"echo "{\"sessions\":[{\"name\":\"dir_$(basename "$CONN_HERDR_SOCKET_DIR")\",\"running\":true},{\"name\":\"env_${HERDR_SESSION:-none}_${HERDR_PANE_ID:-none}\",\"running\":true}]}""#)
        let got = HerdrSessionLister.list(binaryPath: bin, socketDirectory: "/x/socks", timeout: testPatience)
        #expect(got == .sessions([HerdrSessionInfo(name: "dir_socks", running: true), HerdrSessionInfo(name: "env_none_none", running: true)]))
    }

    @Test func theListCommandRunsWithoutTheHerdrPaneMarkersAndTheSessionSelector() {
        // A made-up environment that holds all six variables the command must not inherit, the socket folder of the caller and one unrelated variable.
        let base = ["HERDR_ENV": "1", "HERDR_PANE_ID": "w1:p1", "HERDR_TAB_ID": "w1:t1", "HERDR_WORKSPACE_ID": "w1", "HERDR_SOCKET_PATH": "/x/herdr.sock", "HERDR_SESSION": "outer",
                    "CONN_HERDR_SOCKET_DIR": "/caller", "PATH": "/usr/bin"]
        let env = HerdrSessionLister.environment(base: base, socketDirectory: "/stand-in")
        #expect(env == ["CONN_HERDR_SOCKET_DIR": "/stand-in", "PATH": "/usr/bin"])
    }

    @Test func theListerSaysWhyItFailed() throws {
        #expect(HerdrSessionLister.list(binaryPath: nil, socketDirectory: "/x") == .failed("The herdr command was not found"))
        #expect(HerdrSessionLister.list(binaryPath: "", socketDirectory: "/x") == .failed("The herdr command was not found"))
        #expect(HerdrSessionLister.list(binaryPath: "/nonexistent/herdr", socketDirectory: "/x") == .failed("The herdr command could not start"))
        #expect(HerdrSessionLister.list(binaryPath: try stand(in: "exit 3"), socketDirectory: "/x", timeout: testPatience) == .failed("Herdr could not list its sessions"))
        #expect(HerdrSessionLister.list(binaryPath: try stand(in: "echo hello"), socketDirectory: "/x", timeout: testPatience) == .failed("Herdr's session list could not be read"))
    }

    @Test func aHungHerdrIsCutOffAtTheTimeout() throws {
        let bin = try stand(in: "exec sleep 60")
        let t0 = Date()
        let got = HerdrSessionLister.list(binaryPath: bin, socketDirectory: "/x", timeout: 0.5)
        #expect(got == .failed("Herdr did not answer in time"))
        #expect(Date().timeIntervalSince(t0) < 120)        // cut off at the timeout, not left to run its 60 seconds
    }

    // MARK: a full concurrency pool

    /// Holds every thread of Swift's concurrency pool, as the blocking tests of a full run did, until `release`. Use it from outside the pool.
    private final class PoolHold: @unchecked Sendable {
        private let width = ProcessInfo.processInfo.activeProcessorCount
        private let inside = DispatchSemaphore(value: 0)
        private let gate = DispatchSemaphore(value: 0)

        /// True once every thread is held. Both limits are long for the reason `testPatience` is: on a loaded machine a thread of the pool can take a while to come free.
        func take() -> Bool {
            for _ in 0..<width { Task.detached { self.hold() } }
            for _ in 0..<width {
                if inside.wait(timeout: .now() + testPatience) != .success { return false }
            }
            return true
        }

        private func hold() { inside.signal(); _ = gate.wait(timeout: .now() + 2 * testPatience) }
        func release() { for _ in 0..<width { gate.signal() } }
    }

    /// The stall of the full run: Herdr has answered, and the read of its answer waits for a thread that no one gives up. Both readers of an answer are asked.
    @Test func theListAndTheStatusAreReadWhileEveryPoolThreadIsHeld() throws {
        let bin = try stand(in: #"if [ "$1" = session ]; then echo '{"sessions":[{"name":"a","running":true}]}'; else echo '{"client":{"protocol":22},"server":{"running":true,"protocol":22}}'; fi"#)
        let pool = PoolHold()
        defer { pool.release() }
        try #require(pool.take(), "the pool's threads did not all come free to be held")
        let t0 = Date()
        #expect(HerdrSessionLister.list(binaryPath: bin, socketDirectory: "/nowhere", timeout: testPatience) == .sessions([HerdrSessionInfo(name: "a", running: true)]))
        #expect(HerdrCompatibility.probe(endpoint: HerdrEndpoint(session: "fake1", socketDirectory: "/nowhere", binaryPath: bin), timeout: testPatience)?.serverRunning == true)
        #expect(Date().timeIntervalSince(t0) < testPatience, "nothing here may wait for a thread of the pool")
    }

    // MARK: the stand-in's own list

    @Test func theStandInListsItsSocketFolderAsHerdrListsSessions() throws {
        let dir = shortSocketDir()
        let (a, _) = try makeServer(session: "one", agents: 2, dir: dir)
        let (b, _) = try makeServer(session: "two", agents: 2, dir: dir)
        defer { a.stop(); b.stop() }
        try FileManager.default.createDirectory(atPath: "\(dir)/idle", withIntermediateDirectories: true)   // a session folder with no server: stopped
        let rows = HerdrSessions.parse(FakeHerdrServer.sessionListJSON(directory: dir))
        #expect(rows?.map(\.name) == ["one", "two", "idle"])
        #expect(rows?.map(\.running) == [true, true, false])
        // The real answer's fields, including the default session, which the parser leaves out.
        let raw = (try JSONSerialization.jsonObject(with: FakeHerdrServer.sessionListJSON(directory: dir)) as? [String: Any])?["sessions"] as? [[String: Any]]
        #expect(raw?.first?["name"] as? String == "default" && raw?.first?["default"] as? Bool == true)
        #expect(Set(raw?[1].keys.map { $0 } ?? []) == ["name", "default", "running", "session_dir", "socket_path"])
    }
}
