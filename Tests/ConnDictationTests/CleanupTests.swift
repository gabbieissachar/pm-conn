// The cleanup rules, the Claude Haiku pass over a stand-in network, the credential order, and (when the on-device model is available) one real Apple answer.
// No test here writes a file, reads the real Keychain or the real environment, or opens a connection: Haiku runs over a `URLProtocol` stand-in with placeholder values.
import Testing
import Foundation
@testable import ConnDictation

@Suite("Cleanup rules: what a pass is told and how its answer is judged") struct CleanupRuleTests {
    @Test func theTokenCapIsAboutFourTimesTheWords() {
        #expect(CleanupRules.tokenCap(for: "") == 24)
        #expect(CleanupRules.tokenCap(for: "one two three four five") == 5 * 4 + 24)
    }

    @Test func theInstructionsCarryTheGlossaryAndTheJobs() {
        let t = CleanupRules.instructions(names: ["leader-demo", "Herdr"])
        #expect(t.contains("Glossary: leader-demo, Herdr"))
        #expect(t.contains("spoken symbols") && t.contains("Vietnamese stays Vietnamese") && t.contains("Do not answer"))
        let many = CleanupRules.instructions(names: (0..<300).map { "n\($0)" })
        #expect(many.contains("n99") && !many.contains("n100"), "the glossary is the same list of at most 100 names")
    }

    @Test func anEchoedFormatAndWrappingQuotesAreStripped() {
        let raw = "run dot slash run dot sh"
        #expect(CleanupRules.sanitize("Output: run ./run.sh", raw: raw) == "run ./run.sh")
        #expect(CleanupRules.sanitize("Input: run dot slash run dot sh\nOutput: run ./run.sh", raw: raw) == "run ./run.sh")
        #expect(CleanupRules.sanitize("\"run ./run.sh\"", raw: raw) == "run ./run.sh")
        #expect(CleanupRules.sanitize("Message: run ./run.sh", raw: raw) == "run ./run.sh")
        #expect(CleanupRules.sanitize("run ./run.sh\n", raw: raw) == "run ./run.sh")
        // A message that merely contains the word is left whole.
        #expect(CleanupRules.sanitize("print Output: of the test", raw: "print output of the test") == "print Output: of the test")
    }

    @Test func aOneLineMessageStaysOneLineAndAMultiLineOneKeepsItsBreaks() {
        #expect(CleanupRules.sanitize("a\nb", raw: "a b") == "a b")
        #expect(CleanupRules.sanitize("a\nb", raw: "a\nb") == "a\nb")
    }

    @Test func theVerdictSortsAnswersIntoSuggestedUnchangedAndRejected() {
        let raw = "ask leader key note to run arc on again"
        #expect(CleanupRules.verdict(raw: raw, answer: "ask leader-keynote to run Archon again") == .suggest("ask leader-keynote to run Archon again"))
        #expect(CleanupRules.verdict(raw: raw, answer: "  " + raw + "\n") == .unchanged)
        #expect(CleanupRules.verdict(raw: raw, answer: "") == .rejected("The suggestion came back empty."))
        // The scout's telegraphic cut: "Codex stop wait Herder".
        if case .rejected = CleanupRules.verdict(raw: "please ask the codex worker to stop and wait for the Herdr session", answer: "Codex stop") {} else { Issue.record("a cut-down answer was suggested") }
        // A runaway: dashes until the context was full.
        let runaway = (0..<500).map { _ in "-" }.joined(separator: " ")
        if case .rejected = CleanupRules.verdict(raw: "stop now", answer: runaway) {} else { Issue.record("a runaway answer was suggested") }
    }

    @Test func aShortMessageMayBeCutToOneWordWithoutBeingRejected() {
        #expect(CleanupRules.verdict(raw: "uh yes", answer: "Yes") == .suggest("Yes"))
    }
}

