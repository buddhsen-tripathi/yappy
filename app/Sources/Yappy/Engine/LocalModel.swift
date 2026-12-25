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

    /// Whether a "Yappy, …" request right after a dictation asks to change it ("Yappy, change
    /// Wednesday to Friday"), and if so which words. Only a suggestion, checked like `fix`.
    static func change(previous: String, request: String) async -> (old: String, new: String)? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), isAvailable {
            let session = LanguageModelSession(instructions: Prompts.change)
            let prompt = "Text the user just dictated: \(previous)\nRequest: \(request)"
            guard let change = try? await session.respond(to: prompt, generating: Change.self,
                                                          options: GenerationOptions(sampling: .greedy)).content,
                  change.changesText else { return nil }
            return (change.old, change.new)
        }
        #endif
        return nil
    }

    /// What a question needs before it can be answered.
    enum Inquiry: Equatable, Sendable {
        /// Something in the app in front: what its button, command or setting might be called, likeliest first.
        case control(names: [String])
        case other
    }

    /// Whether a question is about finding or doing something in the app in front ("where's the path
    /// bar?", "how do I export this?"), which Yappy can point at.
    static func inquire(_ question: String, app: String) async -> Inquiry {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), isAvailable {
            let session = LanguageModelSession(instructions: Prompts.inquire)
            guard let sorted = try? await session.respond(to: "App they're using: \(app)\nQuestion: \(question)", generating: SortedQuestion.self,
                                                          options: GenerationOptions(sampling: .greedy)).content,
                  sorted.isAboutTheApp, !sorted.controlNames.isEmpty else { return .other }
            return .control(names: sorted.controlNames)
        }
        #endif
        return .other
    }

    /// Whether answering a question needs facts that change and have to be looked up now (rates, prices,
    /// weather, news), which the on-device model doesn't have.
    static func needsLookup(_ question: String) async -> Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), isAvailable {
            let session = LanguageModelSession(instructions: Prompts.lookup)
            return (try? await session.respond(to: "Question: \(question)", generating: Lookup.self,
                                               options: GenerationOptions(sampling: .greedy)).content.needsCurrentInfo) ?? false
        }
        #endif
        return false
    }

    /// What a "Yappy, …" request asks for: something to do on the Mac, or an answer. Only a proposal:
    /// `MacAction.validated` checks it against the request before anything runs.
    static func plan(_ request: String) async -> MacAction.Draft? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), isAvailable {
            let session = LanguageModelSession(instructions: Prompts.plan)
            guard let plan = try? await session.respond(to: "Request: \(request)", generating: Plan.self,
                                                        options: GenerationOptions(sampling: .greedy)).content
            else { return nil }
            guard !plan.isQuestion else { return MacAction.Draft(kind: .answer) }
            return MacAction.Draft(kind: plan.action.kind, target: plan.target, minutes: plan.minutes)
        }
        #endif
        return nil
    }

    /// Which of these controls does what the user asked about: one of `choices` word for word, or nil
    /// when none does. The model can only answer with one of them, so it never makes a control up. It
    /// says what the user wants first: choosing straight away got 74% right, this way 82%.
    static func pick(_ request: String, app: String, from choices: [String]) async -> String? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), isAvailable, !choices.isEmpty {
            let none = "None of these"
            let answer = DynamicGenerationSchema(name: "Choice", properties: [
                .init(name: "wants", description: "What the user wants to happen, in at most six words",
                      schema: DynamicGenerationSchema(type: String.self)),
                .init(name: "control", description: "The control that does it",
                      schema: DynamicGenerationSchema(name: "Control", anyOf: choices + [none])),
            ])
            guard let schema = try? GenerationSchema(root: answer, dependencies: []) else { return nil }
            let session = LanguageModelSession(instructions: Prompts.pick)
            let prompt = "App: \(app)\nControls:\n\((choices + [none]).joined(separator: "\n"))\n\nThe user asks: \(request)"
            guard let picked = try? await session.respond(to: prompt, schema: schema,
                                                          options: GenerationOptions(sampling: .greedy)).content
                .value(String.self, forProperty: "control")
            else { return nil }
            return picked == none ? nil : picked
        }
        #endif
        return nil
    }

    /// A short answer, streamed: each element is the answer so far.
    static func answer(_ question: String, context: String?) -> AsyncThrowingStream<String, Error> {
        stream(context.map { "\(question)\n\nWhat's on the user's screen: \($0)" } ?? question, instructions: Prompts.answer,
               calculator: true)
    }

    /// A short answer to a web search from its results only, streamed.
    static func summarize(_ query: String, results: [WebSearch.Result]) -> AsyncThrowingStream<String, Error> {
        let listed = results.enumerated().map { "[\($0.offset + 1)] \($0.element.title): \($0.element.snippet)" }
        return stream("Search: \(query)\n\nResults:\n" + listed.joined(separator: "\n"), instructions: Prompts.search)
    }

    private static func stream(_ prompt: String, instructions: String, calculator: Bool = false) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            #if canImport(FoundationModels)
            if #available(macOS 26.0, *), isAvailable {
                let task = Task {
                    do {
                        let session = calculator ? LanguageModelSession(tools: [CalculatorTool()], instructions: instructions)
                                                 : LanguageModelSession(instructions: instructions)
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
            markdown, no preamble. Write every number in digits, never in words. For any arithmetic, use the calculate tool and give \
            its result; never work it out yourself.
            """
        static let search = """
            You answer a web search from its results, in at most three short sentences of plain text. Use only \
            what the results say. If they don't answer it, say so in one sentence. No lists, no markdown, no \
            preamble, no result numbers.
            """
        static let plan = """
            The user spoke a request to the assistant on their Mac. Choose the action it asks for:
            answer: any question, including a question about how to do something ("how do I open Mail?"). \
            Answer it, don't do it.
            openApp: open an app on the Mac by its name.
            openWebsite: open a website by its address.
            openLatestDownload: open the newest file in Downloads.
            playPause: play or pause what's playing.
            nextTrack: skip to the next song or video.
            previousTrack: go back to the previous song or video.
            volumeUp: turn the sound up.
            volumeDown: turn the sound down.
            mute: mute the sound.
            windowLeftHalf: put the window in front on the left half of the screen.
            windowRightHalf: put the window in front on the right half of the screen.
            windowFullScreen: make the window in front fill the screen.
            windowCenter: center the window in front.
            timer: start a timer.
            email: start a new email.
            target: for openApp, the app name as said; for openWebsite, the site as said; for email, what \
            the email is about, in a few words. Otherwise empty.
            minutes: for timer, its length in minutes. Otherwise 0.
            """
        static let pick = """
            The user asks where something is, or how to do something, in the Mac app they're using. You get \
            controls from that app. Say what they want to happen, then choose the control that does it, even if \
            it's called something else ("get back the tab I closed" is "Reopen Closed Tab"). A setting can be \
            inside a section with a broader name ("mouse speed" is in "Mouse"). If nothing there does it, answer \
            "None of these".
            """
        static let change = """
            The user dictated some text, then spoke a request to the assistant. Decide whether the request \
            asks to change words in that text ("change Wednesday to Friday", "can you make that Thursday", \
            "it should say Mariam"). A question, or a request to do something else ("pause the music", \
            "what's 15% of 240"), doesn't change the text.
            """
        static let inquire = """
            The user asked a question out loud while using an app on their Mac. Decide whether they want to find \
            or do something in that app: where a button, setting or command is, or how to do something the app \
            could do ("where's the path bar?", "how do I export this as a PDF?", "where do I turn on dark mode?"). \
            Questions about the world, facts, sums, coding, wording, or other apps are not about the app.
            controlNames: if it is about the app, what that button, menu command or setting is usually called, as \
            the app would write it: "get back the tab I closed" is "Reopen Closed Tab"; "make a zip" is "Compress".
            """
        static let lookup = """
            Decide whether answering the question needs facts that change and must be looked up now: prices, \
            exchange rates, weather, news, sports scores, stock prices, opening hours, today's events. General \
            knowledge, how-to questions, definitions and arithmetic don't.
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

@available(macOS 26.0, *)
@Generable
struct Change {
    // Generated first, so the words are only picked when the request is a change.
    @Guide(description: "True only if the request asks to change words in the dictated text")
    var changesText: Bool
    @Guide(description: "The exact words from the dictated text that change, copied character for character; empty if none")
    var old: String
    @Guide(description: "What replaces them; empty if none")
    var new: String
}

@available(macOS 26.0, *)
@Generable
struct SortedQuestion {
    @Guide(description: "True if they want to find or do something in the app they're using")
    var isAboutTheApp: Bool
    @Guide(description: "Three to five short names the control could have, likeliest first; empty if it isn't about the app", .maximumCount(5))
    var controlNames: [String]
}

@available(macOS 26.0, *)
@Generable
struct Lookup {
    @Guide(description: "True if the answer depends on current information that must be looked up now")
    var needsCurrentInfo: Bool
}

@available(macOS 26.0, *)
@Generable
struct Plan {
    // Generated first, so the action is chosen knowing whether this is a question.
    @Guide(description: "True if the request is a question, including asking how to do something")
    var isQuestion: Bool
    @Guide(description: "The action the request asks for, or answer")
    var action: PlanAction
    @Guide(description: "The app, website or email topic from the request, in its own words; empty if none")
    var target: String
    @Guide(description: "Timer length in minutes; 0 if not a timer")
    var minutes: Int
}

@available(macOS 26.0, *)
@Generable
enum PlanAction {
    case answer, openApp, openWebsite, openLatestDownload
    case playPause, nextTrack, previousTrack, volumeUp, volumeDown, mute
    case windowLeftHalf, windowRightHalf, windowFullScreen, windowCenter
    case timer, email

    var kind: MacAction.Draft.Kind {
        switch self {
        case .answer: .answer
        case .openApp: .openApp
        case .openWebsite: .openWebsite
        case .openLatestDownload: .openLatestDownload
        case .playPause: .playPause
        case .nextTrack: .nextTrack
        case .previousTrack: .previousTrack
        case .volumeUp: .volumeUp
        case .volumeDown: .volumeDown
        case .mute: .mute
        case .windowLeftHalf: .windowLeft
        case .windowRightHalf: .windowRight
        case .windowFullScreen: .windowFull
        case .windowCenter: .windowCenter
        case .timer: .timer
        case .email: .email
        }
    }
}
#endif
