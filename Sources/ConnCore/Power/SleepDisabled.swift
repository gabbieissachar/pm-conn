import Foundation
import Combine
import Darwin
import IOKit

/// The value macOS reports for `pmset -g`'s SleepDisabled line.
public enum SleepDisabledState: Equatable, Sendable {
    case unknown
    case allowed(raw: String)
    case disabled(raw: String)

    public var isKnown: Bool {
        switch self {
        case .unknown: return false
        case .allowed, .disabled: return true
        }
    }

    public var isDisabled: Bool? {
        switch self {
        case .unknown: return nil
        case .allowed: return false
        case .disabled: return true
        }
    }

    public var rawLine: String? {
        switch self {
        case .unknown: return nil
        case .allowed(let raw), .disabled(let raw): return raw
        }
    }

    public var label: String {
        switch self {
        case .unknown: return "Sleep: unknown"
        case .allowed: return "Sleep: allowed"
        case .disabled: return "Sleep: disabled"
        }
    }

    public var tooltip: String {
        switch self {
        case .unknown:
            return "SleepDisabled is unavailable. Conn could not read it from pmset -g or from the kernel."
        case .allowed(let raw):
            return "\(raw). Normal sleep is allowed. Click to turn sleep off: the Mac will then not sleep even with the lid closed."
        case .disabled(let raw):
            return "\(raw). The Mac will not sleep even with the lid closed. Turn sleep back on before putting the Mac in a bag. Click to allow sleep again."
        }
    }

    public var toggleTarget: Bool? {
        switch self {
        case .unknown: return nil
        case .allowed: return true
        case .disabled: return false
        }
    }
}

public enum SleepDisabledParser {
    /// Parse only a whole `SleepDisabled 0` or `SleepDisabled 1` field.
    /// Missing, malformed and other values remain unknown rather than becoming the safe-looking 0 state.
    public static func parse(_ output: String) -> SleepDisabledState {
        guard let (raw, fields) = firstField(in: output) else { return .unknown }
        guard fields.count >= 2 else { return .unknown }
        switch fields[1] {
        case "0": return .allowed(raw: raw)
        case "1": return .disabled(raw: raw)
        default: return .unknown
        }
    }

    /// True when the output has a SleepDisabled field at all, well formed or not.
    public static func hasField(_ output: String) -> Bool { firstField(in: output) != nil }

    /// The line added when `pmset -g` lists no SleepDisabled field and the kernel's power domain gives the value instead.
    public static func kernelLine(disabled: Bool) -> String {
        "SleepDisabled \(disabled ? "1" : "0") (read from the kernel, pmset -g has no such line)"
    }

    /// `pmset -g` output, completed from the kernel's value when it has no SleepDisabled field. Some Macs leave the line out while
    /// the kernel's power domain still has the value. A field that is there, even a malformed one, is left as it is, so it still
    /// reads as unknown; so is a missing field when the kernel gives no value.
    public static func completed(_ output: String, kernelSleepDisabled: Bool?) -> String {
        guard !hasField(output), let kernelSleepDisabled else { return output }
        let separator = output.isEmpty || output.hasSuffix("\n") ? "" : "\n"
        return output + separator + kernelLine(disabled: kernelSleepDisabled) + "\n"
    }

    private static func firstField(in output: String) -> (raw: String, fields: [Substring])? {
        for line in output.split(whereSeparator: \.isNewline) {
            let raw = line.trimmingCharacters(in: .whitespacesAndNewlines)
            let fields = raw.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard let first = fields.first, first.caseInsensitiveCompare("SleepDisabled") == .orderedSame else { continue }
            return (raw, fields)
        }
        return nil
    }
}