@Suite("Claude Haiku pass over a stand-in network", .serialized) struct HaikuCleanupTests {
    final class Keychain: KeychainReading, @unchecked Sendable {
        private let lock = NSLock()
        var items: [String: String]
        private(set) var reads = 0
        init(_ items: [String: String] = [:]) { self.items = items }
        func exists(service: String, account: String) -> Bool { items["\(service)/\(account)"] != nil }
        func read(service: String, account: String) -> String? { lock.withLock { reads += 1 }; return items["\(service)/\(account)"] }
    }

    final class Stand: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, Data))?
        nonisolated(unsafe) static var seen: [URLRequest] = []
        nonisolated(unsafe) static var bodies: [Data] = []
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            Self.seen.append(request)
            if let stream = request.httpBodyStream {
                stream.open(); defer { stream.close() }
                var data = Data(); var buf = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable { let n = stream.read(&buf, maxLength: buf.count); if n <= 0 { break }; data.append(buf, count: n) }
                Self.bodies.append(data)
            } else { Self.bodies.append(request.httpBody ?? Data()) }
            guard let handler = Self.handler else { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)); return }
            let (status, data) = handler(request)
            if status == -1 { client?.urlProtocol(self, didFailWithError: URLError(.timedOut)); return }
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    private func session() -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [Stand.self]
        Stand.seen = []; Stand.bodies = []; Stand.handler = nil
        return URLSession(configuration: c)
    }

    private let placeholder = "placeholder-value"
    private func answerJSON(_ text: String) -> Data { try! JSONSerialization.data(withJSONObject: ["content": [["type": "text", "text": text]]]) }

    @Test func theRequestGoesToTheMessagesEndpointWithTheNamedHeadersAndCarriesTheDictatedWordsAndTheGlossary() async throws {
        let creds = HaikuCredentials(environment: ["ANTHROPIC_API_KEY": placeholder], keychain: Keychain())
        let pass = HaikuCleanup(credentials: creds, session: session())
        Stand.handler = { _ in (200, self.answerJSON("Output: run ./run.sh --fixture")) }
        let out = try await pass.clean("run dot slash run dot sh dash dash fixture", names: ["leader-demo", "fm-send"])
        #expect(out == "Output: run ./run.sh --fixture", "the pass returns the raw answer; the rules sanitize it")
        #expect(CleanupRules.verdict(raw: "run dot slash run dot sh dash dash fixture", answer: out) == .suggest("run ./run.sh --fixture"))
        let req = try #require(Stand.seen.first)
        #expect(req.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(req.httpMethod == "POST")
        #expect(req.value(forHTTPHeaderField: "x-api-key") == placeholder)
        #expect(req.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
        #expect(req.value(forHTTPHeaderField: "Authorization") == nil)
        let body = try #require(JSONSerialization.jsonObject(with: Stand.bodies[0]) as? [String: Any])
        #expect(body["model"] as? String == "claude-haiku-5-5")
        #expect(body["max_tokens"] as? Int == CleanupRules.tokenCap(for: "run dot slash run dot sh dash dash fixture"))
        let messages = try #require(body["messages"] as? [[String: String]])
        #expect(messages == [["role": "user", "content": "Input: run dot slash run dot sh dash dash fixture"]])
        // The glossary (the names list, up to 100 names) rides in the instructions: the README and the menu say so.
        #expect((body["system"] as? String)?.contains("Glossary: leader-demo, fm-send") == true)
        #expect(Set(body.keys) == ["model", "max_tokens", "temperature", "system", "messages"])
        let raw = String(data: Stand.bodies[0], encoding: .utf8) ?? ""
        #expect(!raw.contains(placeholder), "the key is a header, never in the body")
    }

    @Test func aGatewayTokenIsSentAsABearerTokenToTheGatewayAddress() async throws {
        let creds = HaikuCredentials(environment: ["ANTHROPIC_AUTH_TOKEN": placeholder, "ANTHROPIC_BASE_URL": "https://gateway.example.test/v1/", "CONN_DICTATION_HAIKU_MODEL": "claude-haiku-alias"], keychain: Keychain())
        let pass = HaikuCleanup(credentials: creds, session: session())
        Stand.handler = { _ in (200, self.answerJSON("ok")) }
        _ = try await pass.clean("x", names: [])
        let req = try #require(Stand.seen.first)
        #expect(req.url?.absoluteString == "https://gateway.example.test/v1/messages")
        #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer \(placeholder)")
        #expect(req.value(forHTTPHeaderField: "x-api-key") == nil)
        let body = try #require(JSONSerialization.jsonObject(with: Stand.bodies[0]) as? [String: Any])
        #expect(body["model"] as? String == "claude-haiku-alias")
    }

    @Test func theKeyOrderIsApiKeyThenTokenThenKeychain() {
        let kc = Keychain(["conn-dictation-haiku/key": "from-keychain"])
        #expect(HaikuCredentials(environment: ["ANTHROPIC_API_KEY": "a", "ANTHROPIC_AUTH_TOKEN": "t"], keychain: kc).source == .apiKeyVariable)
        #expect(HaikuCredentials(environment: ["ANTHROPIC_AUTH_TOKEN": "t"], keychain: kc).source == .tokenVariable)
        #expect(HaikuCredentials(environment: ["ANTHROPIC_API_KEY": "  "], keychain: kc).source == .keychain)
        #expect(HaikuCredentials(environment: [:], keychain: Keychain()).source == nil)
    }

    @Test func aKeyIsOnlyEverSentToTheEndpointOfItsOwnSource() {
        let kc = Keychain(["conn-dictation-haiku/key": "from-keychain", "conn-dictation-haiku/endpoint": "https://keychain.example.test"])
        // A key from the environment: its endpoint is the variable or the default, never the Keychain item (another program could have added one).
        #expect(HaikuCredentials(environment: ["ANTHROPIC_API_KEY": "a"], keychain: kc).messagesURL()?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(HaikuCredentials(environment: ["ANTHROPIC_API_KEY": "a", "ANTHROPIC_BASE_URL": "https://env.example.test"], keychain: kc).messagesURL()?.absoluteString == "https://env.example.test/v1/messages")
        // A key from the Keychain: the Keychain's endpoint, never the variable.
        #expect(HaikuCredentials(environment: [:], keychain: kc).messagesURL()?.absoluteString == "https://keychain.example.test/v1/messages")
        #expect(HaikuCredentials(environment: ["ANTHROPIC_BASE_URL": "https://env.example.test"], keychain: kc).messagesURL()?.absoluteString == "https://keychain.example.test/v1/messages")
        let onlyKey = Keychain(["conn-dictation-haiku/key": "from-keychain"])
        #expect(HaikuCredentials(environment: ["ANTHROPIC_BASE_URL": "https://env.example.test"], keychain: onlyKey).messagesURL()?.absoluteString == "https://api.anthropic.com/v1/messages")
        // No key at all: no address either.
        #expect(HaikuCredentials(environment: ["ANTHROPIC_BASE_URL": "https://env.example.test"], keychain: Keychain()).messagesURL() == nil)
    }

    @Test func withNoKeyTheOptionIsUnavailableAndNothingIsRead() async {
        let kc = Keychain()
        let creds = HaikuCredentials(environment: ["ANTHROPIC_BASE_URL": "https://x.example.test"], keychain: kc)
        let pass = HaikuCleanup(credentials: creds, session: session())
        #expect(!creds.isAvailable)
        #expect(await pass.availability().reason?.contains("No key found") == true)
        await #expect(throws: CleanupFailure.self) { try await pass.clean("x", names: []) }
        #expect(Stand.seen.isEmpty)
        #expect(kc.reads == 0)
    }

    @Test func askingWhetherAKeyExistsNeverReadsTheSecret() async {
        let kc = Keychain(["conn-dictation-haiku/key": placeholder])
        let creds = HaikuCredentials(environment: [:], keychain: kc)
        #expect(creds.isAvailable)
        #expect(await HaikuCleanup(credentials: creds, session: session()).availability() == .available)
        #expect(kc.reads == 0, "the secret is read only when a cleanup runs")
    }

    @Test func anAddressThatIsNotHttpsIsRefusedExceptOnThisMac() async {
        for bad in ["http://gateway.example.test", "ftp://x.example.test", "not a url", "https://"] {
            let creds = HaikuCredentials(environment: ["ANTHROPIC_API_KEY": placeholder, "ANTHROPIC_BASE_URL": bad], keychain: Keychain())
            #expect(creds.messagesURL() == nil, "\(bad)")
            await #expect(throws: CleanupFailure.self) { try await HaikuCleanup(credentials: creds, session: self.session()).clean("x", names: []) }
        }
        let local = HaikuCredentials(environment: ["ANTHROPIC_API_KEY": placeholder, "ANTHROPIC_BASE_URL": "http://127.0.0.1:4000"], keychain: Keychain())
        #expect(local.messagesURL()?.absoluteString == "http://127.0.0.1:4000/v1/messages")
        #expect(Stand.seen.isEmpty)
    }

    @Test func failuresBecomePlainSentencesWithoutTheKeyOrTheText() async {
        let creds = HaikuCredentials(environment: ["ANTHROPIC_API_KEY": placeholder], keychain: Keychain())
        let pass = HaikuCleanup(credentials: creds, session: session())
        let text = "private words about the party"
        let cases: [(Int, String)] = [(401, "did not accept the key"), (403, "did not accept the key"), (429, "rate limited"), (500, "service error"), (529, "service error"), (400, "refused the request"), (-1, "took too long")]
        for (status, fragment) in cases {
            Stand.handler = { _ in (status, Data("{\"error\":\"\(text) \(self.placeholder)\"}".utf8)) }
            do { _ = try await pass.clean(text, names: []); Issue.record("status \(status) did not throw") }
            catch let e as CleanupFailure {
                guard case let .failed(message) = e else { Issue.record("unexpected \(e)"); continue }
                #expect(message.contains(fragment), "\(status): \(message)")
                #expect(!message.contains(placeholder) && !message.contains("merger"), "the message holds neither the key nor the words")
                #expect(!"\(e)".contains(placeholder) && !"\(e)".contains("merger"))
            } catch { Issue.record("unexpected \(error)") }
        }
        Stand.handler = { _ in (200, Data("not json".utf8)) }
        await #expect(throws: CleanupFailure.self) { try await pass.clean(text, names: []) }
        Stand.handler = nil
        await #expect(throws: CleanupFailure.self) { try await pass.clean(text, names: []) }
    }

    @Test func nothingPrintsTheKey() {
        let creds = HaikuCredentials(environment: ["ANTHROPIC_API_KEY": placeholder], keychain: Keychain())
        #expect(!"\(creds)".contains(placeholder) && !String(reflecting: creds).contains(placeholder))
        #expect(!"\(HaikuCleanup(credentials: creds))".contains(placeholder))
    }
}

@Suite("Apple's on-device cleanup") struct AppleCleanupTests {
    @Test func aSpokenSymbolsMessageComesBackWithSymbolsWhenTheModelIsAvailable() async throws {
        let pass = AppleFoundationCleanup()
        let availability = await pass.availability()
        guard availability.isAvailable else { print("SKIP Apple cleanup test: \(availability.reason ?? "unavailable")"); return }
        let raw = "run dot slash run dot sh dash dash fixture"
        let answer = try await pass.clean(raw, names: ["leader-demo", "fm-send"])
        let verdict = CleanupRules.verdict(raw: raw, answer: answer)
        print("Apple cleanup test: \(verdict)")
        guard case let .suggest(text) = verdict else { Issue.record("not suggested: \(verdict)"); return }
        #expect(text.contains("run.sh"), "symbols: \(text)")
    }

    @Test func availabilityNeverThrowsAndNamesAReasonWhenOff() async {
        let a = await AppleFoundationCleanup().availability()
        if !a.isAvailable { #expect(!(a.reason ?? "").isEmpty) }
    }
}
