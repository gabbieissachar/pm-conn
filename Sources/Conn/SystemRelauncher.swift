// The real "Relaunch Conn" (README "The native reader"): a helper process waits for this one to end and then opens the same bundle again as a normal launch (`RelaunchPlan`). The
// helper is started first, and the quit second. `NSApp.terminate` does not return when the quit goes ahead, so what follows it runs only when the quit was cancelled (the Editor
// asks about unsaved changes and the answer was Cancel): then the helper is stopped, so Conn does not reopen later, when it is quit some other way.
import AppKit
import ConnCore

@MainActor
final class SystemRelauncher: AppRelauncher {
    func relaunch() -> RelaunchResult {
        switch RelaunchPlan.command(processID: ProcessInfo.processInfo.processIdentifier, bundlePath: Bundle.main.bundleURL.path, scripted: Runtime.config.isScriptedLaunch) {
        case .failure(let why):
            return .refused(why.words)
        case .success(let command):
            let helper = Process()
            helper.executableURL = URL(fileURLWithPath: command.executable)
            helper.arguments = command.arguments
            helper.standardInput = FileHandle.nullDevice
            helper.standardOutput = FileHandle.nullDevice
            helper.standardError = FileHandle.nullDevice
            do { try helper.run() } catch { return .refused("Conn could not start the relaunch: \(error.localizedDescription)") }
            NSApp.terminate(nil)
            if helper.isRunning { helper.terminate() }
            return .cancelled
        }
    }
}
