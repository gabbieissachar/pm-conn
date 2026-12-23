// The Claude Haiku cleanup pass (Y5), through the Claude API or the LiteLLM gateway. The dictated words are sent to the endpoint, so this pass is off until the owner
// turns it on, and it reads its key and endpoint only from the environment or the macOS Keychain, never from a file or a setting of Conn's own:
//   key:      ANTHROPIC_API_KEY (sent as x-api-key), else ANTHROPIC_AUTH_TOKEN (sent as a bearer token, a gateway's virtual key), else the Keychain generic password
//             with service `conn-dictation-haiku` and account `key` (sent as x-api-key);
//   endpoint: from the same place as the key: ANTHROPIC_BASE_URL for a key from the environment, the Keychain item with the same service and account `endpoint` for a
//             key from the Keychain, else https://api.anthropic.com. A key is never sent to an address another source named.
// A Conn opened from the Dock has no shell environment, so the Keychain is the usual route. Whether a key exists is asked without reading it (the environment, or a
// Keychain query for attributes only, which cannot prompt); the secret is read only when a cleanup runs, held in a local, and kept out of every description, error and
// log. Conn never creates, writes or stores the item.
import Foundation
import Security

public protocol KeychainReading: Sendable {
    /// Whether a generic password item exists. Attributes only: it never reads the secret and never shows a prompt.
    func exists(service: String, account: String) -> Bool
    /// The item's secret. The first read by an app that did not make the item may ask the owner for access.
    func read(service: String, account: String) -> String?
}

public struct SystemKeychain: KeychainReading {
    public init() {}

    public func exists(service: String, account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account,
            kSecReturnAttributes as String: true, kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &out)
        return status == errSecSuccess || status == errSecInteractionNotAllowed
    }

    public func read(service: String, account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account,
            kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public struct HaikuCredentials: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public static let keychainService = "conn-dictation-haiku"
    public static let keychainKeyAccount = "key"
    public static let keychainEndpointAccount = "endpoint"
    public static let defaultEndpoint = "https://api.anthropic.com"
    public static let defaultModel = "claude-haiku-5-5"

    public enum Source: Equatable, Sendable {
        case apiKeyVariable, tokenVariable, keychain
    }

    public let source: Source?
    private let environment: [String: String]
    private let keychain: KeychainReading

    /// Looks at where a key could come from. Reads no secret.
    public init(environment: [String: String], keychain: KeychainReading) {
        self.environment = environment
        self.keychain = keychain
        func set(_ name: String) -> Bool { !(environment[name] ?? "").trimmingCharacters(in: .whitespaces).isEmpty }
        if set("ANTHROPIC_API_KEY") { source = .apiKeyVariable }
        else if set("ANTHROPIC_AUTH_TOKEN") { source = .tokenVariable }
        else if keychain.exists(service: Self.keychainService, account: Self.keychainKeyAccount) { source = .keychain }
        else { source = nil }
    }

    public var isAvailable: Bool { source != nil }

    public var model: String {
        let m = (environment["CONN_DICTATION_HAIKU_MODEL"] ?? "").trimmingCharacters(in: .whitespaces)
        return m.isEmpty ? Self.defaultModel : m
    }

    /// The secret and how to send it. Reads the environment or the Keychain now; the caller keeps it in a local and lets it go.
    func secret() -> (value: String, header: String)? {
        switch source {
        case .apiKeyVariable?: return environment["ANTHROPIC_API_KEY"].map { ($0.trimmingCharacters(in: .whitespacesAndNewlines), "x-api-key") }
        case .tokenVariable?: return environment["ANTHROPIC_AUTH_TOKEN"].map { ($0.trimmingCharacters(in: .whitespacesAndNewlines), "Authorization") }
        case .keychain?: return keychain.read(service: Self.keychainService, account: Self.keychainKeyAccount).map { ($0, "x-api-key") }
        case nil: return nil
        }
    }

    /// The messages endpoint. It comes from the same place as the key: a key from the environment goes only to ANTHROPIC_BASE_URL or the default, and a key from the
    /// Keychain only to the Keychain's endpoint item or the default. Another program can add a Keychain item or set a variable, so a key must never be sent to an
    /// address that a different source named (the security review of this pass). An address that is not https (or http on this Mac) is refused, so a typo cannot
    /// send the words across a network in the clear.
    func messagesURL() -> URL? {
        var base: String
        switch source {
        case .apiKeyVariable?, .tokenVariable?: base = (environment["ANTHROPIC_BASE_URL"] ?? "").trimmingCharacters(in: .whitespaces)
        case .keychain?: base = (keychain.read(service: Self.keychainService, account: Self.keychainEndpointAccount) ?? "").trimmingCharacters(in: .whitespaces)
        case nil: return nil
        }
        if base.isEmpty { base = Self.defaultEndpoint }
        while base.hasSuffix("/") { base.removeLast() }
        guard let url = URL(string: base.hasSuffix("/v1") ? base + "/messages" : base + "/v1/messages"), let scheme = url.scheme?.lowercased(), let host = url.host, !host.isEmpty else { return nil }
        let local = host == "localhost" || host == "127.0.0.1" || host == "::1"
        return scheme == "https" || (scheme == "http" && local) ? url : nil
    }

    public var description: String { "HaikuCredentials(source: \(source.map { "\($0)" } ?? "none"))" }
    public var debugDescription: String { description }
}

