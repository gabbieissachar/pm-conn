import Testing
import Foundation
import ConnCore

/// Lines of tccd's log as the format is understood (README "Waiting on a macOS prompt"). They are written here by hand, in the shape of the three kinds; no real log line is kept in this repository.
private let tccd = "/System/Library/PrivateFrameworks/TCC.framework/Support/tccd"
private func line(_ message: String, image: String? = tccd, subsystem: String = "com.apple.TCC") -> String {
    var object: [String: Any] = ["eventMessage": message, "subsystem": subsystem, "category": "access"]
    if let image = image { object["processImagePath"] = image }
    let data = try! JSONSerialization.data(withJSONObject: object)
    return String(decoding: data, as: UTF8.self)
}
private func ctx(_ id: String, _ service: String = "kTCCServiceSystemPolicyAppData") -> String {
    line("AUTHREQ_CTX: msgID=\(id), function=TCCAccessRequest, service=\(service), preflight=no, query=0")
}
/// The shape this Mac's log has most often: all three processes.
private func attribution(_ id: String, responsible: Int, accessing: Int, requesting: Int? = nil) -> String {
    line("AUTHREQ_ATTRIBUTION: msgID=\(id), attribution={responsible={TCCDProcess: identifier=com.example.terminal, pid=\(responsible), auid=501, euid=501, responsible_path=/Apps/Terminal, binary_path=/Apps/Terminal/bin}, accessing={TCCDProcess: identifier=find, pid=\(accessing), auid=501, euid=501, binary_path=/usr/bin/find}, requesting={TCCDProcess: identifier=find, pid=\(requesting ?? accessing), auid=501, euid=501, binary_path=/usr/bin/find}, },")
}
/// The other three shapes of the same line.
private func attributionNoResponsible(_ id: String, accessing: Int, requesting: Int) -> String {
    line("AUTHREQ_ATTRIBUTION: msgID=\(id), attribution={accessing={TCCDProcess: identifier=find, pid=\(accessing), auid=501, euid=501, binary_path=/usr/bin/find}, requesting={TCCDProcess: identifier=find, pid=\(requesting), auid=501, euid=501, binary_path=/usr/bin/find}, },")
}
private func attributionRequestingOnly(_ id: String, requesting: Int) -> String {
    line("AUTHREQ_ATTRIBUTION: msgID=\(id), attribution={requesting={TCCDProcess: identifier=find, pid=\(requesting), auid=501, euid=501, binary_path=/usr/bin/find}, },")
}
private func attributionNoAccessing(_ id: String, responsible: Int, requesting: Int) -> String {
    line("AUTHREQ_ATTRIBUTION: msgID=\(id), attribution={responsible={TCCDProcess: identifier=com.example.terminal, pid=\(responsible), auid=501, euid=501, responsible_path=/Apps/Terminal, binary_path=/Apps/Terminal/bin}, requesting={TCCDProcess: identifier=find, pid=\(requesting), auid=501, euid=501, binary_path=/usr/bin/find}, },")
}
private func result(_ id: String, _ value: Int) -> String {
    line("AUTHREQ_RESULT: msgID=\(id), authValue=\(value), authReason=3, authVersion=1")
}

@Suite("Privacy log: reading tccd's three line kinds") struct PrivacyLogLineTests {
    @Test func aContextLineNamesTheService() {
        #expect(PrivacyLogLine.parse(ctx("10.1")) == .context(request: "10.1", service: "kTCCServiceSystemPolicyAppData"))
        #expect(PrivacyLogLine.parse(ctx("10.2", "kTCCServiceMicrophone")) == .context(request: "10.2", service: "kTCCServiceMicrophone"))
    }

    @Test func anAttributionLineNamesTheResponsibleAndTheAskingProcess() {
        #expect(PrivacyLogLine.parse(attribution("10.1", responsible: 3000, accessing: 4001, requesting: 4000)) == .attribution(request: "10.1", responsible: 3000, accessing: 4001, requesting: 4000))
    }

