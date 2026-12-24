import Testing
import Foundation
import ConnCore

private actor StubSleepRunner: SleepDisabledCommandRunning {
    var reads: [SleepDisabledReadResult]
    var sets: [SleepDisabledSetResult]
    let route: SleepChangeRoute
    private(set) var targets: [Bool] = []

    init(reads: [SleepDisabledReadResult], sets: [SleepDisabledSetResult] = [], route: SleepChangeRoute = .password) {
        self.reads = reads
        self.sets = sets
        self.route = route
    }

    func readPowerSettings() async -> SleepDisabledReadResult {
        reads.isEmpty ? .failed("no more fixture reads") : reads.removeFirst()
    }

    func setSleepDisabled(_ disabled: Bool) async -> SleepDisabledSetResult {
        targets.append(disabled)
        return sets.isEmpty ? .succeeded(via: route) : sets.removeFirst()
    }

    func changeRoute() async -> SleepChangeRoute { route }

    func recordedTargets() -> [Bool] { targets }
}

@Suite("SleepDisabled") struct SleepDisabledTests {
    @Test func parserReadsAllowedAndDisabledValuesAndKeepsTheRawLine() {
        #expect(SleepDisabledParser.parse("System-wide power settings:\n SleepDisabled 0\n") == .allowed(raw: "SleepDisabled 0"))
        #expect(SleepDisabledParser.parse("SleepDisabled 1\n") == .disabled(raw: "SleepDisabled 1"))
        #expect(SleepDisabledParser.parse("sleepdisabled\t1") == .disabled(raw: "sleepdisabled\t1"))
    }

    @Test func parserTreatsMissingMalformedAndUnexpectedValuesAsUnknown() {
        for output in ["", "System-wide power settings:\n", "SleepDisabled", "SleepDisabled 2", "Other 1"] {
            #expect(SleepDisabledParser.parse(output) == .unknown)
        }
    }

    @Test func aFieldCountsAsPresentWhateverItsValue() {
        #expect(SleepDisabledParser.hasField("System-wide power settings:\n SleepDisabled\t\t1\n"))
        #expect(SleepDisabledParser.hasField("sleepdisabled 2"))
        #expect(SleepDisabledParser.hasField("SleepDisabled"))
        #expect(!SleepDisabledParser.hasField(""))
        #expect(!SleepDisabledParser.hasField("System-wide power settings:\nCurrently in use:\n sleep 1\n"))
        #expect(!SleepDisabledParser.hasField("NotSleepDisabled 1"))
    }

