import Foundation

public struct QuotaAxiRunner: Sendable {
    public static let arguments = ["--provider", "claude", "--full", "--json", "--no-credential-refresh", "--max-age", "1m"]
    public struct Outcome: Equatable, Sendable { public var status: Int32; public var output: String; public var timedOut: Bool; public var launchError: String? }
    public var timeout: TimeInterval
    private let environment: [String: String]
    private let homeFolder: String
    private let userName: String
    private let isExecutable: @Sendable (String) -> Bool
    private let folderHas: @Sendable (String) -> Bool
    private let listHome: @Sendable () -> [String]

    public init(environment: [String: String] = ProcessInfo.processInfo.environment, homeFolder: String = NSHomeDirectory(), userName: String = NSUserName(),
                isExecutable: @escaping @Sendable (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) },
                folderHas: @escaping @Sendable (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
                listHome: @escaping @Sendable () -> [String] = { (try? FileManager.default.contentsOfDirectory(atPath: NSHomeDirectory())) ?? [] }, timeout: TimeInterval = 60) {
        self.environment = environment; self.homeFolder = homeFolder; self.userName = userName; self.isExecutable = isExecutable; self.folderHas = folderHas; self.listHome = listHome; self.timeout = timeout
    }
    /// Why the tool could not be run, in plain words for the hover text. The first one says where Conn looked, without the person's name or full home folder.
    public static let notFoundReason = "quota-axi was not found in ~/.local/bin, /opt/homebrew/bin, /usr/local/bin, the Nix profile folders or the PATH"
    public static let overrideReason = "CONN_QUOTA_AXI does not name a program Conn can run"
    public static let notStartedReason = "quota-axi was found but could not be started"

