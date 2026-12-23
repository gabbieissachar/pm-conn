// The on-device cleanup pass: Apple's Foundation Models. Nothing leaves the Mac. The scout found its default guardrails refused harmless messages ("pause the
// dictation research worker"), so it runs with permissive content transformations; without a token cap it once ran away, so the cap is about four tokens a word.
import Foundation
import FoundationModels

public struct AppleFoundationCleanup: CleanupPass {
    public init() {}

    public var id: CleanupPassID { .apple }
    public var title: String { "Apple Intelligence, on this Mac" }

    public func availability() async -> CleanupAvailability {
        guard #available(macOS 26.0, iOS 26.0, *) else { return .unavailable("Needs macOS 26 or later.") }
        switch SystemLanguageModel.default.availability {
        case .available:
            return .available
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible: return .unavailable("This Mac cannot run Apple Intelligence.")
            case .appleIntelligenceNotEnabled: return .unavailable("Apple Intelligence is off in System Settings.")
            case .modelNotReady: return .unavailable("The on-device model is not ready yet.")
            @unknown default: return .unavailable("The on-device model is not available.")
            }
        }
    }

    public func clean(_ text: String, names: [String]) async throws -> String {
        guard #available(macOS 26.0, iOS 26.0, *) else { throw CleanupFailure.unavailable("Needs macOS 26 or later.") }
        let model = SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
        let session = LanguageModelSession(model: model, instructions: CleanupRules.instructions(names: names))
        let options = GenerationOptions(sampling: .greedy, maximumResponseTokens: CleanupRules.tokenCap(for: text))
        do {
            return try await session.respond(to: "Input: \(text)", options: options).content
        } catch {
            // The error can carry the prompt; only a fixed sentence goes up.
            throw CleanupFailure.failed("Apple Intelligence could not answer.")
        }
    }
}
