// The engine on recorded speech: `say` voices make the clips in a temporary folder, a file source plays them. The microphone is never used here, so no
// permission prompt can appear. The real on-device recognizer runs, so these tests need the language's speech asset: a test whose asset is missing says
// SKIP and passes (it must not download one). They assert words, never time: this Mac is often at a load average of 40 or more.
import Testing
import AVFoundation
import Foundation
@testable import ConnDictation

enum Clips {
    static let folder: URL = {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("conn-dictation-tests-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()

    /// A clip of `text` spoken by a macOS voice, 16 kHz mono 16-bit WAV.
    static func make(_ text: String, voice: String, name: String) throws -> URL {
        let url = folder.appendingPathComponent("\(name).wav")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        p.arguments = ["-v", voice, "-o", url.path, "--file-format=WAVE", "--data-format=LEI16@16000", text]
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw DictationAudioError.file("say failed") }
        return url
    }

    static func seconds(_ url: URL) -> Double {
        guard let f = try? AVAudioFile(forReading: url) else { return 0 }
        return Double(f.length) / f.processingFormat.sampleRate
    }
}

final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.withLock { value = true } }
    var isSet: Bool { lock.withLock { value } }
}

final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [DictationEvent] = []
    func add(_ e: DictationEvent) { lock.withLock { list.append(e) } }
    var all: [DictationEvent] { lock.withLock { list } }
}

/// One press on a clip: waits for the recognizer to be listening, lets `holdSeconds` of the clip play, then releases. Returns every event.
func press(_ engine: AppleDictationEngine, language: DictationLanguage, names: [String], url: URL, paced: Bool = true, holdSeconds: Double? = nil, timeout: Double = 150) async -> [DictationEvent] {
    let session = engine.begin(language: language, names: names, source: FileAudioSource(url: url, paced: paced))
    let listening = Flag()
    let hold = holdSeconds ?? (paced ? Clips.seconds(url) + 0.6 : 0)
    let releaser = Task {
        while !listening.isSet { try? await Task.sleep(nanoseconds: 20_000_000); if Task.isCancelled { return } }
        if hold > 0 { try? await Task.sleep(nanoseconds: UInt64(hold * 1_000_000_000)) }
        await session.finish()
    }
    let events: [DictationEvent] = await withTaskGroup(of: [DictationEvent]?.self) { group in
        group.addTask {
            var out: [DictationEvent] = []
            for await e in session.events {
                out.append(e)
                if case .listening = e { listening.set() }
                if case .failed = e { listening.set() }
            }
            return out
        }
        group.addTask { try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000)); return nil }
        let first = await group.next() ?? nil
        group.cancelAll()
        return first ?? []
    }
    releaser.cancel()
    return events
}

private func installed(_ engine: AppleDictationEngine, _ language: DictationLanguage) async -> Bool {
    let state = await engine.assetState(for: language)
    if state != .installed { print("SKIP \(language.name) engine test: its speech model is not installed (\(state)); a test never downloads one") }
    return state == .installed
}

func finalText(_ events: [DictationEvent]) -> String? {
    for e in events { if case let .finished(t) = e { return t } }
    return nil
}

/// A source that cannot start, for the paths that fail before any audio.
final class RefusingSource: DictationAudioSource, @unchecked Sendable {
    let error: DictationAudioError
    init(_ error: DictationAudioError) { self.error = error }
    func start(deliver: @escaping @Sendable (AVAudioPCMBuffer) -> Void, ended: @escaping @Sendable () -> Void) async throws { throw error }
    func stop() {}
}

/// A source that counts its starts and stops, optionally slow to start (as a microphone is while it waits for a permission answer).
final class SpySource: DictationAudioSource, @unchecked Sendable {
    private let lock = NSLock()
    private var starts = 0, stops = 0, last = ""
    private let delay: Double
    private let inner: DictationAudioSource?
    init(delay: Double = 0, playing url: URL? = nil) { self.delay = delay; inner = url.map { FileAudioSource(url: $0, paced: true) } }
    var startCount: Int { lock.withLock { starts } }
    var stopCount: Int { lock.withLock { stops } }
    /// True when the last thing that happened to the source was a start: it is running.
    var isRunning: Bool { lock.withLock { last == "start" } }
    func start(deliver: @escaping @Sendable (AVAudioPCMBuffer) -> Void, ended: @escaping @Sendable () -> Void) async throws {
        if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
        lock.withLock { starts += 1; last = "start" }
        try await inner?.start(deliver: deliver, ended: ended)
    }
    func stop() { lock.withLock { stops += 1; last = "stop" }; inner?.stop() }
}