/// Reads the SleepDisabled property of the kernel's power domain (IOPMrootDomain), which `pmset -a disablesleep` sets.
/// Any user can read it; nothing here changes a setting.
public enum KernelSleepDisabled {
    public static func read() -> Bool? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceNameMatching("IOPMrootDomain"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        return boolean(from: IORegistryEntryCreateCFProperty(service, "SleepDisabled" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue())
    }

    /// Only a real boolean counts: a number, a string or nothing stays unknown.
    public static func boolean(from value: CFTypeRef?) -> Bool? {
        guard let value, CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
        return CFBooleanGetValue(unsafeBitCast(value, to: CFBoolean.self))
    }
}

public enum SleepDisabledReadResult: Equatable, Sendable {
    case success(String)
    case failed(String)
}

public enum SleepDisabledSetResult: Equatable, Sendable {
    /// The change was made; `via` says which way the approval came.
    case succeeded(via: SleepChangeRoute)
    case cancelled
    case failed(String)
}

/// How a change to SleepDisabled gets its administrator approval.
public enum SleepChangeRoute: Equatable, Sendable {
    /// `sudo` with Touch ID (a `pam_tid` line in `/etc/pam.d/sudo_local`); the macOS password prompt is the fallback.
    case touchID
    /// The macOS administrator password prompt (AppleScript), the way the toggle always worked.
    case password

    /// Said in the status bar's tooltip while the state is known.
    public var tooltip: String {
        switch self {
        case .touchID:
            return "A click goes straight to Touch ID, or to your password if Touch ID does not work."
        case .password:
            return "A click goes straight to the password prompt (Touch ID for sudo is off: \(TouchIDForSudo.sudoLocalPath) has no pam_tid line)."
        }
    }

    /// Said after Conn changed the setting.
    public var lastChangeNote: String {
        switch self {
        case .touchID: return "The last change from Conn used Touch ID."
        case .password: return "The last change from Conn used the password prompt."
        }
    }
}

/// Reads `/etc/pam.d/sudo_local` to see whether `sudo` accepts Touch ID. It only reads; nothing here changes sudo's settings.
public enum TouchIDForSudo {
    public static let sudoLocalPath = "/etc/pam.d/sudo_local"

    public static func route(forSudoLocal contents: String?) -> SleepChangeRoute {
        guard let contents else { return .password }
        return isEnabled(inSudoLocal: contents) ? .touchID : .password
    }

    /// True when an `auth` line makes `pam_tid.so` enough on its own (`sufficient`, or a bracket control that ends the check on success).
    /// A commented-out line, `optional`, `required` and `requisite` do not count: sudo would still ask for a password.
    public static func isEnabled(inSudoLocal contents: String) -> Bool {
        for rawLine in contents.split(whereSeparator: \.isNewline) {
            let line = rawLine.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
            var fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard fields.count >= 3, fields[0] == "auth" else { continue }
            fields.removeFirst()
            var control = fields.removeFirst()
            if control.hasPrefix("[") {
                while !control.hasSuffix("]"), !fields.isEmpty { control += " " + fields.removeFirst() }
            }
            guard let module = fields.first else { continue }
            let name = module.split(separator: "/").last.map(String.init) ?? module
            guard name == "pam_tid.so" || name.hasPrefix("pam_tid.so.") else { continue }
            if control == "sufficient" { return true }
            if control.hasPrefix("[") && (control.contains("success=done") || control.contains("success=ok")) { return true }
        }
        return false
    }