    @Test func theAttributionLineHasFourShapesAndTheAskingProcessIsAccessingElseRequesting() {
        #expect(PrivacyLogLine.parse(attributionNoResponsible("12.1", accessing: 4001, requesting: 4000)) == .attribution(request: "12.1", responsible: nil, accessing: 4001, requesting: 4000))
        #expect(PrivacyLogLine.parse(attributionRequestingOnly("12.2", requesting: 4002)) == .attribution(request: "12.2", responsible: nil, accessing: nil, requesting: 4002))
        #expect(PrivacyLogLine.parse(attributionNoAccessing("12.3", responsible: 3000, requesting: 4003)) == .attribution(request: "12.3", responsible: 3000, accessing: nil, requesting: 4003))
        // The tracker keeps the asking processes in that order, once each.
        var t = PrivacyPromptTracker()
        for (id, text) in [("12.1", attributionNoResponsible("12.1", accessing: 4001, requesting: 4000)), ("12.2", attributionRequestingOnly("12.2", requesting: 4002)),
                           ("12.4", attribution("12.4", responsible: 3000, accessing: 4004))] {
            t.apply(.context(request: id, service: "kTCCServiceSystemPolicyAllFiles"), at: 0)
            if let l = PrivacyLogLine.parse(text) { t.apply(l, at: 0.01) }
        }
        let due = Dictionary(uniqueKeysWithValues: t.due(at: 1).map { ($0.request, $0.pids) })
        #expect(due["12.1"] == [4001, 4000] && due["12.2"] == [4002] && due["12.4"] == [4004], "\(due)")
    }

    @Test func aResultLineNamesTheAnswer() {
        #expect(PrivacyLogLine.parse(result("10.1", 2)) == .result(request: "10.1", answer: .allowed))
        #expect(PrivacyLogLine.parse(result("10.1", 0)) == .result(request: "10.1", answer: .refused))
        #expect(PrivacyLogLine.parse(result("10.1", 3)) == .result(request: "10.1", answer: .other))
    }

    @Test func aLineWithSurroundingSpacesAndNewlinesIsRead() {
        #expect(PrivacyLogLine.parse("  " + ctx("7.1") + "\n") == .context(request: "7.1", service: "kTCCServiceSystemPolicyAppData"))
    }