    @Test func aMissingLineIsCompletedFromTheKernelButAPresentOneIsNot() {
        let noLine = "System-wide power settings:\nCurrently in use:\n sleep                1\n"
        #expect(SleepDisabledParser.parse(SleepDisabledParser.completed(noLine, kernelSleepDisabled: false))
                == .allowed(raw: SleepDisabledParser.kernelLine(disabled: false)))
        #expect(SleepDisabledParser.parse(SleepDisabledParser.completed(noLine, kernelSleepDisabled: true))
                == .disabled(raw: SleepDisabledParser.kernelLine(disabled: true)))
        #expect(SleepDisabledParser.parse(SleepDisabledParser.completed("", kernelSleepDisabled: true))
                == .disabled(raw: SleepDisabledParser.kernelLine(disabled: true)))
        #expect(SleepDisabledParser.completed(noLine, kernelSleepDisabled: nil) == noLine)
        #expect(SleepDisabledParser.parse(SleepDisabledParser.completed(noLine, kernelSleepDisabled: nil)) == .unknown)
        // A malformed field is left alone, so it still reads unknown rather than taking the kernel's value.
        #expect(SleepDisabledParser.completed("SleepDisabled 2\n", kernelSleepDisabled: false) == "SleepDisabled 2\n")
        #expect(SleepDisabledParser.parse(SleepDisabledParser.completed("SleepDisabled\n", kernelSleepDisabled: false)) == .unknown)
        // A well formed line means the output is returned exactly as it is: nothing is appended.
        #expect(SleepDisabledParser.completed("SleepDisabled 1\n", kernelSleepDisabled: false) == "SleepDisabled 1\n")
        // pmset's own line wins over a kernel value that disagrees.
        #expect(SleepDisabledParser.parse(SleepDisabledParser.completed("SleepDisabled 1\n", kernelSleepDisabled: false))
                == .disabled(raw: "SleepDisabled 1"))
    }

    @Test func onlyARealBooleanIsAKernelValue() {
        #expect(KernelSleepDisabled.boolean(from: kCFBooleanTrue) == true)
        #expect(KernelSleepDisabled.boolean(from: kCFBooleanFalse) == false)
        #expect(KernelSleepDisabled.boolean(from: nil) == nil)
        #expect(KernelSleepDisabled.boolean(from: 1 as CFNumber) == nil)
        #expect(KernelSleepDisabled.boolean(from: "Yes" as CFString) == nil)
    }

    @Test func theKernelValueAgreesWithPmsetWhenBothAreThere() async {
        // Read only: the real `pmset -g` and the kernel's property. Skipped when either gives nothing (no power domain, no line).
        let pmsetText: String
        switch await SystemSleepDisabledRunner(kernelSleepDisabled: { nil }).readPowerSettings() {
        case .success(let text): pmsetText = text
        case .failed: return
        }
        guard let kernel = KernelSleepDisabled.read(), SleepDisabledParser.hasField(pmsetText) else { return }
        #expect(SleepDisabledParser.parse(pmsetText).isDisabled == kernel)
    }

    /// Stand-in `pmset` scripts in a temporary folder, so these never run the real `pmset`.
    private static func standInPmset(_ text: String, exitStatus: Int = 0, in folder: URL) throws -> URL {
        let url = folder.appendingPathComponent("pmset-\(UUID().uuidString)")
        try "#!/bin/sh\nprintf '\(text)'\nexit \(exitStatus)\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    private static func withFolder<T>(_ body: (URL) async throws -> T) async throws -> T {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("conn-sleep-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        return try await body(folder)
    }

    /// Counts the calls a runner makes to its kernel read.
    private final class KernelCalls: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func answer(_ value: Bool?) -> Bool? { lock.lock(); defer { lock.unlock() }; count += 1; return value }
        var calls: Int { lock.lock(); defer { lock.unlock() }; return count }
    }

    @Test func theRunnerReadsTheKernelOnlyWhenPmsetListsNoSleepDisabledLine() async throws {
        try await Self.withFolder { folder in
            let without = try Self.standInPmset("System-wide power settings:\\n sleep 1\\n", in: folder)
            let with = try Self.standInPmset("System-wide power settings:\\n SleepDisabled\\t\\t1\\n", in: folder)
            let malformed = try Self.standInPmset("SleepDisabled 2\\n", in: folder)

            func state(_ pmset: URL, kernel: Bool?) async -> SleepDisabledState? {
                let result = await SystemSleepDisabledRunner(pmset: pmset, timeout: testWindow, kernelSleepDisabled: { kernel }).readPowerSettings()
                guard case .success(let output) = result else { return nil }
                return SleepDisabledParser.parse(output)
            }
            #expect(await state(without, kernel: false) == .allowed(raw: SleepDisabledParser.kernelLine(disabled: false)))
            #expect(await state(without, kernel: true) == .disabled(raw: SleepDisabledParser.kernelLine(disabled: true)))
            #expect(await state(without, kernel: nil) == .unknown)
            #expect(await state(with, kernel: false)?.isDisabled == true)
            #expect(await state(malformed, kernel: false) == .unknown)

            // The kernel is asked when pmset lists no field at all, and never when it lists one (even a malformed one).
            func calls(_ pmset: URL) async -> Int {
                let kernel = KernelCalls()
                _ = await SystemSleepDisabledRunner(pmset: pmset, timeout: testWindow, kernelSleepDisabled: { kernel.answer(false) }).readPowerSettings()
                return kernel.calls
            }
            #expect(await calls(without) == 1)
            #expect(await calls(with) == 0)
            #expect(await calls(malformed) == 0)
        }
    }

    @Test func aFailingPmsetStaysFailedEvenWhenTheKernelHasAValue() async throws {
        try await Self.withFolder { folder in
            let broken = try Self.standInPmset("pmset: broken\\n", exitStatus: 1, in: folder)
            let result = await SystemSleepDisabledRunner(pmset: broken, timeout: testWindow, kernelSleepDisabled: { false }).readPowerSettings()
            #expect(result == .failed("pmset: broken"))
        }
    }

    @Test @MainActor func aMacWithNoPmsetLineShowsTheKernelStateAndCanToggle() async throws {
        try await Self.withFolder { folder in
            let without = try Self.standInPmset("System-wide power settings:\\n sleep 1\\n", in: folder)
            let controller = SleepDisabledController(runner: SystemSleepDisabledRunner(pmset: without, timeout: testWindow, kernelSleepDisabled: { false }))
            await controller.refresh()
            #expect(controller.state.label == "Sleep: allowed")
            #expect(controller.state.toggleTarget == true)
            #expect(controller.canToggle)
            #expect(controller.tooltip.contains("read from the kernel"))

            let unreadable = SleepDisabledController(runner: SystemSleepDisabledRunner(pmset: without, timeout: testWindow, kernelSleepDisabled: { nil }))
            await unreadable.refresh()
            #expect(unreadable.state.label == "Sleep: unknown")
            #expect(!unreadable.canToggle)
            #expect(unreadable.tooltip.contains("kernel"))
        }
    }

    @Test @MainActor func stateMachineRefreshesThenChangesAndReadsBackTheRealState() async {
        let runner = StubSleepRunner(reads: [
            .success("SleepDisabled 0"),
            .success("SleepDisabled 1")
        ], sets: [.succeeded(via: .touchID)])
        let controller = SleepDisabledController(runner: runner)

        await controller.refresh()
        #expect(controller.state == .allowed(raw: "SleepDisabled 0"))
        #expect(controller.displayText == "Sleep: allowed")

        await controller.toggle()
        #expect(controller.state == .disabled(raw: "SleepDisabled 1"))
        #expect(controller.displayText == "Sleep: disabled")
        #expect(await runner.recordedTargets() == [true])
        #expect(controller.tooltip.contains("SleepDisabled 1"))
        #expect(controller.tooltip.contains("before putting the Mac in a bag"))
    }

    @Test @MainActor func cancelledPromptLeavesTheStateAloneAndExplainsItInTheBar() async {
        let runner = StubSleepRunner(reads: [
            .success("SleepDisabled 0"),
            .success("SleepDisabled 0")
        ], sets: [.cancelled])
        let controller = SleepDisabledController(runner: runner)

        await controller.refresh()
        await controller.set(disabled: true)

        #expect(controller.state == .allowed(raw: "SleepDisabled 0"))
        #expect(controller.displayText == "Sleep: unchanged (prompt cancelled)")
        #expect(await runner.recordedTargets() == [true])
    }

    @Test @MainActor func failedReadIsUnknownAndNeverGuessesAWriteTarget() async {
        let runner = StubSleepRunner(reads: [.failed("pmset failed")])
        let controller = SleepDisabledController(runner: runner)

        await controller.refresh()
        await controller.toggle()

        #expect(controller.state == .unknown)
        #expect(controller.displayText == "Sleep: unavailable")
        #expect(await runner.recordedTargets().isEmpty)
    }

    @Test @MainActor func theTooltipSaysHowAChangeIsApprovedWhileTheStateIsKnown() async {
        let touch = SleepDisabledController(runner: StubSleepRunner(reads: [.success("SleepDisabled 0")], route: .touchID))
        await touch.refresh()
        #expect(touch.route == .touchID)
        #expect(touch.tooltip.contains("SleepDisabled 0"))
        #expect(touch.tooltip.contains("A click goes straight to Touch ID, or to your password if Touch ID does not work."))

        let password = SleepDisabledController(runner: StubSleepRunner(reads: [.success("SleepDisabled 0")], route: .password))
        await password.refresh()
        #expect(password.route == .password)
        #expect(password.tooltip.contains("A click goes straight to the password prompt"))
        #expect(password.tooltip.contains("/etc/pam.d/sudo_local has no pam_tid line"))
        #expect(!password.tooltip.contains("straight to Touch ID"))
    }

    @Test @MainActor func anUnknownStateSaysNothingAboutAChange() async {
        let controller = SleepDisabledController(runner: StubSleepRunner(reads: [.failed("pmset failed")], route: .touchID))
        await controller.refresh()
        #expect(controller.tooltip == SleepDisabledState.unknown.tooltip)
    }

    @Test @MainActor func afterAChangeTheTooltipSaysWhichWayItWasApprovedAndACancelOrFailureSaysNothing() async {
        let runner = StubSleepRunner(reads: [
            .success("SleepDisabled 0"), .success("SleepDisabled 1"),   // refresh, then the read after the change
            .success("SleepDisabled 1"),                                // after the cancelled change
            .success("SleepDisabled 1"),                                // after the failed change
            .success("SleepDisabled 0")                                 // after the change that fell back to the password
        ], sets: [.succeeded(via: .touchID), .cancelled, .failed("boom"), .succeeded(via: .password)], route: .touchID)
        let controller = SleepDisabledController(runner: runner)
        #expect(controller.lastChange == nil)

        await controller.refresh()
        #expect(!controller.tooltip.contains("last change"))

        await controller.set(disabled: true)
        #expect(controller.lastChange == .touchID)
        #expect(controller.tooltip.contains("The last change from Conn used Touch ID."))

        await controller.set(disabled: false)
        #expect(controller.displayText == "Sleep: unchanged (prompt cancelled)")
        #expect(controller.lastChange == .touchID, "a cancelled change does not replace the note about the last one made")

        await controller.set(disabled: false)
        #expect(controller.displayText == "Sleep: change failed")
        #expect(controller.lastChange == .touchID)

        await controller.set(disabled: false)
        #expect(controller.lastChange == .password)
        #expect(controller.tooltip.contains("The last change from Conn used the password prompt."))
        #expect(!controller.tooltip.contains("used Touch ID"))
    }

    @Test @MainActor func theTooltipSaysWhatAClickDoesInEachStateAndThroughEachRoute() async {
        for route in [SleepChangeRoute.touchID, .password] {
            let allowed = SleepDisabledController(runner: StubSleepRunner(reads: [.success("SleepDisabled 0")], route: route))
            await allowed.refresh()
            #expect(allowed.tooltip.contains("Click to turn sleep off"))
            #expect(allowed.tooltip.contains("lid closed"), "the warning moved from the dialog to the tooltip")
            #expect(!allowed.tooltip.contains("Click to allow sleep again"))
            #expect(allowed.tooltip.contains("A click goes straight to"))

            let disabled = SleepDisabledController(runner: StubSleepRunner(reads: [.success("SleepDisabled 1")], route: route))
            await disabled.refresh()
            #expect(disabled.tooltip.contains("Click to allow sleep again."))
            #expect(disabled.tooltip.contains("before putting the Mac in a bag"))
            #expect(!disabled.tooltip.contains("Click to turn sleep off"))
            #expect(disabled.tooltip.contains("A click goes straight to"))
        }
    }

    @Test @MainActor func oneClickIsOneRequestToThePrivilegedCallInEachDirectionWithNothingBetween() async {
        for (start, end, target) in [("SleepDisabled 0", "SleepDisabled 1", true), ("SleepDisabled 1", "SleepDisabled 0", false)] {
            let runner = StubSleepRunner(reads: [.success(start), .success(end)], sets: [.succeeded(via: .touchID)], route: .touchID)
            let controller = SleepDisabledController(runner: runner)
            await controller.refresh()
            #expect(controller.canToggle)

            await controller.toggle()
            #expect(await runner.recordedTargets() == [target], "the click asks for exactly the opposite of what is shown, once")
            #expect(controller.state.isDisabled == target)
            #expect(controller.lastChange == .touchID)
        }
    }

    @Test @MainActor func theClickTargetIsTheOppositeOfWhatIsShownAndNothingWhileUnknown() async {
        let allowed = SleepDisabledController(runner: StubSleepRunner(reads: [.success("SleepDisabled 0")]))
        #expect(allowed.clickTarget == nil, "nothing is known before the first read")
        await allowed.refresh()
        #expect(allowed.clickTarget == true)

        let disabled = SleepDisabledController(runner: StubSleepRunner(reads: [.success("SleepDisabled 1")]))
        await disabled.refresh()
        #expect(disabled.clickTarget == false)

        let unknown = SleepDisabledController(runner: StubSleepRunner(reads: [.failed("pmset failed")]))
        await unknown.refresh()
        #expect(unknown.clickTarget == nil)
    }

    @Test @MainActor func aClickWhileTheStateIsUnknownAsksForNothing() async {
        let runner = StubSleepRunner(reads: [.failed("pmset failed")], route: .touchID)
        let controller = SleepDisabledController(runner: runner)
        await controller.refresh()
        #expect(!controller.canToggle)
        await controller.toggle()
        #expect(await runner.recordedTargets().isEmpty)
    }
}
