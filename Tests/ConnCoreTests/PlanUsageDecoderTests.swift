import Foundation
import Testing
@testable import ConnCore

@Suite("Plan usage: reading quota-axi's report") struct PlanUsageDecoderTests {
    let home = "/Users/example"
    let now = ISO8601DateFormatter().date(from: "2026-12-21T14:32:00Z")!
    let sample = #"{"providers":[{"provider":"claude","windows":[{"id":"five_hour","percentUsed":42,"resetsAt":"2026-12-21T16:46:00Z","pace":{"status":"on_pace"}},{"id":"seven_day","percentUsed":61,"pace":{"status":"ahead"}},{"id":"model:fable","percentUsed":12}],"state":{"status":"fresh","refreshedAt":"2026-12-21T14:31:40Z"}},{"provider":"claude","accountLocator":{"kind":"config-dir","path":"/Users/example/.claude-personal-2"},"windows":[{"id":"five_hour","percentUsed":76}],"state":{"status":"fresh"}}]}"#

    func decode(_ string: String) -> PlanReadOutcome { PlanUsageDecoder.decode(Data(string.utf8), homeFolder: home, now: now) }

    @Test func readsBothWindowsOfTheWorkAccount() {
        guard case .report(let report) = decode(sample) else { Issue.record("expected report"); return }
        #expect(report.accounts.map(\.label) == ["work", "personal 2"])
        #expect(report.accounts[0].five?.percentUsed == 42)
        #expect(report.accounts[0].week?.percentUsed == 61)
        #expect(report.accounts[0].readAt == ISO8601DateFormatter().date(from: "2026-12-21T14:31:40Z"))
    }

    @Test func labelsAFolderByItsNameAfterDotClaude() {
        #expect(PlanUsageDecoder.label(folderName: ".claude-personal-2", primary: false) == "personal 2")
        #expect(PlanUsageDecoder.label(folderName: ".claude-org2", primary: false) == "org2")
        #expect(PlanUsageDecoder.label(folderName: ".claude--", primary: false) == "account")
        #expect(PlanUsageDecoder.label(folderName: ".claude_Team.A", primary: false) == "Team.A")
        #expect(PlanUsageDecoder.label(folderName: ".claude", primary: true) == "work")
    }

    @Test func ordersWorkFirstThenByFolderName() {
        guard case .report(let report) = decode(sample) else { Issue.record("expected report"); return }
        #expect(report.accounts.map(\.id) == [".claude", ".claude-personal-2"])
    }
    @Test func twoFoldersWithTheSameLabelAreToldApartByTheirFolderName() {
        guard case .report(let report) = decode(#"{"providers":[{"provider":"claude","accountLocator":{"path":"/Users/example/.claude-team-a"},"windows":[{"id":"five_hour","percentUsed":10}],"state":{"status":"fresh"}},{"provider":"claude","accountLocator":{"path":"/Users/example/.claude_team-a"},"windows":[{"id":"five_hour","percentUsed":20}],"state":{"status":"fresh"}}]}"#) else { Issue.record("expected report"); return }
        #expect(report.accounts.count == 2)
        #expect(report.accounts[0].label != report.accounts[1].label)
    }

    @Test func takesAFolderWithNoLocatorAsThePrimary() {
        guard case .report(let report) = decode(#"{"providers":[{"provider":"claude","windows":[{"id":"five_hour","percentUsed":42}],"state":{"status":"fresh"}}]}"#) else { Issue.record("expected report"); return }
        #expect(report.accounts.first?.primary == true)
    }

    @Test func aStaleLaneHasNoNumbersAndKeepsItsOlderReadingTime() {
        guard case .report(let report) = decode(#"{"providers":[{"provider":"claude","windows":[{"id":"five_hour","percentUsed":42}],"state":{"status":"stale","refreshedAt":"2026-12-21T14:00:00Z"}}]}"#) else { Issue.record("expected report"); return }
        #expect(report.accounts.first?.five == nil)
        #expect(report.accounts.first?.noReading?.lastReadAt == ISO8601DateFormatter().date(from: "2026-12-21T14:00:00Z"))
    }

    @Test func wordsTheCauseOfNoReading() {
        guard case .report(let report) = decode(#"{"providers":[{"provider":"claude","state":{"status":"auth_required","error":"credentials_expired","authStatus":"expired_refreshable"},"attempts":[] }]}"#) else { Issue.record("expected report"); return }
        #expect(report.accounts.first?.noReading?.code == .expired)
    }

    @Test func aWindowWithoutAPercentIsNil() {
        guard case .report(let report) = decode(#"{"providers":[{"provider":"claude","windows":[{"id":"five_hour","resetsAt":"bad"}],"state":{"status":"fresh"}}]}"#) else { Issue.record("expected report"); return }
        #expect(report.accounts.first?.five?.percentUsed == nil)
        #expect(report.accounts.first?.five?.resetsAt == nil)
    }

    @Test func noClaudeLaneIsAFailure() {
        guard case .failed(let failure) = decode(#"{"providers":[]}"#) else { Issue.record("expected failure"); return }
        #expect(failure.reason == "no Claude account was found in quota-axi's answer")
    }

    @Test func notJsonIsAFailure() {
        guard case .failed = decode("not json") else { Issue.record("expected failure"); return }
    }
}