    @Test func everythingElseIsPassedOverAndNothingCrashes() {
        let junk = ["", "  ", "not json", "{", "[]", "{}", "{\"eventMessage\": 5}", "{\"eventMessage\": \"hello\"}",
                    line("AUTHREQ_OTHER: msgID=1.1, service=kTCCServiceSystemPolicyAppData"),
                    line("AUTHREQ_CTX: no id here, service=kTCCServiceSystemPolicyAppData"),
                    line("AUTHREQ_CTX: msgID=1.1, nothing about a service"),
                    line("AUTHREQ_ATTRIBUTION: msgID=1.1, attribution={responsible={TCCDProcess: identifier=x, pid=300}, },"),
                    line("AUTHREQ_ATTRIBUTION: msgID=1.1, attribution={accessing={TCCDProcess: identifier=y, pid=abc}, requesting={TCCDProcess: identifier=y, pid=}, },"),
                    line("AUTHREQ_ATTRIBUTION: msgID=1.1, attribution=(null)"),
                    line("AUTHREQ_RESULT: msgID=1.1, no value"),
                    "{\"eventMessage\": \"" + String(repeating: "x", count: 70_000) + "\"}"]
        for j in junk { #expect(PrivacyLogLine.parse(j) == nil, "\(j.prefix(60))") }
    }

    @Test func aLineIsReadOnlyIfTheSystemsPrivacyDaemonWroteIt() {
        let message = "AUTHREQ_CTX: msgID=77.1, function=TCCAccessRequest, service=kTCCServiceSystemPolicyAllFiles, preflight=no"
        #expect(PrivacyLogLine.parse(line(message)) == .context(request: "77.1", service: "kTCCServiceSystemPolicyAllFiles"))
        // Any process may log under any subsystem name: a forged line says whose it is, and is dropped.
        for forged in [line(message, image: "/Users/someone/bin/logger"), line(message, image: "/Applications/Some.app/Contents/MacOS/tccd"), line(message, image: "/tmp/tccd"),
                       line(message, image: "/System/Library/../../Users/x/tccd"), line(message, image: "/System/Library/PrivateFrameworks/TCC.framework/Support/tccd-helper"),
                       line(message, image: nil), line(message, subsystem: "com.example.fake")] {
            #expect(PrivacyLogLine.parse(forged) == nil, "\(forged.prefix(120))")
        }
        for (what, forged) in [("attribution", line("AUTHREQ_ATTRIBUTION: msgID=77.1, attribution={accessing={TCCDProcess: identifier=x, pid=4001}, },", image: "/usr/bin/logger")),
                               ("result", line("AUTHREQ_RESULT: msgID=77.1, authValue=2", image: "/usr/bin/logger"))] {
            #expect(PrivacyLogLine.parse(forged) == nil, "\(what)")
        }
    }

    @Test func theLogProgramAsksOnlyForTheRequestLinesAndOnlyReads() {
        #expect(PrivacyLog.program == "/usr/bin/log")
        #expect(PrivacyLog.streamArguments == ["stream", "--style", "ndjson", "--predicate", PrivacyLog.predicate])
        #expect(PrivacyLog.proofArguments == ["show", "--last", "1d", "--style", "ndjson", "--predicate", PrivacyLog.predicate])
        #expect(PrivacyLog.predicate == #"subsystem == "com.apple.TCC" AND category == "access" AND eventMessage BEGINSWITH "AUTHREQ_""#)
    }
}

@Suite("Privacy prompts: which requests wait") struct PrivacyPromptTrackerTests {
    private func feed(_ t: inout PrivacyPromptTracker, _ text: String, at: Double) { if let l = PrivacyLogLine.parse(text) { t.apply(l, at: at) } }

    @Test func aRequestThatLivesHalfASecondWithNoResultIsLookedForAndThenWaits() {
        var t = PrivacyPromptTracker()
        feed(&t, ctx("1.1"), at: 10); feed(&t, attribution("1.1", responsible: 3000, accessing: 4001), at: 10.01)
        #expect(t.due(at: 10.49).isEmpty, "not yet")
        let due = t.due(at: 10.5)
        #expect(due.count == 1 && due[0].request == "1.1" && due[0].pids == [4001])
        #expect(t.waitingPanes.isEmpty, "looked for, not found yet")
        t.found(request: "1.1", pane: "w01:p2")
        #expect(t.waitingPanes == ["w01:p2"])
        #expect(t.due(at: 99).isEmpty, "looked for once")
        feed(&t, result("1.1", 2), at: 40)
        #expect(t.waitingPanes.isEmpty && t.pendingCount == 0)
    }

    @Test func aRequestAnsweredAtOnceNeverShows() {
        var t = PrivacyPromptTracker()
        feed(&t, ctx("2.1"), at: 0); feed(&t, attribution("2.1", responsible: 1, accessing: 4001), at: 0.002); feed(&t, result("2.1", 2), at: 0.004)
        #expect(t.due(at: 5).isEmpty && t.waitingPanes.isEmpty && t.pendingCount == 0)
    }

    @Test func aRequestAnsweredWhileTheLookRanIsGoneAndTheLateAnswerDoesNothing() {
        var t = PrivacyPromptTracker()
        feed(&t, ctx("3.1"), at: 0); feed(&t, attribution("3.1", responsible: 1, accessing: 4001), at: 0.01)
        #expect(t.due(at: 1).count == 1)
        feed(&t, result("3.1", 0), at: 1.1)
        t.found(request: "3.1", pane: "w01:p2")
        #expect(t.waitingPanes.isEmpty)
    }