@Suite("Engine on recorded speech", .serialized) struct EngineAudioTests {
    let engine = AppleDictationEngine()

    @Test func anEnglishClipGivesLiveWordsThenTheFinalText() async throws {
        guard AppleDictationEngine.isSupported, await installed(engine, .english) else { return }
        let url = try Clips.make("Ask leader demo to rebase onto main and rerun the tests.", voice: "Samantha", name: "en-rebase")
        let events = await press(engine, language: .english, names: ["leader-demo", "big-boss", "fm-send"], url: url)
        #expect(events.first == .preparing)
        #expect(events.contains(.listening))
        let live = events.contains { if case let .text(s, l) = $0 { return !(s + l).isEmpty } else { return false } }
        #expect(live, "words arrived before the end")
        let text = (finalText(events) ?? "").lowercased()
        // The recognizer hears "rebase onto" as "base on" from this voice, with or without a list, so the words checked are the steady ones.
        #expect(text.contains("ask") && text.contains("main") && text.contains("test"), "heard: \(text)")
        if case .failed(let f)? = events.last { Issue.record("failed: \(f)") }
        // Whether the name came out as written is a measurement, not a promise: print it for the validation record. On this clip the live words carry the
        // name and the final text drops it, with the scout's own bench as well.
        let liveHadName = events.contains { if case let .text(s, l) = $0 { return (s + l).lowercased().contains("leader-demo") } else { return false } }
        print("engine test: leader-demo in the live words = \(liveHadName), in the final text = \(text.contains("leader-demo"))")
    }

    @Test func aClipReadAllAtOnceKeepsItsFirstWords() async throws {
        guard AppleDictationEngine.isSupported, await installed(engine, .english) else { return }
        let url = try Clips.make("Please pause the dictation research worker.", voice: "Samantha", name: "en-pause")
        // Not paced: every buffer is delivered while the recognizer is still getting ready, then the press ends at once.
        let events = await press(engine, language: .english, names: [], url: url, paced: false)
        let text = (finalText(events) ?? "").lowercased()
        #expect(text.contains("please"), "the first word was kept: \(text)")
        #expect(text.contains("worker"), "heard: \(text)")
    }

    @Test func releasingEarlyStillEndsWithWhatWasHeard() async throws {
        guard AppleDictationEngine.isSupported, await installed(engine, .english) else { return }
        let url = try Clips.make("Tell the checkout flow agent to rebase onto main right now and then rerun every test in the suite.", voice: "Daniel", name: "en-long")
        let events = await press(engine, language: .english, names: [], url: url, holdSeconds: 2.0)
        let text = finalText(events)
        #expect(text != nil, "the press ended with a result")
        #expect(!(text ?? "").lowercased().contains("suite"), "the press ended before the end of the clip")
    }

    @Test func aPressOnSilenceStillFinishesWithoutAFailure() async throws {
        guard AppleDictationEngine.isSupported, await installed(engine, .english) else { return }
        // Digital silence: the recognizer may say nothing or one stray word; the press must end with a result either way.
        let url = try Clips.make("[[slnc 1500]]", voice: "Samantha", name: "en-silence")
        let events = await press(engine, language: .english, names: [], url: url, holdSeconds: 0.5)
        #expect(finalText(events) != nil)
        if case .failed(let f)? = events.last { Issue.record("failed: \(f)") }
    }

    @Test func cancelEndsTheStreamWithoutAResult() async throws {
        guard AppleDictationEngine.isSupported, await installed(engine, .english) else { return }
        let url = try Clips.make("Ask leader demo to rebase onto main and rerun the tests.", voice: "Samantha", name: "en-rebase")
        let session = engine.begin(language: .english, names: [], source: FileAudioSource(url: url, paced: true))
        let listening = Flag()
        let reader = Task { () -> [DictationEvent] in
            var out: [DictationEvent] = []
            for await e in session.events { out.append(e); if case .listening = e { listening.set() } }
            return out
        }
        for _ in 0..<3000 where !listening.isSet { try await Task.sleep(nanoseconds: 50_000_000) }
        #expect(listening.isSet)
        await session.cancel()
        let events = await reader.value
        #expect(finalText(events) == nil)
        if case .failed? = events.last { Issue.record("a cancel is not a failure") }
    }

