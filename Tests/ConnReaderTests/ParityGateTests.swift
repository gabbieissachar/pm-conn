// The parity gate for making the native reader the Reader column's default (E1; gate condition 4 of the planning notes): no `pending` line is
// left in `parity-exceptions.md`. A `pending` line is a page control the native reader does not have yet, or words differently, and no decision says so.
//
// This suite is run by hand, never as part of the normal run: it fails for as long as any such line stays, which is the point of a gate, and it is off unless asked for.
//
//   CONN_PARITY_GATE=1 ./test.sh --filter ConnReaderTests.ParityGateTests
//
// A plain `./test.sh` skips it, and `--skip ParityGateTests` leaves it out of a run that sets the variable.
import Foundation
import Testing

@Suite("Parity gate: no pending line is left (run by hand: CONN_PARITY_GATE=1)", .enabled(if: ParityGate.requested)) struct ParityGateTests {
    @Test func noPendingLineRemains() throws {
        let text = try #require(ParityFiles.read(ParityFiles.exceptionsPath), "\(ParityFiles.exceptionsPath) cannot be read")
        let lines = ParityFiles.exceptions(in: text)
        // A file that cannot be read as lines must not pass the gate as "none left".
        try #require(!lines.isEmpty && lines.allSatisfy { !$0.status.isEmpty }, "\(ParityFiles.exceptionsPath) has no lines inside its ```text fence, or a line without a status")
        let pending = lines.filter(\.isPending)
        #expect(pending.isEmpty, "\(ParityGate.summary(pending))")
    }
}

enum ParityGate {
    /// Set by whoever runs the gate (`CONN_PARITY_GATE=1`).
    static let requested = ProcessInfo.processInfo.environment["CONN_PARITY_GATE"] == "1"

    /// "N pending lines remain in parity-exceptions.md: Q10 112, Q4 30, unowned 55": how many are left, and how many for each slice or for nobody.
    static func summary(_ pending: [ParityException]) -> String {
        let counts = Dictionary(grouping: pending, by: \.slice).mapValues(\.count)
        let parts = counts.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
        return "\(pending.count) pending line\(pending.count == 1 ? "" : "s") remain\(pending.count == 1 ? "s" : "") in parity-exceptions.md: \(parts)"
    }
}