    public static func read(at path: String = sudoLocalPath) -> SleepChangeRoute {
        route(forSudoLocal: try? String(contentsOfFile: path, encoding: .utf8))
    }
}

/// The command seam keeps the state machine testable without running pmset, sudo or showing an administrator prompt.
public protocol SleepDisabledCommandRunning: Sendable {
    func readPowerSettings() async -> SleepDisabledReadResult
    func setSleepDisabled(_ disabled: Bool) async -> SleepDisabledSetResult
    /// How the next change would get approved. Reads the sudo settings only.
    func changeRoute() async -> SleepChangeRoute
}

extension SleepDisabledCommandRunning {
    public func changeRoute() async -> SleepChangeRoute { .password }
}

/// Reads `pmset -g` and changes only SleepDisabled. A change goes through `sudo` when it accepts Touch ID, and through the macOS
/// administrator password prompt (AppleScript) when it does not, or when Touch ID was cancelled or is not there.
///
/// Why plain `sudo` and never `sudo -A`: `pam_tid.so` (macOS 26.4) looks for sudo's "askpass-enabled" flag and, when it is set,
/// debug-logs "sudo askpass mode, not showing UI" and steps aside (PAM_AUTHINFO_UNAVAIL), so a password helper would switch Touch ID off. It also shows its
/// prompt only from a login (Aqua) session, which a Conn launched from the Dock or Finder is in. With no terminal and no helper
/// sudo cannot ask for a password, so a failed Touch ID ends at once and the password prompt follows.
public struct SystemSleepDisabledRunner: SleepDisabledCommandRunning, Sendable {
    public static let pmsetExecutable = URL(fileURLWithPath: "/usr/bin/pmset")
    public static let osascriptExecutable = URL(fileURLWithPath: "/usr/bin/osascript")
    public static let sudoExecutable = URL(fileURLWithPath: "/usr/bin/sudo")

    public var pmset: URL
    public var osascript: URL
    public var sudo: URL
    public var sudoLocal: URL
    /// A read of `pmset -g`, which must answer quickly.
    public var timeout: TimeInterval
    /// Touch ID through sudo: time to reach the sensor, not a command's run time.
    public var touchIDTimeout: TimeInterval
    /// The macOS password prompt: time to type a password. (It shared the 5 second read limit before, so the prompt was closed under a typist.)
    public var promptTimeout: TimeInterval
    /// What the sudo child inherits, before `SUDO_ASKPASS` is taken out.
    public var environment: [String: String]
    /// The kernel's SleepDisabled value, asked only when `pmset -g` lists no SleepDisabled line.
    public var kernelSleepDisabled: @Sendable () -> Bool?

    public init(pmset: URL = SystemSleepDisabledRunner.pmsetExecutable,
                osascript: URL = SystemSleepDisabledRunner.osascriptExecutable,
                sudo: URL = SystemSleepDisabledRunner.sudoExecutable,
                sudoLocal: URL = URL(fileURLWithPath: TouchIDForSudo.sudoLocalPath),
                timeout: TimeInterval = 5,
                touchIDTimeout: TimeInterval = 60,
                promptTimeout: TimeInterval = 120,
                environment: [String: String] = ProcessInfo.processInfo.environment,
                kernelSleepDisabled: @escaping @Sendable () -> Bool? = { KernelSleepDisabled.read() }) {
        self.pmset = pmset
        self.osascript = osascript
        self.sudo = sudo
        self.sudoLocal = sudoLocal
        self.timeout = timeout
        self.touchIDTimeout = touchIDTimeout
        self.promptTimeout = promptTimeout
        self.environment = environment
        self.kernelSleepDisabled = kernelSleepDisabled
    }

    public func readPowerSettings() async -> SleepDisabledReadResult {
        let me = self
        return await Task.detached(priority: .utility) { me.readBlocking() }.value
    }

    public func setSleepDisabled(_ disabled: Bool) async -> SleepDisabledSetResult {
        let me = self
        return await Task.detached(priority: .userInitiated) { me.setBlocking(disabled: disabled) }.value
    }

    public func changeRoute() async -> SleepChangeRoute { currentRoute() }

    /// The sudo arguments for one change: ignore any cached sudo approval (`-k`, so every change asks again and none is left behind),
    /// then one fixed command. Never `-A` (it switches Touch ID off), never `-S`, never a rule that skips the approval.
    public static func sudoArguments(pmset: URL, disabled: Bool) -> [String] {
        ["-k", pmset.path, "-a", "disablesleep", disabled ? "1" : "0"]
    }

