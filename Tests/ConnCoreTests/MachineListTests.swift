import Testing
import Foundation
import ConnCore

private let mac = MachineID("mac")!

private func file(_ links: String) -> Data { Data(#"{"links":[\#(links)]}"#.utf8) }

@Suite("The machine list (H3a)") struct MachineListTests {
    @Test func thisMacComesFirstAndAloneWhenThereIsNothingElse() {
        let list = MachineList.make(local: mac)
        #expect(list.entries.map(\.id.rawValue) == ["mac"] && list.entries[0].kind == .local && list.problems.isEmpty)
        #expect(MachineList.make(local: mac, linksFile: Data()).problems.count == 1)    // an empty file is not JSON: said once
    }

    @Test func aSharedTierSigmaEntryAndAPrivateMbpEntryGiveOneMachineAndIgnoreTheRest() {
        let data = file(#"""
        {"id":"sigma","label":"sigma-1","tier":"shared","ssh":"sigma","dest":"~/workspace/conn","organizer_port":8767,"herdr":{"session":"work","bin":"/usr/local/bin/herdr"}},
        {"id":"mbp","tier":"private","ssh":"mbp-alias","herdr":{"session":"main"}},
        {"id":"other","tier":"shared","ssh":"other"},
        {"id":"mbp2","tier":"private"},
        "not an entry", 7
        """#)
        let list = MachineList.make(local: mac, linksFile: data)
        // sigma and mbp carry a herdr object; "other" and "mbp2" are for the reader and are ignored without a word.
        #expect(list.entries.map(\.id.rawValue) == ["mac", "sigma", "mbp"])
        #expect(list.problems.isEmpty)
        guard case .remote(let sigma) = list.entries[1].kind else { Issue.record("sigma is remote"); return }
        #expect(sigma.alias == "sigma" && sigma.farSession == "work" && sigma.farHerdrBin == "/usr/local/bin/herdr" && list.entries[1].label == "sigma-1")
    }

    @Test func aFileWithNoListOrOtherKeysIsIgnoredWithoutAnError() {
        #expect(MachineList.make(local: mac, linksFile: Data(#"{"something":"else","links":"x"}"#.utf8)).problems.isEmpty)
        #expect(MachineList.make(local: mac, linksFile: Data(#"{"links":[{"id":"x","herdr":5}]}"#.utf8)).entries.count == 1)
    }

    @Test func aBrokenFileIsReportedOnceAndAddsNothing() {
        let list = MachineList.make(local: mac, linksFile: Data("{nope".utf8))
        #expect(list.entries.count == 1 && list.problems.count == 1)
        #expect(MachineList.make(local: mac, linksFile: Data("[1,2]".utf8)).problems.count == 1)
    }

    @Test func hostileEntriesAreReportedAndSkipped() {
        let data = file(#"""
        {"id":"a/b","ssh":"x","herdr":{"session":"s"}},
        {"id":"good1","ssh":"-oProxyCommand=evil","herdr":{"session":"s"}},
        {"id":"good2","ssh":"ok","herdr":{"session":"-s"}},
        {"id":"good3","ssh":"ok","herdr":{"session":"s","far_socket":"relative/sock"}},
        {"id":"good4","herdr":{"session":"s"}},
        {"id":"good5","ssh":"ok","herdr":{"session":"s","bin":7}},
        {"ssh":"ok","herdr":{"session":"s"}},
        {"id":"fine","label":"Fine","ssh":"ok","herdr":{"session":"s"}}
        """#)
        let list = MachineList.make(local: mac, linksFile: data)
        #expect(list.entries.map(\.id.rawValue) == ["mac", "fine"])
        #expect(list.problems.count == 7)
        #expect(list.problems.allSatisfy { !$0.contains("\n") && $0.hasPrefix("links.json entry") })
    }

    @Test func idsAreUniqueAndThisMacsIdIsTaken() {
        let spec = RemoteMachineSpec(id: "mbp", alias: "a", farSession: "s")
        let data = file(#"{"id":"mbp","ssh":"b","herdr":{"session":"t"}},{"id":"mac","ssh":"c","herdr":{"session":"t"}}"#)
        let list = MachineList.make(local: mac, flags: [spec], linksFile: data)
        #expect(list.entries.map(\.id.rawValue) == ["mac", "mbp"])
        #expect(list.problems.count == 2)
        // The flag wins over the file: it is the machine the launch named.
        guard case .remote(let s) = list.entries[1].kind else { return }
        #expect(s.alias == "a")
    }

    @Test func atMostEightMachinesAndTheNinthIsReported() {
        let rows = (1...9).map { #"{"id":"m\#($0)","ssh":"h\#($0)","herdr":{"session":"s"}}"# }.joined(separator: ",")
        let list = MachineList.make(local: mac, linksFile: file(rows))
        #expect(list.entries.count == Fleet.maxMachines && list.entries.last?.id.rawValue == "m7")
        #expect(list.problems.count == 2 && list.problems[0].contains("m8") && list.problems[1].contains("m9"))
    }

    @Test func onlyTheFirstSixtyFourEntriesOfTheFileAreRead() {
        let rows = (1...70).map { #"{"id":"m\#($0)","tier":"shared","ssh":"h\#($0)"}"# }.joined(separator: ",") + #",{"id":"late","ssh":"h","herdr":{"session":"s"}}"#
        let list = MachineList.make(local: mac, linksFile: file(rows))
        #expect(list.entries.count == 1 && list.problems.count == 1 && list.problems[0].contains("64"))
        let many = (1...200).map { #"{"id":"BAD\#($0)","ssh":"x","herdr":{"session":"s"}}"# }.joined(separator: ",")
        #expect(MachineList.make(local: mac, linksFile: file(many)).problems.count <= 65)
    }

    @Test func aLabelOverFortyCharactersIsRefused() {
        let long = String(repeating: "x", count: 41)
        let list = MachineList.make(local: mac, linksFile: file(#"{"id":"far","label":"\#(long)","ssh":"h","herdr":{"session":"s"}}"#))
        #expect(list.entries.count == 1 && list.problems.count == 1)
    }
}

@Suite("Ids of this Mac's further sessions (H3a)") struct LocalMachineIDTests {
    private func id(_ s: String, taken: [String] = ["mac"]) -> String { Fleet.localMachineID(forSession: s, taken: Set(taken.compactMap { MachineID($0) })).rawValue }

    @Test func aPlainNameStaysAsItIs() { #expect(id("extra") == "extra" && id("demo") == "demo") }

    @Test func capitalsDotsAndOddCharactersBecomeLowerCaseAndDashes() {
        #expect(id("Work.Main") == "work-main")
        #expect(id("my session_2") == "my-session-2")
        #expect(id("caf\u{00e9}") == "caf-")
    }

    @Test func aNameThatDoesNotStartWithALetterGetsAnS() {
        #expect(id("2024-notes") == "s2024-notes")
        #expect(id("-x") == "s-x")
        #expect(id("") == "session")
        #expect(id("\u{1F600}") == "s-")
    }

    @Test func anOverLongNameIsCutToSixteenCharacters() {
        #expect(id("abcdefghijklmnopqrstuvwxyz") == "abcdefghijklmnop")
        #expect(id("abcdefghijklmnopqrstuvwxyz").count == 16)
    }

    @Test func aTakenIdGetsANumberAndStaysWithinSixteenCharacters() {
        #expect(id("mac") == "mac2")
        #expect(id("mac", taken: ["mac", "mac2", "mac3"]) == "mac4")
        let long = "abcdefghijklmnop"
        #expect(id(long, taken: ["mac", long]) == "abcdefghijklmno2")
        #expect(id(long, taken: ["mac", long, "abcdefghijklmno2"]) == "abcdefghijklmno3")
    }

    @Test func theResultAlwaysFollowsTheIdRule() {
        for name in ["Z", "a.b.c", "UPPER", "9", "x y z", String(repeating: "é", count: 40), "-", "_"] {
            #expect(MachineID(id(name)) != nil, "\(name)")
        }
    }

    @Test func theSameNameGivesTheSameIdEachTime() { #expect(id("Work.Main") == id("Work.Main")) }
}
