// The engine: Apple's DictationTranscriber (the app-callable form of system dictation, on the device) fed Conn's names as contextual strings. It follows
// the scout's measured set-up: short-form content, punctuation, volatile results with frequent finalization, the names through `AnalysisContext`, assets
// through `AssetInventory`. It needs no speech-recognition permission for audio input, only the microphone's, and it never writes audio anywhere.
//
// The public API is the same on every system Conn supports; the macOS 26 types live in the gated internals, and an older system gets `.failed(.unsupported)`.
import AVFoundation
import Foundation
import Speech

public enum DictationFailure: Error, Equatable, Sendable {
    /// Older than macOS 26 (or iOS 26): there is no DictationTranscriber.
    case unsupported
    /// The language's speech model is not on this Mac. Nothing was downloaded; installing is an explicit action (`installAssets`).
    case assetsMissing(DictationLanguage)
    case microphoneDenied
    case microphoneRestricted
    case audio(String)
    case recognizer(String)
}

public enum DictationEvent: Equatable, Sendable {
    /// The press began; the recognizer is getting ready (audio is already being kept).
    case preparing
    /// The recognizer is running.
    case listening
    /// The words so far: `settled` will not change, `live` may.
    case text(settled: String, live: String)
    /// The press is over; this is everything that was heard (possibly empty). The stream ends after it.
    case finished(String)
    /// The press failed; the stream ends after it.
    case failed(DictationFailure)
}

public enum DictationAssetState: Equatable, Sendable {
    case installed
    /// Known to the system but not on this Mac yet.
    case downloadable
    case unsupported
    /// This system has no speech model API.
    case unavailable
}

/// One press. Read `events`; call `finish()` when the button goes up, or `cancel()` to throw the press away.
public final class DictationSession: @unchecked Sendable {
    public let events: AsyncStream<DictationEvent>
    let continuation: AsyncStream<DictationEvent>.Continuation
    private let lock = NSLock()
    private var finishAction: (@Sendable () async -> Void)?
    private var cancelAction: (@Sendable () async -> Void)?

    init() {
        let made = AsyncStream<DictationEvent>.makeStream()
        events = made.stream
        continuation = made.continuation
    }

    func attach(finish: @escaping @Sendable () async -> Void, cancel: @escaping @Sendable () async -> Void) {
        lock.withLock { finishAction = finish; cancelAction = cancel }
    }

    /// Stops the audio, lets the recognizer finish what it heard and ends the stream with `.finished`.
    public func finish() async {
        let f = lock.withLock { finishAction }
        await f?()
    }

    /// Stops the audio and ends the stream without a result.
    public func cancel() async {
        let c = lock.withLock { cancelAction }
        await c?()
    }
}

public final class AppleDictationEngine: @unchecked Sendable {
    public init() {}

    /// Whether this system has the API at all.
    public static var isSupported: Bool {
        if #available(macOS 26.0, iOS 26.0, *) { return true }
        return false
    }

    /// Whether the language's speech model is on this Mac. Asks the system which locales are installed, so it reserves nothing.
    public func assetState(for language: DictationLanguage) async -> DictationAssetState {
        guard #available(macOS 26.0, iOS 26.0, *) else { return .unavailable }
        return await AppleSpeech.assetState(language)
    }

    /// Downloads and installs the language's model through `AssetInventory`. Only ever called from an explicit action of the person (a menu item).
    public func installAssets(for language: DictationLanguage, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        guard #available(macOS 26.0, iOS 26.0, *) else { throw DictationFailure.unsupported }
        try await AppleSpeech.install(language, progress: progress)
    }

    /// Starts a press: audio is kept from the moment this returns while the recognizer gets ready, so the first words are not lost.
    public func begin(language: DictationLanguage, names: [String], source: DictationAudioSource) -> DictationSession {
        let session = DictationSession()
        guard #available(macOS 26.0, iOS 26.0, *) else {
            session.continuation.yield(.failed(.unsupported))
            session.continuation.finish()
            return session
        }
        let core = AppleSessionCore(session: session, language: language, names: Array(names.prefix(DictationNames.limit)), source: source)
        session.attach(finish: { await core.finish() }, cancel: { await core.cancel() })
        Task { await core.run() }
        return session
    }

    /// Gives back every locale this app reserved (the scout's note: reservations are per app, and the exact locale objects are released).
    public func releaseReservations() async {
        guard #available(macOS 26.0, iOS 26.0, *) else { return }
        await AppleSpeech.releaseAll()
    }
}

