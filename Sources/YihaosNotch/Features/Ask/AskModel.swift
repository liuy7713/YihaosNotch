import Foundation
import FoundationModels

/// What answers: Apple's on-device model, or a stand-in in tests.
protocol AskModel: Sendable {
    /// How much it can read and write at once, in tokens.
    var limit: Int { get }
    /// The reply as it grows, each time in full.
    func reply(to prompt: String, rules: String) -> AsyncThrowingStream<String, Error>
}

enum AskError: Error, Equatable {
    /// More than the model can read at once.
    case tooLong
    case language
    /// Apple's safety rules turned the file or the question down.
    case declined
    case unavailable
    case noText
    /// The file was changed or replaced while it was being asked about.
    case changed
    /// It isn't, or may not be, the file that was there when it was asked about.
    case replaced
    /// Too long to summarise in a reasonable time.
    case endless
}

/// The model that comes with Apple Intelligence. It runs on this Mac: nothing is sent.
/// (Not `PrivateCloudComputeLanguageModel`, which does send.)
@available(macOS 26, *)
struct AppleModel: AskModel {
    /// nil when this Mac doesn't have it, Apple Intelligence is off, or it's still
    /// downloading. Asking never prompts.
    static var current: AppleModel? { SystemLanguageModel.default.isAvailable ? AppleModel() : nil }

    var limit: Int {
        // In Xcode 26.4 and later.
        #if compiler(>=6.3)
        SystemLanguageModel.default.contextSize
        #else
        4096
        #endif
    }

    func reply(to prompt: String, rules: String) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    // A new session each time, so earlier questions don't take up its limit.
                    let session = LanguageModelSession(instructions: rules)
                    for try await part in session.streamResponse(to: prompt, options: Self.options) {
                        continuation.yield(part.content)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: Self.reason(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The likeliest word every time: the same question gets the same answer.
    private static var options: GenerationOptions {
        #if compiler(>=6.4)
        var options = GenerationOptions()
        options.samplingMode = .greedy
        return options
        #else
        GenerationOptions(sampling: .greedy)
        #endif
    }

    /// macOS 27 has new errors, which an app built for it gets instead of the old.
    private static func reason(_ error: Error) -> Error {
        #if compiler(>=6.4)
        if #available(macOS 27, *), let error = error as? LanguageModelError {
            return switch error {
            case .contextSizeExceeded: AskError.tooLong
            case .guardrailViolation, .refusal: AskError.declined
            case .unsupportedLanguageOrLocale: AskError.language
            default: error
            }
        }
        #endif
        guard let error = error as? LanguageModelSession.GenerationError else { return error }
        return switch error {
        case .exceededContextWindowSize: AskError.tooLong
        case .guardrailViolation, .refusal: AskError.declined
        case .unsupportedLanguageOrLocale: AskError.language
        case .assetsUnavailable: AskError.unavailable
        default: error
        }
    }
}