    @Test func aRequestFromAProcessUnderNoPaneNeverShows() {
        var t = PrivacyPromptTracker()
        feed(&t, ctx("4.1"), at: 0); feed(&t, attribution("4.1", responsible: 1, accessing: 9999), at: 0.01)
        #expect(t.due(at: 1).count == 1)
        t.found(request: "4.1", pane: nil)
        #expect(t.waitingPanes.isEmpty && t.due(at: 9).isEmpty)
    }

    @Test func onlyTheFileAreaServicesCount() {
        var t = PrivacyPromptTracker()
        for (i, service) in ["kTCCServiceMicrophone", "kTCCServiceCamera", "kTCCServiceAccessibility", "kTCCServiceAppleEvents"].enumerated() {
            feed(&t, ctx("5.\(i)", service), at: 0); feed(&t, attribution("5.\(i)", responsible: 1, accessing: 4001), at: 0.01)
        }
        #expect(t.pendingCount == 0 && t.due(at: 9).isEmpty)
        for (i, service) in ["kTCCServiceSystemPolicyAppData", "kTCCServiceSystemPolicyAllFiles", "kTCCServiceSystemPolicyDesktopFolder", "kTCCServiceSystemPolicyDocumentsFolder", "kTCCServiceSystemPolicyDownloadsFolder", "kTCCServiceSystemPolicyNetworkVolumes", "kTCCServiceSystemPolicyRemovableVolumes"].enumerated() {
            feed(&t, ctx("6.\(i)", service), at: 0)
        }
        #expect(t.pendingCount == 7)
    }

    @Test func aRequestWithNoAskingProcessIsNotLookedFor() {
        var t = PrivacyPromptTracker()
        feed(&t, ctx("7.1"), at: 0)
        #expect(t.due(at: 9).isEmpty)
        feed(&t, attribution("7.1", responsible: 1, accessing: 4001), at: 9.5)
        #expect(t.due(at: 9.5).count == 1)
    }

    @Test func linesForARequestWeNeverSawAreIgnored() {
        var t = PrivacyPromptTracker()
        feed(&t, attribution("8.1", responsible: 1, accessing: 4001), at: 0)
        feed(&t, result("8.1", 2), at: 0.1)
        #expect(t.pendingCount == 0)
        t.found(request: "8.1", pane: "w01:p2")
        #expect(t.waitingPanes.isEmpty)
    }

    @Test func oneSearchsSeveralRequestsMakeOneMarkThatGoesWhenTheLastIsAnswered() {
        var t = PrivacyPromptTracker()
        for id in ["9.1", "9.2", "9.3"] { feed(&t, ctx(id), at: 0); feed(&t, attribution(id, responsible: 1, accessing: 4001), at: 0.01) }
        #expect(t.due(at: 1).count == 3)
        for id in ["9.1", "9.2", "9.3"] { t.found(request: id, pane: "w01:p2") }
        #expect(t.waitingPanes == ["w01:p2"])
        feed(&t, result("9.1", 2), at: 5); feed(&t, result("9.3", 2), at: 5)
        #expect(t.waitingPanes == ["w01:p2"], "one is still open")
        feed(&t, result("9.2", 2), at: 6)
        #expect(t.waitingPanes.isEmpty)
    }

    @Test func twoPanesWaitingAreBothMarked() {
        var t = PrivacyPromptTracker()
        feed(&t, ctx("10.1"), at: 0); feed(&t, attribution("10.1", responsible: 1, accessing: 4001), at: 0.01)
        feed(&t, ctx("10.2"), at: 0); feed(&t, attribution("10.2", responsible: 1, accessing: 5001), at: 0.01)
        t.found(request: "10.1", pane: "w01:p2"); t.found(request: "10.2", pane: "w02:p1")
        #expect(t.waitingPanes == ["w01:p2", "w02:p1"])
    }