    @Test func aPressReleasedBeforeTheRecognizerIsReadyStillEndsWithAResult() async throws {
        guard AppleDictationEngine.isSupported, await installed(engine, .english) else { return }
        // Code review finding: a release that came before the engine had made its audio stream never finished the stream, and the press hung. Release at once, and after a short wait.
        for pause in [0.0, 0.03, 0.2] {
            let spy = SpySource(delay: 0.1)
            let session = engine.begin(language: .english, names: [], source: spy)
            if pause > 0 { try await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000)) }
            var events: [DictationEvent] = []
            // The release and the reading of the events both race a 60 s timeout, so a press that hangs fails the test instead of hanging it (the old engine hung here).
            await withTaskGroup(of: Bool.self) { group in
                group.addTask { await session.finish(); for await e in session.events { events.append(e) }; return true }
                group.addTask { try? await Task.sleep(nanoseconds: 60_000_000_000); return false }
                let first = await group.next() ?? false
                #expect(first, "the press ended instead of hanging (pause \(pause))")
                group.cancelAll()
            }
            #expect(finalText(events) != nil, "a result, pause \(pause): \(events)")
            #expect(!spy.isRunning, "the source is not left running, pause \(pause)")
        }
    }

    @Test func aStopTheMomentTheRecognizerIsListeningStillEndsWithAResultAndAStoppedSource() async throws {
        guard AppleDictationEngine.isSupported, await installed(engine, .english) else { return }
        // Hands-free is stopped by a tap that can come at any moment, including the one in which the recognizer becomes ready: the stop races the start. Stop on the very event.
        let url = try Clips.make("Please pause the dictation research worker.", voice: "Samantha", name: "en-pause")
        for round in 0..<3 {
            let spy = SpySource(playing: url)
            let session = engine.begin(language: .english, names: [], source: spy)
            let log = EventLog()
            let stopper = Flag()
            let events: [DictationEvent]? = await withTaskGroup(of: [DictationEvent]?.self) { group in
                group.addTask {
                    for await e in session.events {
                        log.add(e)
                        if case .listening = e, !stopper.isSet { stopper.set(); Task { await session.finish() } }
                        if case .failed = e { break }
                    }
                    return log.all
                }
                group.addTask { try? await Task.sleep(nanoseconds: 60_000_000_000); return nil }
                let first = await group.next() ?? nil
                group.cancelAll()
                return first
            }
            #expect(events != nil, "the press ended instead of hanging (round \(round))")
            #expect(finalText(events ?? []) != nil, "a result, round \(round): \(events ?? [])")
            if case .failed(let f)? = events?.last { Issue.record("failed: \(f)") }
            try await Task.sleep(nanoseconds: 300_000_000)
            #expect(!spy.isRunning, "the source is not left running, round \(round)")
        }
    }

    @Test func aCancelBeforeTheAudioStartsNeverStartsTheSource() async throws {
        guard AppleDictationEngine.isSupported, await installed(engine, .english) else { return }
        // Code review finding: a cancel that came first still started the source afterwards (the microphone, and its permission prompt).
        for pause in [0.0, 0.05] {
            let spy = SpySource(delay: 0.2)
            let session = engine.begin(language: .english, names: [], source: spy)
            if pause > 0 { try await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000)) }
            await session.cancel()
            for await _ in session.events {}
            try await Task.sleep(nanoseconds: 600_000_000)
            #expect(!spy.isRunning, "after a cancel the source is not running (starts \(spy.startCount), stops \(spy.stopCount), pause \(pause))")
        }
    }

    @Test func aVietnameseClipIsHeardWhenItsModelIsInstalled() async throws {
        guard AppleDictationEngine.isSupported, await installed(engine, .vietnamese) else { return }
        let url = try Clips.make("Xin chào, hôm nay chúng ta kiểm tra bản mới của ứng dụng.", voice: "Linh", name: "vi-hello")
        let events = await press(engine, language: .vietnamese, names: ["leader-demo"], url: url)
        let text = (finalText(events) ?? "").lowercased()
        #expect(text.contains("chào"), "heard: \(text)")
    }

    @Test func aMissingModelIsReportedAndNeverDownloaded() async throws {
        guard AppleDictationEngine.isSupported else { return }
        // The language whose model is not on this Mac, if there is one; with both installed the case cannot be seen here.
        for language in DictationLanguage.allCases where await engine.assetState(for: language) == .downloadable {
            let url = try Clips.make("Hello there.", voice: "Samantha", name: "en-hello")
            let events = await press(engine, language: language, names: [], url: url, holdSeconds: 0.2)
            #expect(events.contains(.failed(.assetsMissing(language))))
            #expect(await engine.assetState(for: language) == .downloadable, "the press downloaded nothing")
            return
        }
        print("SKIP missing-model test: every language's model is installed here")
    }

    @Test func aSourceThatCannotStartFailsThePressWithItsReason() async throws {
        guard AppleDictationEngine.isSupported, await installed(engine, .english) else { return }
        let cases: [(DictationAudioError, DictationFailure)] = [
            (.microphoneDenied, .microphoneDenied), (.microphoneRestricted, .microphoneRestricted),
            (.disabled("Not in a test."), .audio("Not in a test.")), (.noInput, .audio("No microphone input is available.")),
        ]
        for (error, expected) in cases {
            let session = engine.begin(language: .english, names: [], source: RefusingSource(error))
            var events: [DictationEvent] = []
            for await e in session.events { events.append(e) }
            #expect(events == [.preparing, .failed(expected)], "\(error)")
        }
    }
}