    /// The environment for sudo: the same, without `SUDO_ASKPASS`, which would put sudo in askpass mode and so turn Touch ID off.
    public static func sudoEnvironment(from base: [String: String]) -> [String: String] {
        base.filter { $0.key != "SUDO_ASKPASS" }
    }

    private func currentRoute() -> SleepChangeRoute {
        TouchIDForSudo.read(at: sudoLocal.path)
    }

    private func readBlocking() -> SleepDisabledReadResult {
        let result = execute(pmset, arguments: ["-g"], timeout: timeout)
        if let error = result.launchError { return .failed(error) }
        if result.timedOut { return .failed("pmset -g did not finish in time") }
        guard result.status == 0 else { return .failed(Self.firstLine(result.output)) }
        if SleepDisabledParser.hasField(result.output) { return .success(result.output) }
        return .success(SleepDisabledParser.completed(result.output, kernelSleepDisabled: kernelSleepDisabled()))
    }

    private func setBlocking(disabled: Bool) -> SleepDisabledSetResult {
        if currentRoute() == .touchID {
            let attempt = execute(sudo, arguments: Self.sudoArguments(pmset: pmset, disabled: disabled),
                                  environment: Self.sudoEnvironment(from: environment), timeout: touchIDTimeout)
            if attempt.launchError == nil, !attempt.timedOut, attempt.status == 0 { return .succeeded(via: .touchID) }
            // The sensor was not touched in time: sudo may still be waiting (a root process, which Conn cannot always stop), so do not
            // put a second prompt on top of it.
            if attempt.timedOut { return .failed("Touch ID did not finish in time") }
            // Touch ID was cancelled or is not available (no sensor reachable, lid closed): sudo cannot ask for a password without a
            // terminal, so it ended at once. Nothing was changed; ask for the password the way the toggle always did.
        }
        return passwordPrompt(disabled: disabled)
    }

    private func passwordPrompt(disabled: Bool) -> SleepDisabledSetResult {
        let command = "\(pmset.path) -a disablesleep \(disabled ? "1" : "0")"
        let script = "do shell script \"\(Self.appleScriptEscaped(command))\" with administrator privileges"
        let result = execute(osascript, arguments: ["-e", script], timeout: promptTimeout)
        if let error = result.launchError { return .failed(error) }
        if result.timedOut { return .failed("the administrator prompt did not finish in time") }
        if result.status == 0 { return .succeeded(via: .password) }
        let lower = result.output.lowercased()
        if lower.contains("user canceled") || lower.contains("user cancelled") || lower.contains("-128") {
            return .cancelled
        }
        return .failed(Self.firstLine(result.output))
    }

    private static func appleScriptEscaped(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    private struct Outcome: Sendable {
        var status: Int32
        var output: String
        var timedOut: Bool
        var launchError: String?
    }

    /// Run one fixed system command with bounded output and a timeout.
    private func execute(_ executable: URL, arguments: [String], environment: [String: String]? = nil, timeout: TimeInterval) -> Outcome {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let environment { process.environment = environment }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        let buffer = LockedPowerBuffer(limit: 64 * 1024)
        pipe.fileHandleForReading.readabilityHandler = { handle in
            if !buffer.takeAvailable(from: handle) { handle.readabilityHandler = nil }
        }
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do {
            try process.run()
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            return Outcome(status: -1, output: "", timedOut: false, launchError: error.localizedDescription)
        }

        var timedOut = false
        if exited.wait(timeout: .now() + max(0.1, timeout)) == .timedOut {
            timedOut = true
            process.terminate()
            if exited.wait(timeout: .now() + 1) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                _ = exited.wait(timeout: .now() + 1)
            }
        }
        pipe.fileHandleForReading.readabilityHandler = nil
        // A read already under way keeps its bytes first, and a handler call that was only on its way reads nothing: it must not touch the pipe once the drain below has made it
        // non-blocking (the read fails with "resource temporarily unavailable" and Foundation raises an exception that ends the process).
        buffer.close()
        let descriptor = pipe.fileHandleForReading.fileDescriptor
        _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
        var bytes = [UInt8](repeating: 0, count: 8192)
        while true {
            let count = read(descriptor, &bytes, bytes.count)
            if count > 0 { buffer.append(Data(bytes[0..<count])) }
            else { break }
        }
        return Outcome(status: timedOut ? -1 : process.terminationStatus, output: buffer.string, timedOut: timedOut, launchError: nil)
    }

