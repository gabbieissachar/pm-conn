// Where the audio comes from. The engine takes audio from a `DictationAudioSource`: a file in tests and checks (no microphone, no permission prompt) or the
// microphone in the app. Both hand the same kind of buffer to the same converter, so the one thing the files cannot exercise is the input tap itself.
import AVFoundation
import Foundation

public enum DictationAudioError: Error, Equatable, Sendable {
    case microphoneDenied
    case microphoneRestricted
    case noInput
    case engine(String)
    case file(String)
    /// The source was not allowed to start here (a scripted launch must never open the microphone).
    case disabled(String)
}

/// What the system says about this app's use of the microphone, without asking for it (reading it never raises a prompt). The dictation controller reads it when Conn comes back to the front,
/// so the "cannot use the microphone" note goes away once the person has turned access on in System Settings.
public enum MicrophoneAccess: Equatable, Sendable {
    case authorized, denied, restricted, notDetermined

    public static func current() -> MicrophoneAccess {
        #if os(macOS)
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return .authorized
        case .notDetermined: return .notDetermined
        case .restricted: return .restricted
        default: return .denied
        }
        #else
        return .notDetermined
        #endif
    }
}

public protocol DictationAudioSource: AnyObject, Sendable {
    /// Starts handing audio buffers (any PCM format, any thread) to `deliver`. `ended` is called when the source runs out by itself (a file does; the
    /// microphone never does). Throws when the source cannot start; nothing is delivered then.
    func start(deliver: @escaping @Sendable (AVAudioPCMBuffer) -> Void, ended: @escaping @Sendable () -> Void) async throws
    /// Stops handing audio over. Safe to call twice.
    func stop()
}

/// Turns the buffers of a source into the format the analyzer asked for. One converter per press: it keeps the sample-rate state between buffers.
public final class DictationBufferConverter: @unchecked Sendable {
    public let output: AVAudioFormat
    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?
    private let lock = NSLock()

    public init(output: AVAudioFormat) { self.output = output }

    /// A new buffer in the output format, or nil when the buffer holds nothing or cannot be converted. The result never shares memory with the input
    /// (a tap's buffer is only valid during its callback).
    public func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        lock.lock(); defer { lock.unlock() }
        guard buffer.frameLength > 0 else { return nil }
        if buffer.format == output {
            guard let copy = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: buffer.frameLength) else { return nil }
            copy.frameLength = buffer.frameLength
            let channels = Int(output.channelCount)
            if let src = buffer.floatChannelData, let dst = copy.floatChannelData {
                for c in 0..<channels { dst[c].update(from: src[c], count: Int(buffer.frameLength)) }
                return copy
            }
            if let src = buffer.int16ChannelData, let dst = copy.int16ChannelData {
                for c in 0..<channels { dst[c].update(from: src[c], count: Int(buffer.frameLength)) }
                return copy
            }
            if let src = buffer.int32ChannelData, let dst = copy.int32ChannelData {
                for c in 0..<channels { dst[c].update(from: src[c], count: Int(buffer.frameLength)) }
                return copy
            }
            return nil
        }
        if converter == nil || inputFormat != buffer.format {
            guard let c = AVAudioConverter(from: buffer.format, to: output) else { return nil }
            converter = c
            inputFormat = buffer.format
        }
        guard let converter = converter else { return nil }
        let ratio = output.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else { return nil }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, inputStatus in
            if supplied { inputStatus.pointee = .noDataNow; return nil }
            supplied = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, error == nil, out.frameLength > 0 else { return nil }
        return out
    }
}

/// A recorded clip as a source: 100 ms buffers, at the pace of a person speaking when `paced` (so live words arrive as they would), or as fast as it reads.
public final class FileAudioSource: DictationAudioSource, @unchecked Sendable {
    private let url: URL
    private let paced: Bool
    private let chunkSeconds: Double
    private var task: Task<Void, Never>?
    private let lock = NSLock()

    public init(url: URL, paced: Bool = true, chunkSeconds: Double = 0.1) {
        self.url = url; self.paced = paced; self.chunkSeconds = chunkSeconds
    }

    public func start(deliver: @escaping @Sendable (AVAudioPCMBuffer) -> Void, ended: @escaping @Sendable () -> Void) async throws {
        let file: AVAudioFile
        do { file = try AVAudioFile(forReading: url) } catch { throw DictationAudioError.file("The audio file cannot be read.") }
        let format = file.processingFormat
        let chunk = AVAudioFrameCount(max(1, format.sampleRate * chunkSeconds))
        let pace = paced
        let t = Task.detached {
            let begun = DispatchTime.now().uptimeNanoseconds
            var fed = 0.0
            while !Task.isCancelled {
                let remaining = file.length - file.framePosition
                if remaining <= 0 { break }
                let n = AVAudioFrameCount(min(Int64(chunk), remaining))
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: n) else { break }
                do { try file.read(into: buffer, frameCount: n) } catch { break }
                if buffer.frameLength == 0 { break }
                deliver(buffer)
                fed += Double(buffer.frameLength) / format.sampleRate
                if pace {
                    let target = begun + UInt64(fed * 1_000_000_000)
                    let now = DispatchTime.now().uptimeNanoseconds
                    if target > now { try? await Task.sleep(nanoseconds: target - now) }
                }
            }
            if !Task.isCancelled { ended() }
        }
        lock.withLock { task = t }
    }

    public func stop() {
        let t = lock.withLock { () -> Task<Void, Never>? in let x = task; task = nil; return x }
        t?.cancel()
    }
}

/// The microphone as a source (an `AVAudioEngine` input tap). Nothing touches the audio hardware until `start`, and `start` asks for permission the
/// first time it is needed. Tests and checks never make one.
public final class MicrophoneSource: DictationAudioSource, @unchecked Sendable {
    private var engine: AVAudioEngine?
    private let lock = NSLock()

    public init() {}

    public func start(deliver: @escaping @Sendable (AVAudioPCMBuffer) -> Void, ended: @escaping @Sendable () -> Void) async throws {
        try await Self.ensurePermission()
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw DictationAudioError.noInput }
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in deliver(buffer) }
        engine.prepare()
        do { try engine.start() } catch {
            input.removeTap(onBus: 0)
            throw DictationAudioError.engine("The microphone could not be started.")
        }
        lock.withLock { self.engine = engine }
    }

    public func stop() {
        let e = lock.withLock { () -> AVAudioEngine? in let x = engine; engine = nil; return x }
        guard let e = e else { return }
        e.inputNode.removeTap(onBus: 0)
        e.stop()
    }

    private static func ensurePermission() async throws {
        #if os(macOS)
        // The one answer the controller's note also reads, so the two cannot drift apart.
        switch MicrophoneAccess.current() {
        case .authorized: return
        case .notDetermined:
            if await AVCaptureDevice.requestAccess(for: .audio) { return }
            throw DictationAudioError.microphoneDenied
        case .restricted: throw DictationAudioError.microphoneRestricted
        case .denied: throw DictationAudioError.microphoneDenied
        }
        #else
        if #available(iOS 17.0, *) {
            switch AVAudioApplication.shared.recordPermission {
            case .granted: break
            case .undetermined:
                guard await AVAudioApplication.requestRecordPermission() else { throw DictationAudioError.microphoneDenied }
            default: throw DictationAudioError.microphoneDenied
            }
        }
        let session = AVAudioSession.sharedInstance()
        do { try session.setCategory(.record, mode: .measurement); try session.setActive(true) } catch { throw DictationAudioError.engine("The audio session could not be started.") }
        #endif
    }
}