// MARK: - macOS 26 internals

@available(macOS 26.0, iOS 26.0, *)
enum AppleSpeech {
    static func transcriber(_ language: DictationLanguage) -> DictationTranscriber {
        DictationTranscriber(locale: language.locale, contentHints: [.shortForm], transcriptionOptions: [.punctuation],
                             reportingOptions: [.volatileResults, .frequentFinalization], attributeOptions: [])
    }

    static func assetState(_ language: DictationLanguage) async -> DictationAssetState {
        let supported = await DictationTranscriber.supportedLocales
        guard supported.contains(where: { sameLocale($0, language.locale) }) else { return .unsupported }
        let installed = await DictationTranscriber.installedLocales
        return installed.contains(where: { sameLocale($0, language.locale) }) ? .installed : .downloadable
    }

    static func sameLocale(_ a: Locale, _ b: Locale) -> Bool { a.identifier(.bcp47).lowercased() == b.identifier(.bcp47).lowercased() }

    private static let reservations = ReservationBook()

    /// Reserves the language's locale for this app and says whether its model is installed for use. The first call of a process gives back whatever else an
    /// earlier run left reserved.
    static func reserve(_ language: DictationLanguage) async -> Bool {
        await reservations.reserve(language.locale)
        return await AssetInventory.status(forModules: [transcriber(language)]) == .installed
    }

    static func releaseAll() async { await reservations.releaseAll() }

    static func install(_ language: DictationLanguage, progress: @escaping @Sendable (Double) -> Void) async throws {
        let module = transcriber(language)
        await reservations.reserve(language.locale)
        guard let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) else { progress(1); return }
        let observer = request.progress.observe(\.fractionCompleted) { p, _ in progress(p.fractionCompleted) }
        defer { observer.invalidate() }
        try await request.downloadAndInstall()
        progress(1)
    }
}

@available(macOS 26.0, iOS 26.0, *)
actor ReservationBook {
    private var firstUse = true

    func reserve(_ locale: Locale) async {
        if firstUse {
            firstUse = false
            for l in await AssetInventory.reservedLocales where !AppleSpeech.sameLocale(l, locale) { _ = await AssetInventory.release(reservedLocale: l) }
        }
        if await !AssetInventory.reservedLocales.contains(where: { AppleSpeech.sameLocale($0, locale) }) {
            _ = try? await AssetInventory.reserve(locale: locale)
        }
    }

    func releaseAll() async {
        for l in await AssetInventory.reservedLocales { _ = await AssetInventory.release(reservedLocale: l) }
        firstUse = true
    }
}