    private static func firstLine(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
        return String(line.prefix(160))
    }
}

private final class LockedPowerBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private let limit: Int

    private var closed = false

    init(limit: Int) { self.limit = limit }

    func append(_ value: Data) {
        lock.lock(); defer { lock.unlock() }
        guard data.count < limit else { return }
        data.append(value.prefix(limit - data.count))
    }

    /// Read what is there and keep it as one step under the lock; false when the stream has ended or the buffer was closed (nothing is read then).
    func takeAvailable(from handle: FileHandle) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if closed { return false }
        let value = handle.availableData
        if value.isEmpty { return false }
        if data.count < limit { data.append(value.prefix(limit - data.count)) }
        return true
    }

    /// Returns once a `takeAvailable` that was running has kept its bytes; every later call reads nothing.
    func close() { lock.lock(); closed = true; lock.unlock() }

    var string: String {
        lock.lock(); defer { lock.unlock() }
        return String(decoding: data, as: UTF8.self)
    }
}

@MainActor
public final class SleepDisabledController: ObservableObject {
    public let runner: any SleepDisabledCommandRunning
    @Published public private(set) var state: SleepDisabledState = .unknown
    @Published public private(set) var isRefreshing = false
    @Published public private(set) var isChanging = false
    @Published public private(set) var feedback: String?
    /// How the next change would be approved, read from the sudo settings at each refresh (Touch ID or the password prompt).
    @Published public private(set) var route: SleepChangeRoute = .password
    /// How Conn's last change was approved, so the bar can show whether Touch ID really worked. Nil until Conn makes one.
    @Published public private(set) var lastChange: SleepChangeRoute?

    public init(runner: any SleepDisabledCommandRunning) { self.runner = runner }

    public var isBusy: Bool { isRefreshing || isChanging }
    public var canToggle: Bool { state.isKnown && !isBusy }
    /// What a click on the bar item asks for: the opposite of what is shown, and nothing while the state is unknown or a change or read is under way.
    public var clickTarget: Bool? { canToggle ? state.toggleTarget : nil }
    public var displayText: String { feedback ?? state.label }
    public var tooltip: String {
        var parts = [state.tooltip]
        if state.isKnown { parts.append(route.tooltip) }
        if let lastChange { parts.append(lastChange.lastChangeNote) }
        if let feedback { parts.append(feedback) }
        return parts.joined(separator: " ")
    }

    public func refresh() async {
        guard !isRefreshing, !isChanging else { return }
        await readNow()
    }

    public func toggle() async {
        guard let target = state.toggleTarget else {
            feedback = "Sleep: unavailable"
            return
        }
        await set(disabled: target)
    }

    public func set(disabled: Bool) async {
        guard !isRefreshing, !isChanging else { return }
        guard let current = state.isDisabled else {
            feedback = "Sleep: unavailable"
            return
        }
        guard current != disabled else { return }
        isChanging = true
        let result = await runner.setSleepDisabled(disabled)
        isChanging = false
        await readNow()
        switch result {
        case .succeeded(let via):
            lastChange = via
            feedback = nil
        case .cancelled:
            feedback = "Sleep: unchanged (prompt cancelled)"
        case .failed:
            feedback = "Sleep: change failed"
        }
    }

    private func readNow() async {
        isRefreshing = true
        let result = await runner.readPowerSettings()
        switch result {
        case .success(let output): state = SleepDisabledParser.parse(output)
        case .failed: state = .unknown
        }
        route = await runner.changeRoute()
        isRefreshing = false
        feedback = nil
    }
}