@Suite("Audio sources and the converter") struct AudioSourceTests {
    @Test func aFileSourceDeliversEveryFrameAndSaysItEnded() async throws {
        let url = try Clips.make("One two three.", voice: "Samantha", name: "en-count")
        let total = Int(try AVAudioFile(forReading: url).length)
        final class Count: @unchecked Sendable { let lock = NSLock(); var frames = 0; var ended = false }
        let c = Count()
        let source = FileAudioSource(url: url, paced: false)
        try await source.start(deliver: { buffer in c.lock.withLock { c.frames += Int(buffer.frameLength) } }, ended: { c.lock.withLock { c.ended = true } })
        for _ in 0..<200 where !c.lock.withLock({ c.ended }) { try await Task.sleep(nanoseconds: 20_000_000) }
        source.stop()
        #expect(c.lock.withLock { c.ended })
        #expect(c.lock.withLock { c.frames } == total)
    }

    @Test func aMissingFileThrowsAPlainError() async {
        let source = FileAudioSource(url: URL(fileURLWithPath: "/nonexistent/clip.wav"))
        await #expect(throws: DictationAudioError.self) { try await source.start(deliver: { _ in }, ended: {}) }
    }

    @Test func theConverterChangesRateAndChannelsAndNeverSharesMemory() throws {
        let input = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 44100, channels: 2, interleaved: false)!
        let output = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
        let converter = DictationBufferConverter(output: output)
        let frames: AVAudioFrameCount = 4410
        var produced = 0
        for _ in 0..<5 {
            let buffer = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: frames)!
            buffer.frameLength = frames
            for c in 0..<2 { for i in 0..<Int(frames) { buffer.floatChannelData![c][i] = Float(sin(Double(i) / 20)) * 0.5 } }
            let out = try #require(converter.convert(buffer))
            #expect(out.format == output)
            produced += Int(out.frameLength)
        }
        // 5 x 0.1 s at 16 kHz is 8,000 frames; the converter holds back a few at the edges.
        #expect(abs(produced - 8000) < 400, "produced \(produced)")
    }

    @Test func aBufferAlreadyInTheOutputFormatIsCopied() throws {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
        let converter = DictationBufferConverter(output: format)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 160)!
        buffer.frameLength = 160
        for i in 0..<160 { buffer.floatChannelData![0][i] = Float(i) }
        let out = try #require(converter.convert(buffer))
        #expect(out !== buffer)
        for i in 0..<160 { buffer.floatChannelData![0][i] = -1 }
        #expect(out.floatChannelData![0][5] == 5, "changing the source later must not change the copy")
        #expect(converter.convert(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 10)!) == nil, "an empty buffer gives nothing")
    }
}
