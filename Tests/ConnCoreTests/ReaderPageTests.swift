import Testing
import Foundation
import ConnCore

/// Which page the Reader view loads (README "The Reader view on the live page"): the flag, and the addresses that follow it.
@Suite("Reader page") struct ReaderPageTests {
    let embedded = URL(string: "http://localhost:8768/setup/transcript-reader/out/prototype.html")!

    @Test func withNothingSetTheFlagFollowsTheReadersLinks() {
        for environment in [nil, "", "maybe"] {
            #expect(ReaderPage.flag(launch: nil, environment: environment, saved: nil, linked: false) == false, "\(environment ?? "nil")")
            #expect(ReaderPage.flag(launch: nil, environment: environment, saved: nil, linked: true) == true, "\(environment ?? "nil")")
        }
    }

    @Test func theLaunchBeatsTheEnvironmentAndTheEnvironmentBeatsTheSavedPreference() {
        for linked in [false, true] {
            #expect(ReaderPage.flag(launch: true, environment: "0", saved: false, linked: linked) == true)
            #expect(ReaderPage.flag(launch: false, environment: "1", saved: true, linked: linked) == false)
            #expect(ReaderPage.flag(launch: nil, environment: "ON", saved: false, linked: linked) == true)
            #expect(ReaderPage.flag(launch: nil, environment: "off", saved: true, linked: linked) == false)
            #expect(ReaderPage.flag(launch: nil, environment: nil, saved: true, linked: linked) == true)
            #expect(ReaderPage.flag(launch: nil, environment: nil, saved: false, linked: linked) == false)
            for word in ["1", "true", "yes", "on"] { #expect(ReaderPage.flag(launch: nil, environment: word, saved: nil, linked: linked) == true, "\(word)") }
            for word in ["0", "false", "no", "off"] { #expect(ReaderPage.flag(launch: nil, environment: word, saved: true, linked: linked) == false, "\(word)") }
        }
    }

    @Test func theStatusBarSaysTheLogIsOffOnlyWhenTheLivePageWasAskedFor() {
        let off = "footprint log off (conn.reader.footprintLog)"
        func status(_ setting: Bool?, log: String? = nil, scripted: Bool = false) -> String? { ReaderPage.footprintStatus(logPath: log, setting: setting, scripted: scripted) }
        let asked: [(Bool?, String?, Bool?)] = [(true, nil, nil), (nil, "1", nil), (nil, nil, true)]   // the launch flag, the variable, the saved preference
        for (launch, environment, saved) in asked {
            #expect(status(ReaderPage.setting(launch: launch, environment: environment, saved: saved)) == off, "\(String(describing: launch)) \(environment ?? "-") \(String(describing: saved))")
        }
        // on only because the reader has links: the page is live and the bar says nothing
        #expect(ReaderPage.setting(launch: nil, environment: nil, saved: nil) == nil)
        #expect(ReaderPage.flag(launch: nil, environment: nil, saved: nil, linked: true))
        #expect(status(nil) == nil)
        #expect(status(false) == nil, "the live page was turned off")
        #expect(status(true, scripted: true) == nil, "a scripted launch (a test)")
        for setting in [nil, true, false] as [Bool?] { #expect(status(setting, log: "/tmp/trial.log") == "footprint log trial.log", "a named log is said however the page was chosen") }
    }

    private let privateMac = #"{"id":"mac","tier":"private"}"#
    private let sshLink = #"{"id":"sigma","label":"sigma-1","tier":"shared","ssh":"sigma","dest":"~/workspace/conn"}"#

    private func links(_ machine: String?, _ file: String?) -> Bool {
        ReaderPage.hasLinks(machineFile: machine.map { Data($0.utf8) }, linksFile: file.map { Data($0.utf8) })
    }

    private func list(_ entries: String...) -> String { #"{"links":["# + entries.joined(separator: ",") + "]}" }

    @Test func aLinkTheReaderWouldOpenCounts() {
        #expect(links(privateMac, list(sshLink)))
        #expect(links(privateMac, list(#"{"id":"sigma","tier":"shared","socket":"/tmp/sigma.sock"}"#)))
        #expect(links(privateMac, list(#"{"id":"sigma","tier":"shared","ssh":"sigma","herdr":{"session":"main"}}"#)), "one entry for the reader and for Conn's machine list")
        #expect(links(privateMac, list(#"{"id":"old","tier":"shared"}"#, sshLink)), "a bad entry does not take the good one with it")
    }

    @Test func filesThatAreMissingOrCannotBeReadAreNoLink() {
        #expect(!links(nil, list(sshLink)), "no machine file: the reader has no id, so it opens no link")
        #expect(!links(privateMac, nil))
        #expect(!links(privateMac, "not json"))
        #expect(!links("not json", list(sshLink)))
        #expect(!links(privateMac, #"["sigma"]"#))
        #expect(!links(privateMac, #"{"other":true}"#))
        #expect(!links(privateMac, list()))
    }

    @Test func anEntryOrAMachineTheReaderRefusesIsNoLink() {
        #expect(!links(#"{"id":"sigma","tier":"shared"}"#, list(sshLink)), "a shared machine opens none")
        #expect(!links(#"{"tier":"private"}"#, list(sshLink)), "no id")
        #expect(!links(#"{"id":"Mac Book","tier":"private"}"#, list(sshLink)), "an id that breaks the rule")
        #expect(!links(#"{"id":"mac\n","tier":"private"}"#, list(sshLink)), "an id with a final newline")
        #expect(!links(privateMac, list(#"{"id":"sigma\n","tier":"shared","ssh":"sigma"}"#)), "a link id with a final newline")
        for entry in [#"{"id":"sigma","tier":"shared","herdr":{"session":"main"}}"#,   // Conn's own machine, not a reader link
                      #"{"id":"sigma","tier":"private","ssh":"sigma"}"#, #"{"id":"sigma","ssh":"sigma"}"#,
                      #"{"id":"sigma","tier":"shared","ssh":"sigma","socket":"/tmp/sigma.sock"}"#,
                      #"{"id":"sigma","tier":"shared","ssh":null}"#, #"{"id":"sigma","tier":"shared","ssh":"-oProxyCommand=x"}"#,
                      #"{"id":"sigma","tier":"shared","socket":"sigma.sock"}"#, #"{"id":"Sigma","tier":"shared","ssh":"sigma"}"#,
                      #"{"tier":"shared","ssh":"sigma"}"#, #"{"id":"mac","tier":"shared","ssh":"sigma"}"#, #""sigma""#] {
            #expect(!links(privateMac, list(entry)), "\(entry)")
        }
    }

    @Test func theLivePageIsOnTheSameServerAndTheEmbeddedPageIsLeftWhereItIs() {
        #expect(ReaderPage.live(embedded).absoluteString == "http://localhost:8768/setup/transcript-reader/out/live/index.html")
        let other = URL(string: "http://127.0.0.1:9000/setup/transcript-reader/out/prototype.html?conn=3#s=abc&m=def")!
        #expect(ReaderPage.live(other).absoluteString == "http://127.0.0.1:9000/setup/transcript-reader/out/live/index.html?conn=3#s=abc&m=def", "host, port, query and fragment are kept")
        let tailnet = URL(string: "https://mac.tail1234.ts.net:8443/setup/transcript-reader/out/prototype.html#s=abc")!
        #expect(ReaderPage.live(tailnet).absoluteString == "https://mac.tail1234.ts.net:8443/setup/transcript-reader/out/live/index.html#s=abc")
    }

    @Test func anyOtherAddressIsLeftAlone() {
        for text in ["http://localhost:8768/setup/transcript-reader/out/live/index.html#s=1", "http://localhost:8768/page.html", "http://localhost:8768/setup/transcript-reader/out/questionnaire.html#q=1",
                     "http://localhost:8767/apps/wip-herdr-workspace-organizer.html", "file:///tmp/fixture-reader.html", "http://localhost:8768/other/setup/transcript-reader/out/prototype.html"] {
            let url = URL(string: text)!
            #expect(ReaderPage.live(url) == url, "\(text)")
        }
    }

    @Test func anAddressIsShownAsGivenWithTheFlagOffAndAsTheLivePageWithItOn() {
        let link = URL(string: "http://localhost:8768/setup/transcript-reader/out/prototype.html#s=abc123-def&m=5e6f7a8b-9c0d")!
        #expect(ReaderPage.shown(link, live: false) == link)
        #expect(ReaderPage.shown(link, live: true).absoluteString == "http://localhost:8768/setup/transcript-reader/out/live/index.html#s=abc123-def&m=5e6f7a8b-9c0d")
        // A link that is already the live page's, or not the reader's, is not changed by the flag.
        let live = ReaderPage.live(link)
        #expect(ReaderPage.shown(live, live: true) == live)
    }

    @Test func theFootprintLogLineNamesThePageTheReaderProcessAndTheRest() {
        #expect(ReaderPage.footprintLine(epoch: 1_796_000_000, live: true, readerPID: 68668, readerBytes: 943 * 1_048_576, readerCPUNanos: 3_725_000_000_000, webBytes: 1_200 * 1_048_576, appBytes: 213 * 1_048_576, shownSession: "9322c689-aaaa-4bbb")
                == "1796000000 page=live reader_pid=68668 reader_mb=943 reader_cpu_s=3725 web_mb=1200 app_mb=213 session=9322c689")
        #expect(ReaderPage.footprintLine(epoch: 5, live: false, readerPID: nil, readerBytes: nil, readerCPUNanos: nil, webBytes: 0, appBytes: 1, shownSession: nil)
                == "5 page=embedded reader_pid=- reader_mb=- reader_cpu_s=- web_mb=0 app_mb=0 session=-")
    }

    @Test func theFootprintLogIsNamedByTheEnvironmentOrTheSavedPreferenceAndIsOffOtherwise() {
        #expect(ReaderPage.footprintLogPath(environment: nil, saved: nil) == nil)
        #expect(ReaderPage.footprintLogPath(environment: "", saved: "  ") == nil)
        #expect(ReaderPage.footprintLogPath(environment: "/tmp/a.log", saved: "/tmp/b.log") == "/tmp/a.log", "a shell variable wins")
        #expect(ReaderPage.footprintLogPath(environment: nil, saved: "/tmp/b.log") == "/tmp/b.log", "an app opened from the Dock has the saved preference")
        #expect(ReaderPage.footprintLogPath(environment: "", saved: "/tmp/b.log") == "/tmp/b.log")
        #expect(ReaderPage.footprintLogPath(environment: nil, saved: "~/conn-reader-footprint.log") == NSHomeDirectory() + "/conn-reader-footprint.log", "~ is the home folder")
        // The live-page flag is not an input: the baseline day on the embedded page writes the same log (`page=embedded`).
        #expect(ReaderPage.footprintLogPath(environment: "/tmp/a.log", saved: nil, scripted: false) == "/tmp/a.log")
        #expect(ReaderPage.footprintLogPath(environment: "/tmp/a.log", saved: "/tmp/b.log", scripted: true) == nil, "a scripted launch (a test) writes none")
    }

    @Test func theFootprintLogIsAppendedToWithoutAnyLiveFlagAndKeptToItsOwner() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("footprint-log-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent("log").path
        ReaderPage.appendFootprint("1 page=embedded reader_pid=9 reader_mb=100", to: path)
        ReaderPage.appendFootprint("2 page=embedded reader_pid=9 reader_mb=101", to: path)
        #expect(try String(contentsOfFile: path, encoding: .utf8) == "1 page=embedded reader_pid=9 reader_mb=100\n2 page=embedded reader_pid=9 reader_mb=101\n")
        #expect((try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        // a file that was there already, readable by others, is narrowed
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path)
        ReaderPage.appendFootprint("3 page=embedded", to: path)
        #expect((try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect(try String(contentsOfFile: path, encoding: .utf8).hasSuffix("3 page=embedded\n"))
        ReaderPage.appendFootprint("x", to: dir.appendingPathComponent("no-such-folder/log").path)   // not writable: skipped, no crash
    }

    @Test func withTheFlagOnAMoveToAnotherConversationLoadsAndAMoveWithinTheOneShownStaysInPlace() {
        // flag off: always in place (the page decides whether it follows an address change)
        #expect(ReaderPage.movesInPlace(live: false, shown: "11111111", to: "s=22222222-aaaa"))
        #expect(ReaderPage.movesInPlace(live: false, shown: nil, to: "s=22222222-aaaa"))
        // flag on
        #expect(ReaderPage.movesInPlace(live: true, shown: "11111111", to: "s=22222222-aaaa&m=abc") == false, "another conversation: a load")
        #expect(ReaderPage.movesInPlace(live: true, shown: "11111111", to: "s=11111111-aaaa-bbbb&m=abc"), "a message of the one shown: in place, whether the address holds the prefix or the whole id")
        #expect(ReaderPage.movesInPlace(live: true, shown: "11111111-aaaa-bbbb", to: "s=11111111"))
        #expect(ReaderPage.movesInPlace(live: true, shown: nil, to: "s=22222222") == false, "nothing shown yet: a load")
        #expect(ReaderPage.movesInPlace(live: true, shown: "11111111", to: nil), "an address with no session is none to move to")
        #expect(ReaderPage.movesInPlace(live: true, shown: "11111111", to: "d=abc"))
    }
}