public struct HaikuCleanup: CleanupPass {
    private let credentials: HaikuCredentials
    private let session: URLSession
    private let timeout: TimeInterval

    public init(credentials: HaikuCredentials, session: URLSession = .shared, timeout: TimeInterval = 20) {
        self.credentials = credentials; self.session = session; self.timeout = timeout
    }

    public var id: CleanupPassID { .haiku }
    public var title: String { "Claude Haiku" }

    public func availability() async -> CleanupAvailability {
        credentials.isAvailable ? .available : .unavailable("No key found: set ANTHROPIC_API_KEY or add the Keychain item (README, Dictation).")
    }

    /// The request this pass would send, for a test to read. Never logged or kept.
    func request(for text: String, names: [String]) -> URLRequest? {
        guard let url = credentials.messagesURL(), let secret = credentials.secret(), !secret.value.isEmpty else { return nil }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.setValue(secret.header == "Authorization" ? "Bearer \(secret.value)" : secret.value, forHTTPHeaderField: secret.header)
        let body: [String: Any] = [
            "model": credentials.model,
            "max_tokens": CleanupRules.tokenCap(for: text),
            "temperature": 0,
            "system": CleanupRules.instructions(names: names),
            "messages": [["role": "user", "content": "Input: \(text)"]],
        ]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return request
    }

    static func answer(in data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let content = root["content"] as? [[String: Any]] else { return nil }
        return content.first(where: { ($0["type"] as? String) == "text" })?["text"] as? String
    }

    public func clean(_ text: String, names: [String]) async throws -> String {
        guard credentials.isAvailable else { throw CleanupFailure.unavailable("No key found.") }
        guard let request = request(for: text, names: names) else { throw CleanupFailure.failed("The key or the address could not be read.") }
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw CleanupFailure.failed("Claude Haiku gave no answer.") }
            switch http.statusCode {
            case 200..<300:
                guard let answer = Self.answer(in: data) else { throw CleanupFailure.failed("Claude Haiku's answer was not readable.") }
                return answer
            case 401, 403: throw CleanupFailure.failed("Claude Haiku did not accept the key (\(http.statusCode)).")
            case 429: throw CleanupFailure.failed("Claude Haiku is rate limited right now.")
            case 500...: throw CleanupFailure.failed("Claude Haiku had a service error (\(http.statusCode)).")
            default: throw CleanupFailure.failed("Claude Haiku refused the request (\(http.statusCode)).")
            }
        } catch let e as CleanupFailure {
            throw e
        } catch let e as URLError {
            throw CleanupFailure.failed(e.code == .timedOut ? "Claude Haiku took too long." : "Claude Haiku could not be reached.")
        } catch {
            throw CleanupFailure.failed("Claude Haiku could not be reached.")
        }
    }
}
