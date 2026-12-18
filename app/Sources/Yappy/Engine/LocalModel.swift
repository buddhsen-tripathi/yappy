import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Apple's on-device language model, on Macs that have it (macOS 26 or later, with Apple Intelligence
/// on). It runs on this Mac; nothing is sent anywhere. Everything that uses it has a path without it.
///
/// Measured on an M-series Mac: about 0.5 s for a correction and 1–2 s for a short answer once warm;
/// the first request after launch takes a few seconds, so `prewarm()` runs when a request is likely.
enum LocalModel {
    static var isAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), case .available = SystemLanguageModel.default.availability { return true }
        #endif
        return false
    }

    /// Why it can't run, in words for the notch.
    static var unavailableReason: String {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), case .unavailable(let reason) = SystemLanguageModel.default.availability {
            switch reason {
            case .appleIntelligenceNotEnabled: return "Turn on Apple Intelligence to use this"
            case .modelNotReady: return "Apple Intelligence is still downloading"
            case .deviceNotEligible: return "This Mac can't run Apple Intelligence"
            @unknown default: return "Apple Intelligence isn't available"
            }
        }
        if #available(macOS 26.0, *) { return "Apple Intelligence isn't available" }
        #endif
        return "Needs macOS 26 with Apple Intelligence"
    }

    /// Loads the model ahead of a request that may come.
    static func prewarm() {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), isAvailable { LanguageModelSession(instructions: Prompts.fix).prewarm() }
        #endif
    }

    /// Which words of `previous` a short spoken correction changes ("make that Thursday"). The answer is
    /// only a suggestion: the caller checks it against the text before touching anything.
    static func fix(previous: String, correction: String) async -> (old: String, new: String)? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), isAvailable {
            let session = LanguageModelSession(instructions: Prompts.fix)
            let prompt = "Previous text: \(previous)\nCorrection: \(correction)"
            guard let fix = try? await session.respond(to: prompt, generating: Fix.self).content else { return nil }
            return (fix.old, fix.new)
        }
        #endif
        return nil
    }

    /// A short answer, streamed: each element is the answer so far.
    static func answer(_ question: String, context: String?) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            #if canImport(FoundationModels)
            if #available(macOS 26.0, *), isAvailable {
                let task = Task {
                    do {
                        let session = LanguageModelSession(instructions: Prompts.answer)
                        let prompt = context.map { "\(question)\n\nWhat's on the user's screen: \($0)" } ?? question
                        for try await snapshot in session.streamResponse(to: prompt) {
                            continuation.yield(snapshot.content)
                        }
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: error)
                    }
                }
                continuation.onTermination = { _ in task.cancel() }
                return
            }
            #endif
            continuation.finish(throwing: LocalModelError.unavailable)
        }
    }

    /// `text` rewritten as asked ("make it shorter", "more formal", "translate to French").
    static func rewrite(_ text: String, instruction: String) async -> String? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), isAvailable {
            let session = LanguageModelSession(instructions: Prompts.rewrite)
            let prompt = "Instruction: \(instruction)\nText: \(text)"
            guard let out = try? await session.respond(to: prompt).content else { return nil }
            let trimmed = out.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        #endif
        return nil
    }

    enum Prompts {
        static let fix = """
            The user dictated some text, then said a short correction. Find the words in the previous text that \
            the correction refers to, and what they should become. Copy the old words exactly from the previous text.
            """
        static let answer = """
            You answer questions asked out loud, in at most three short sentences of plain text. No lists, no \
            markdown, no preamble.
            """
        static let rewrite = """
            Rewrite the text as the instruction asks. Keep its meaning and the speaker's voice, and don't add \
            details it doesn't have. Reply with the rewritten text only, no quotes or preamble.
            """
    }
}

enum LocalModelError: LocalizedError {
    case unavailable
    var errorDescription: String? { LocalModel.unavailableReason }
}

#if canImport(FoundationModels)
@available(macOS 26.0, *)
@Generable
struct Fix {
    @Guide(description: "The exact words from the previous text that the correction replaces, copied character for character")
    var old: String
    @Guide(description: "What replaces them")
    var new: String
}
#endif