@available(macOS 26.0, iOS 26.0, *)
actor AppleSessionCore {
    private let session: DictationSession
    private let language: DictationLanguage
    private let names: [String]
    private let source: DictationAudioSource

    private var analyzer: SpeechAnalyzer?
    /// The audio the analyzer reads. Made with the core, before any await, so a release or a cancel that comes first has a stream to end.
    private let stream: AsyncStream<AnalyzerInput>
    private let input: AsyncStream<AnalyzerInput>.Continuation
    private var results: Task<Void, Never>?
    private var accumulator = ResultAccumulator()
    private var running = true
    private var started = false
    private var finishing = false
    private var ended = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []

    init(session: DictationSession, language: DictationLanguage, names: [String], source: DictationAudioSource) {
        self.session = session; self.language = language; self.names = names; self.source = source
        let made = AsyncStream<AnalyzerInput>.makeStream()
        stream = made.stream
        input = made.continuation
    }

    func run() async {
        session.continuation.yield(.preparing)
        let transcriber = AppleSpeech.transcriber(language)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else { return fail(.assetsMissing(language)) }
        // A cancel that came while the format was being asked for ends here, before the audio source is ever started.
        guard !ended else { return }
        let converter = DictationBufferConverter(output: format)
        let continuation = input
        // Audio is kept from here on, while the recognizer gets ready, so the first words are not lost. A press already released has no audio to keep: the source is not started
        // (it would open the microphone for nothing), and the stream is already finished, so the recognizer finalizes an empty input.
        if !finishing {
            do {
                try await source.start(deliver: { buffer in
                    if let out = converter.convert(buffer) { continuation.yield(AnalyzerInput(buffer: out)) }
                }, ended: {})
            } catch let e as DictationAudioError {
                return fail(Self.failure(e))
            } catch {
                return fail(.audio("The audio could not be started."))
            }
        }
        // A press released while the microphone was starting (a permission prompt, say) must not leave it running.
        if finishing || !running { source.stop() }
        guard running else { return }
        guard await AppleSpeech.reserve(language) else { return fail(.assetsMissing(language)) }
        guard running else { return }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        self.analyzer = analyzer
        do {
            if !names.isEmpty {
                let context = AnalysisContext()
                context.contextualStrings[.general] = names
                try await analyzer.setContext(context)
            }
            try await analyzer.prepareToAnalyze(in: format)
            guard running else { await analyzer.cancelAndFinishNow(); return }
            results = Task { [weak self] in
                do { for try await r in transcriber.results { await self?.take(r) } } catch { await self?.resultsFailed() }
            }
            try await analyzer.start(inputSequence: stream)
        } catch {
            return fail(.recognizer("The speech recognizer could not start."))
        }
        started = true
        session.continuation.yield(.listening)
        let waiters = startWaiters
        startWaiters = []
        for w in waiters { w.resume() }
    }

    private static func failure(_ e: DictationAudioError) -> DictationFailure {
        switch e {
        case .microphoneDenied: return .microphoneDenied
        case .microphoneRestricted: return .microphoneRestricted
        case .noInput: return .audio("No microphone input is available.")
        case let .engine(m), let .file(m), let .disabled(m): return .audio(m)
        }
    }

    private func take(_ r: DictationTranscriber.Result) {
        guard !ended else { return }
        accumulator.add(text: String(r.text.characters), isFinal: r.isFinal, start: r.range.start.seconds, end: r.range.end.seconds)
        let s = accumulator.snapshot()
        session.continuation.yield(.text(settled: s.final, live: s.volatile))
    }

    private func resultsFailed() {
        guard !ended, !finishing else { return }
        fail(.recognizer("The speech recognizer stopped."))
    }

    private func fail(_ failure: DictationFailure) {
        guard !ended else { return }
        ended = true
        running = false
        source.stop()
        input.finish()
        let a = analyzer
        results?.cancel()
        session.continuation.yield(.failed(failure))
        session.continuation.finish()
        for w in startWaiters { w.resume() }
        startWaiters = []
        if let a = a { Task { await a.cancelAndFinishNow() } }
    }

    func finish() async {
        guard !ended, !finishing else { return }
        finishing = true
        source.stop()
        input.finish()
        // A press released before the recognizer was ready still finishes properly: wait for the start, then finalize what was kept.
        if !started { await withCheckedContinuation { startWaiters.append($0) } }
        guard !ended, let analyzer = analyzer else { return }
        do { try await analyzer.finalizeAndFinishThroughEndOfInput() } catch { fail(.recognizer("The speech recognizer could not finish.")); return }
        await results?.value
        guard !ended else { return }
        ended = true
        running = false
        let text = accumulator.settle()
        session.continuation.yield(.finished(text))
        session.continuation.finish()
    }

    func cancel() async {
        guard !ended else { return }
        ended = true
        running = false
        source.stop()
        input.finish()
        results?.cancel()
        let a = analyzer
        session.continuation.finish()
        for w in startWaiters { w.resume() }
        startWaiters = []
        if let a = a { await a.cancelAndFinishNow() }
    }
}
