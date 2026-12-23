import Testing
import Foundation
import ConnCore

/// The native reader's setting and which conversations the build cache keeps warm (README "The native reader").
@Suite("Native reader setting") struct NativeReaderTests {
    @Test func theSettingIsOffByDefault() {
        #expect(NativeReader.flag(launch: nil, environment: nil, saved: nil) == false)
        #expect(NativeReader.flag(launch: nil, environment: "", saved: nil) == false)
        #expect(NativeReader.flag(launch: nil, environment: "maybe", saved: nil) == false)
    }

    @Test func theFirstThatIsSetWins() {
        #expect(NativeReader.flag(launch: true, environment: "0", saved: false) == true)
        #expect(NativeReader.flag(launch: false, environment: "1", saved: true) == false)
        #expect(NativeReader.flag(launch: nil, environment: "ON", saved: false) == true)
        #expect(NativeReader.flag(launch: nil, environment: "off", saved: true) == false)
        #expect(NativeReader.flag(launch: nil, environment: nil, saved: true) == true)
    }

    @Test func theWarmListIsTheSidebarThenTheStarsEachOnceAtMostTwenty() {
        let agents: [String?] = ["a1", nil, "a2", "a1", "bad id!", "a3"]
        #expect(NativeReader.warmList(agents: agents, starred: ["s1", "a2", "s2"]) == ["a1", "a2", "a3", "s1", "s2"])
        let many = (0..<30).map { Optional("agent-\($0)") }
        let list = NativeReader.warmList(agents: many, starred: ["star-1"])
        #expect(list.count == 20 && list.first == "agent-0" && !list.contains("star-1"))
        #expect(NativeReader.warmList(agents: [], starred: []) == [])
    }

    // MARK: Writes (ROADMAP N132)

    @Test func writesAreOnByDefaultAndTheirKeyIsTheOwnersSetting() {
        #expect(NativeReader.writesFlag(launch: nil, environment: nil, saved: nil) == true, "E13: on when nothing is set")
        #expect(NativeReader.writesFlag(launch: nil, environment: "", saved: nil) == true)
        #expect(NativeReader.writesFlag(launch: nil, environment: "maybe", saved: nil) == true, "a word the rule does not know is not set")
        #expect(NativeReader.flag(launch: nil, environment: nil, saved: nil) == false, "the native reader itself is still off by default")
        #expect(NativeReader.writesKey == "conn.reader.native.writes")
        #expect(NativeReader.writesKey != NativeReader.defaultsKey, "turning the reader on does not turn writes on or off")
    }

    @Test func theFirstWritesSettingThatIsSetWins() {
        #expect(NativeReader.writesFlag(launch: true, environment: "0", saved: false) == true)
        #expect(NativeReader.writesFlag(launch: false, environment: "1", saved: true) == false)
        #expect(NativeReader.writesFlag(launch: nil, environment: "ON", saved: false) == true)
        #expect(NativeReader.writesFlag(launch: nil, environment: "off", saved: true) == false)
        #expect(NativeReader.writesFlag(launch: nil, environment: "0", saved: nil) == false, "the environment turns the standard off")
        #expect(NativeReader.writesFlag(launch: false, environment: nil, saved: nil) == false, "the launch option turns the standard off")
        #expect(NativeReader.writesFlag(launch: nil, environment: nil, saved: false) == false, "the saved off switch turns the standard off")
        #expect(NativeReader.writesFlag(launch: nil, environment: nil, saved: true) == true)
    }