    @Test func theLogReaderEndingLeavesNoRowWaitingForGood() {
        var t = PrivacyPromptTracker()
        feed(&t, ctx("11.1"), at: 0); feed(&t, attribution("11.1", responsible: 1, accessing: 4001), at: 0.01)
        t.found(request: "11.1", pane: "w01:p2")
        #expect(t.waitingPanes == ["w01:p2"])
        t.readerEnded()
        #expect(t.waitingPanes.isEmpty && t.pendingCount == 0 && t.due(at: 99).isEmpty)
    }

    @Test func aWaitEndsWhenEveryAskingProcessHasGoneAndNoResultLineCame() {
        var t = PrivacyPromptTracker()
        feed(&t, ctx("13.1"), at: 0); feed(&t, attributionNoResponsible("13.1", accessing: 4001, requesting: 4000), at: 0.01)
        feed(&t, ctx("13.2"), at: 0); feed(&t, attribution("13.2", responsible: 1, accessing: 5001), at: 0.01)
        feed(&t, ctx("13.3"), at: 0)                                   // no attribution yet: nothing to ask the kernel about
        t.found(request: "13.1", pane: "w01:p2"); t.found(request: "13.2", pane: "w02:p1")
        #expect(t.waitingPanes == ["w01:p2", "w02:p1"])
        // Ctrl-C at the first command: both of its processes are gone, the second command still runs.
        t.dropEnded(isAlive: { $0 == 5001 })
        #expect(t.waitingPanes == ["w02:p1"], "the first row is no longer marked")
        #expect(t.pendingCount == 2, "the request with no asking process yet is kept")
        // One of two asking processes alive keeps the wait (the dialog is held by the one that is left).
        var u = PrivacyPromptTracker()
        feed(&u, ctx("13.4"), at: 0); feed(&u, attributionNoResponsible("13.4", accessing: 4001, requesting: 4000), at: 0.01)
        u.found(request: "13.4", pane: "w01:p2")
        u.dropEnded(isAlive: { $0 == 4000 })
        #expect(u.waitingPanes == ["w01:p2"])
        u.dropEnded(isAlive: { _ in false })
        #expect(u.waitingPanes.isEmpty && u.pendingCount == 0 && u.due(at: 99).isEmpty)
        // A late result line for a request that was dropped does nothing.
        feed(&u, result("13.4", 2), at: 50)
        #expect(u.pendingCount == 0)
    }

    @Test func aFloodOfRequestsIsBoundedAndTheOldestGoFirst() {
        var t = PrivacyPromptTracker()
        for i in 0..<(PrivacyPromptTracker.maxRequests + 100) { feed(&t, ctx("f.\(i)"), at: Double(i)) }
        #expect(t.pendingCount == PrivacyPromptTracker.maxRequests)
        feed(&t, attribution("f.0", responsible: 1, accessing: 4001), at: 700)      // the oldest was dropped: its attribution finds nothing
        feed(&t, attribution("f.600", responsible: 1, accessing: 4001), at: 700)
        #expect(t.due(at: 9999).map(\.request) == ["f.600"])
    }

    @Test func theMarkIsOnlyAsBigAsWhatWaits() {
        var t = PrivacyPromptTracker()
        #expect(PrivacyPromptTracker.patienceSeconds == 0.5 && PrivacyWords.waiting == "waiting on a macOS prompt")
        #expect(t.waitingPanes.isEmpty && t.pendingCount == 0)
        t.readerEnded()
        #expect(t.waitingPanes.isEmpty)
    }
}

@Suite("Privacy prompts: which pane holds the process") struct PaneOfProcessTests {
    private let table = [ProcessEdge(pid: 100, ppid: 1), ProcessEdge(pid: 101, ppid: 100), ProcessEdge(pid: 102, ppid: 101),
                         ProcessEdge(pid: 200, ppid: 1), ProcessEdge(pid: 201, ppid: 200), ProcessEdge(pid: 300, ppid: 1)]