    /// The one ordered list of folders a tool is looked for in. `executable()` walks it for `quota-axi` and `callEnvironment()` makes it the child's PATH
    /// (where the child finds `node`), so the two cannot disagree. An app started from the desktop has only the short system PATH, so the tool folders
    /// come first and the process's own entries after them. Absolute folders only: nothing is run from a relative one.
    public func toolFolders() -> [String] {
        var folders = [homeFolder + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", homeFolder + "/.nix-profile/bin"]
        if userName.range(of: "^[A-Za-z0-9_][A-Za-z0-9._-]*$", options: .regularExpression) != nil { folders.append("/etc/profiles/per-user/\(userName)/bin") }
        folders.append("/run/current-system/sw/bin")
        folders += environment["PATH", default: "/usr/bin:/bin"].split(separator: ":").map(String.init)
        folders += ["/usr/bin", "/bin"]
        var seen = Set<String>()
        return folders.filter { $0.hasPrefix("/") && seen.insert($0).inserted }
    }
    /// `CONN_QUOTA_AXI`, when set, is the only candidate and must be an absolute path: a wrong override never falls through to the real tool.
    public func executable() -> URL? {
        if let direct = environment["CONN_QUOTA_AXI"] { return direct.hasPrefix("/") && isExecutable(direct) ? URL(fileURLWithPath: direct) : nil }
        return toolFolders().map { $0 + "/quota-axi" }.first(where: isExecutable).map(URL.init(fileURLWithPath:))
    }
    public func otherAccountFolders() -> [String] {
        let primary = URL(fileURLWithPath: homeFolder).appendingPathComponent(".claude").standardizedFileURL.path
        var candidates = listHome().filter { $0.hasPrefix(".claude") && $0 != ".claude" }.sorted().map { homeFolder + "/" + $0 }
        if let value = environment["CLAUDE_CONFIG_DIR"], value.hasPrefix("/") { candidates.append(value) }
        candidates += (environment["CONN_READER_CLAUDE_HOMES"] ?? "").split(separator: ":").map(String.init)
        var seen = Set([primary]); return candidates.filter { path in
            guard path.hasPrefix("/"), seen.insert(path).inserted else { return false }
            return folderHas(path + "/projects") || folderHas(path + "/sessions")
        }
    }
    public func callEnvironment() -> [String: String] {
        var result = environment
        result["PATH"] = toolFolders().joined(separator: ":")
        if result["NODE_EXTRA_CA_CERTS"] == nil && FileManager.default.fileExists(atPath: "/etc/ssl/cert.pem") { result["NODE_EXTRA_CA_CERTS"] = "/etc/ssl/cert.pem" }
        let folders = otherAccountFolders(); if !folders.isEmpty && result["QUOTA_AXI_CLAUDE_PROFILES"] == nil { result["QUOTA_AXI_CLAUDE_PROFILES"] = folders.joined(separator: ":") }
        return result
    }
    public func run() -> Outcome {
        guard let executable = executable() else { return Outcome(status: -1, output: "", timedOut: false, launchError: environment["CONN_QUOTA_AXI"] == nil ? Self.notFoundReason : Self.overrideReason) }
        let p = Process(), pipe = Pipe(), output = QuotaOutputBuffer(); p.executableURL = executable; p.arguments = Self.arguments; p.environment = callEnvironment(); p.standardInput = FileHandle.nullDevice; p.standardOutput = pipe; p.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { handle in
            if !output.take(from: handle) { handle.readabilityHandler = nil }
        }
        // Set before the start. `waitUntilExit()` is not used: for a child that ends at once it can miss the exit and never return.
        let exited = DispatchSemaphore(value: 0); p.terminationHandler = { _ in exited.signal() }
        do { try p.run() } catch { pipe.fileHandleForReading.readabilityHandler = nil; return Outcome(status: -1, output: "", timedOut: false, launchError: Self.notStartedReason) }
        let timedOut = exited.wait(timeout: .now() + timeout) == .timedOut
        if timedOut { p.terminate(); if exited.wait(timeout: .now() + 1) == .timedOut { kill(p.processIdentifier, SIGKILL); _ = exited.wait(timeout: .now() + 1) } }
        pipe.fileHandleForReading.readabilityHandler = nil
        output.takeRest(from: pipe.fileHandleForReading)
        // -1 after a timeout: a child that not even the forced signal has ended has no status to ask for, and asking would end the app.
        return Outcome(status: timedOut ? -1 : p.terminationStatus, output: output.value, timedOut: timedOut, launchError: nil)
    }
}

private final class QuotaOutputBuffer: @unchecked Sendable {
    private let lock = NSLock(); private var data = Data(); private var overflow = false; private var closed = false
    private func keep(_ bytes: Data) { if data.count + bytes.count > 1_048_576 { overflow = true }; if data.count < 1_048_576 { data.append(bytes.prefix(1_048_576 - data.count)) } }
    /// Read what is there and keep it as one step under the lock. False when the stream has ended or the rest was already taken (nothing is read then).
    func take(from handle: FileHandle) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if closed { return false }
        let bytes = handle.availableData
        if bytes.isEmpty { return false }
        keep(bytes); return true
    }
    /// After the wait: keep what is still in the pipe, without waiting, so a program the child left behind cannot hold the read up. It runs after a `take`
    /// that was under way, and every later `take` reads nothing: `availableData` on an empty pipe that no longer blocks raises an exception that ends the app.
    func takeRest(from handle: FileHandle) {
        lock.lock(); defer { lock.unlock() }
        closed = true
        let descriptor = handle.fileDescriptor
        _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
        var chunk = [UInt8](repeating: 0, count: 8192)
        while !overflow {   // a program left behind that keeps writing ends this at the limit
            let count = read(descriptor, &chunk, chunk.count)
            if count <= 0 { break }
            keep(Data(chunk[0..<count]))
        }
    }
    var value: String { lock.lock(); defer { lock.unlock() }; return overflow ? "quota-axi answer exceeded 1 MiB" : String(decoding: data, as: UTF8.self) }
}