    @Test func aScriptedLaunchThatIsNotAFixtureNeverGetsWritesFromTheStandardValueOrASavedOne() {
        // The guard: an agent's scripted run must not reach the owner's real reader now that the standard value is on.
        func reading(_ launch: Bool? = nil, _ env: String? = nil, _ saved: Bool? = nil, scripted: Bool, fixture: Bool = false) -> ReaderSwitchReading {
            NativeReader.writesReading(launch: launch, environment: env, saved: saved, scripted: scripted, fixture: fixture)
        }
        #expect(reading(scripted: true) == ReaderSwitchReading(value: false, decider: .standard), "the built-in default is not enough")
        #expect(reading(nil, nil, true, scripted: true) == ReaderSwitchReading(value: false, decider: .standard), "a saved on, which a test domain may hold from an earlier run, is not enough")
        #expect(reading(true, scripted: true) == ReaderSwitchReading(value: true, decider: .launchOption), "the launch option asks")
        #expect(reading(nil, "1", scripted: true) == ReaderSwitchReading(value: true, decider: .environment), "the environment variable asks")
        #expect(reading(false, scripted: true).value == false && reading(nil, "off", true, scripted: true).value == false)
        // A person's launch and a fixture launch read the plain rule.
        #expect(reading(scripted: false) == ReaderSwitchReading(value: true, decider: .standard))
        #expect(reading(nil, nil, false, scripted: false) == ReaderSwitchReading(value: false, decider: .saved))
        #expect(reading(scripted: true, fixture: true) == ReaderSwitchReading(value: true, decider: .standard), "a fixture launch holds a writer that sends nothing")
        // Every input, scripted and not a fixture: on only when the launch option or the environment variable says on.
        for launch in [nil, true, false] as [Bool?] {
            for env in [nil, "", "1", "on", "0", "off", "maybe"] as [String?] {
                for saved in [nil, true, false] as [Bool?] {
                    let r = reading(launch, env, saved, scripted: true)
                    let asked = ReaderSwitchReading.read(.writes, launch: launch, environment: env, saved: saved)
                    let expectOn = asked.value && (asked.decider == .launchOption || asked.decider == .environment)
                    #expect(r.value == expectOn, "launch \(String(describing: launch)) env \(String(describing: env)) saved \(String(describing: saved))")
                    #expect(reading(launch, env, saved, scripted: false) == asked, "a person's launch reads the plain rule")
                }
            }
        }
    }

    @Test func theLiveSwitchMayBuildARealWriterOnlyWhereTheGuardAllows() {
        let on = ReaderSwitchReading(value: true, decider: .standard), off = ReaderSwitchReading(value: false, decider: .standard)
        // A person's launch: always (Turn on works even when writes are off). A fixture launch: always (its writer sends nothing).
        #expect(NativeReader.mayBuildWriter(fixture: false, scripted: false, reading: off) && NativeReader.mayBuildWriter(fixture: false, scripted: false, reading: on))
        #expect(NativeReader.mayBuildWriter(fixture: true, scripted: true, reading: off) && NativeReader.mayBuildWriter(fixture: true, scripted: true, reading: on))
        // A scripted launch that is not a fixture launch: only when the guarded reading is on, which only the launch option or the environment variable can make it.
        #expect(!NativeReader.mayBuildWriter(fixture: false, scripted: true, reading: off), "Turn on in an agent's scripted run does nothing")
        let guarded = NativeReader.writesReading(launch: nil, environment: nil, saved: nil, scripted: true, fixture: false)
        #expect(!NativeReader.mayBuildWriter(fixture: false, scripted: true, reading: guarded), "the standard value does not open it")
        let asked = NativeReader.writesReading(launch: true, environment: nil, saved: nil, scripted: true, fixture: false)
        #expect(NativeReader.mayBuildWriter(fixture: false, scripted: true, reading: asked), "--native-reader-writes does")
    }

    @Test func theModelHoldsAWriterOnlyWhenWritesAreOnAndAFixtureLaunchHoldsOneThatSendsNothing() {
        #expect(NativeReader.writerKind(fixture: false, writes: false) == .none, "writes switched off: no writer at all")
        #expect(NativeReader.writerKind(fixture: false, writes: true) == .reader)
        #expect(NativeReader.writerKind(fixture: true, writes: false) == .none, "a fixture launch with writes off shows the off state too, so it can be seen and checked")
        #expect(NativeReader.writerKind(fixture: true, writes: true) == .fixture, "a fixture launch never reaches a reader, whatever the setting says")
    }
}