    @Test func theShellItselfOrAnythingBelowItIsThePanes() {
        let roots: [(pane: String, shell: Int32)] = [("w01:p1", 100), ("w01:p2", 200)]
        #expect(PaneOfProcess.find(100, roots: roots, table: table) == "w01:p1")
        #expect(PaneOfProcess.find(102, roots: roots, table: table) == "w01:p1")
        #expect(PaneOfProcess.find(201, roots: roots, table: table) == "w01:p2")
    }

    @Test func ofSeveralProcessesTheFirstThatIsUnderAPaneDecides() {
        let roots: [(pane: String, shell: Int32)] = [("w01:p1", 100), ("w01:p2", 200)]
        #expect(PaneOfProcess.find([300, 201, 102], roots: roots, table: table) == "w01:p2", "300 is under none, 201 is the second pane's")
        #expect(PaneOfProcess.find([102, 201], roots: roots, table: table) == "w01:p1")
        #expect(PaneOfProcess.find([300, 1], roots: roots, table: table) == nil)
        #expect(PaneOfProcess.find([], roots: roots, table: table) == nil)
    }

    @Test func aProcessUnderNoPaneOrNoRootsIsNobodys() {
        let roots: [(pane: String, shell: Int32)] = [("w01:p1", 100)]
        #expect(PaneOfProcess.find(300, roots: roots, table: table) == nil)
        #expect(PaneOfProcess.find(1, roots: roots, table: table) == nil, "the parent of a shell is not in its tree")
        #expect(PaneOfProcess.find(102, roots: [], table: table) == nil)
        #expect(PaneOfProcess.find(0, roots: roots, table: table) == nil && PaneOfProcess.find(-3, roots: roots, table: table) == nil)
    }

    @Test func whenTwoTreesHoldItTheFirstPaneWins() {
        let nested: [(pane: String, shell: Int32)] = [("outer", 100), ("inner", 101)]
        #expect(PaneOfProcess.find(102, roots: nested, table: table) == "outer")
    }
}

@Suite("Privacy log: a real log file, when one is named") struct PrivacyLogProofTests {
    /// The lab proof (README "Waiting on a macOS prompt"): with `CONN_PRIVACY_PROOF_LOG` naming a file made by the read-only `log show` command in `PrivacyLog.proofArguments`, every request line of
    /// it must read, and the attribution lines must give an asking process. Only counts are asserted and printed; nothing from the file is kept. With no variable (every ordinary run) it does nothing.
    @Test func everyContextAndResultReadsAndEveryAttributionGivesAnAskingProcess() throws {
        guard let path = ProcessInfo.processInfo.environment["CONN_PRIVACY_PROOF_LOG"], !path.isEmpty else { return }
        let text = try String(contentsOfFile: path, encoding: .utf8)
        var contexts = 0, contextsRead = 0, attributions = 0, attributionsRead = 0, results = 0, resultsRead = 0, fileArea = 0
        for raw in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let l = String(raw)
            if l.contains("AUTHREQ_CTX:") { contexts += 1; if case .context(_, let service)? = PrivacyLogLine.parse(l) { contextsRead += 1; if service.hasPrefix(PrivacyPromptTracker.servicePrefix) { fileArea += 1 } } }
            else if l.contains("AUTHREQ_ATTRIBUTION:") { attributions += 1; if PrivacyLogLine.parse(l) != nil { attributionsRead += 1 } }
            else if l.contains("AUTHREQ_RESULT:") { results += 1; if PrivacyLogLine.parse(l) != nil { resultsRead += 1 } }
        }
        print("privacy proof: contexts \(contextsRead)/\(contexts), file-area \(fileArea), attributions \(attributionsRead)/\(attributions), results \(resultsRead)/\(results)")
        #expect(contexts > 0 && contextsRead == contexts)
        #expect(results > 0 && resultsRead == results)
        // A line that has neither `accessing` nor `requesting` gives no process to look under; the proof counts them (on the owner's Mac every one of a day's attribution lines gave one).
        #expect(attributions > 0 && Double(attributionsRead) / Double(attributions) > 0.99)
    }
}
