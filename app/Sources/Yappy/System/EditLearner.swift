import AppKit
import ApplicationServices

/// One word or short phrase the user fixed: what Yappy heard, and what they meant.
struct Correction: Equatable, Sendable {
    let heard: String
    let meant: String
}

/// Learns from corrections, entirely on this Mac. When the user fixes a short span of a dictation
/// (in the app they dictated into, or with Fix on a history row), the fixed term joins the
/// vocabulary, so the very next dictation is boosted toward it, and the pair is appended to
/// `corrections.jsonl` next to its audio clip.
@MainActor
final class EditLearner {
    /// How long after a paste to look at the field again.
    static let recheckDelay: Duration = .seconds(5)
    /// Longest span, in words, that counts as fixing a mishearing rather than rewriting.
    nonisolated static let maxSpanWords = 3
    /// Fields longer than this aren't read (a whole document isn't worth diffing).
    static let maxFieldLength = 20_000
    private let store: PreferencesStore
    private let clips: ClipStore
    let logURL: URL
    private var watchTask: Task<Void, Never>?

    static var defaultLogURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appending(path: "Yappy/corrections.jsonl")
    }

    init(store: PreferencesStore, clips: ClipStore, logURL: URL = EditLearner.defaultLogURL) {
        self.store = store
        self.clips = clips
        self.logURL = logURL
    }

    // MARK: Passive: edits made in the target app

    /// The focused text field just before a paste, if it can be read.
    struct Target {
        let pid: pid_t
        let element: AXUIElement
        let before: String
    }

    /// Reads the focused field before pasting into it. Nil for anything that can't be read back
    /// reliably: no permission, secure fields, terminals and web views that expose no value.
    static func captureTarget() -> Target? {
        guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              !FocusContext.terminals.contains(app.bundleIdentifier ?? "") else { return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.15)
        guard let element: AXUIElement = root.value(kAXFocusedUIElementAttribute) else { return nil }
        AXUIElementSetMessagingTimeout(element, 0.15)
        let role: String? = element.value(kAXRoleAttribute)
        let subrole: String? = element.value(kAXSubroleAttribute)
        guard role != nil, subrole != kAXSecureTextFieldSubrole,
              let before: String = element.value(kAXValueAttribute), before.count <= maxFieldLength else { return nil }
        return Target(pid: app.processIdentifier, element: element, before: before)
    }

    /// After `recheckDelay`, reads the same field once; if it's still focused and the user fixed a
    /// short span of what was pasted, learns it. Fails silently in every other case.
    func watch(_ target: Target, inserted: String, dictation id: UUID) {
        cancelWatch()
        watchTask = Task { [weak self] in
            try? await Task.sleep(for: Self.recheckDelay)
            guard !Task.isCancelled, let self, self.store.prefs.learnFromEdits,
                  let after = Self.read(target),
                  let correction = Self.correction(before: target.before, after: after, inserted: inserted) else { return }
            self.learn(correction, original: inserted, corrected: Self.applying(correction, to: inserted),
                       dictation: id, source: "edit")
        }
    }

    /// A new dictation is starting: the old field may be about to change for other reasons.
    func cancelWatch() {
        watchTask?.cancel()
        watchTask = nil
    }

    private static func read(_ target: Target) -> String? {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid else { return nil }
        let root = AXUIElementCreateApplication(target.pid)
        AXUIElementSetMessagingTimeout(root, 0.15)
        guard let focused: AXUIElement = root.value(kAXFocusedUIElementAttribute), CFEqual(focused, target.element),
              let value: String = target.element.value(kAXValueAttribute), value.count <= maxFieldLength else { return nil }
        return value
    }

    // MARK: Manual: Fix on a history row

    /// Logs the whole fix, and learns the term if it was a short span. Returns what was learned.
    @discardableResult
    func learnFromFix(original: String, corrected: String, dictation id: UUID) -> Correction? {
        let corrected = corrected.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !corrected.isEmpty, corrected != original.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        let correction = Self.correction(original: Self.words(original), edited: Self.words(corrected))
        if let correction {
            learn(correction, original: original, corrected: corrected, dictation: id, source: "fix")
        } else {
            append(original: original, corrected: corrected, correction: nil, dictation: id, source: "fix")
        }
        return correction
    }

    // MARK: Learning

    private func learn(_ correction: Correction, original: String, corrected: String, dictation id: UUID, source: String) {
        let term = correction.meant
        if !store.prefs.vocabulary.contains(where: { $0.text == term }) {
            // A case-only fix replaces the old spelling.
            store.prefs.vocabulary.removeAll { $0.text.caseInsensitiveCompare(term) == .orderedSame }
            store.prefs.vocabulary.append(.init(text: term, isLearned: true))
        }
        append(original: original, corrected: corrected, correction: correction, dictation: id, source: source)
    }

    private struct LogLine: Encodable {
        let at: Date
        let source: String
        let audioClip: String?
        let original: String
        let corrected: String
        let heard: String?
        let meant: String?
    }

    private func append(original: String, corrected: String, correction: Correction?, dictation id: UUID, source: String) {
        let clip = clips.contains(id) ? clips.url(for: id).path(percentEncoded: false) : nil
        let line = LogLine(at: Date(), source: source, audioClip: clip, original: original, corrected: corrected,
                           heard: correction?.heard, meant: correction?.meant)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard var data = try? encoder.encode(line) else { return }
        data.append(0x0A)
        do {
            try FileManager.default.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let handle = try? FileHandle(forWritingTo: logURL) {
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
            } else {
                try data.write(to: logURL)
            }
        } catch {
            // Learning is a nicety: a failed write must never get in the way of dictation.
        }
    }

    /// How many fixes `corrections.jsonl` holds.
    var loggedCount: Int {
        guard let data = try? Data(contentsOf: logURL) else { return 0 }
        return data.reduce(0) { $1 == 0x0A ? $0 + 1 : $0 }
    }

    /// Deletes `corrections.jsonl`. The vocabulary it taught stays (it's edited in Vocabulary).
    func clearLog() {
        try? FileManager.default.removeItem(at: logURL)
    }

    // MARK: Diffing

    nonisolated static func words(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    /// The correction made to `inserted`, given the field before the paste and some time after.
    /// Words common to the start and end of both are the user's own text; what remains of `after`
    /// is the pasted text as it reads now.
    nonisolated static func correction(before: String, after: String, inserted: String) -> Correction? {
        let old = words(before), new = words(after)
        var prefix = 0
        while prefix < old.count, prefix < new.count, old[prefix] == new[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < old.count - prefix, suffix < new.count - prefix,
              old[old.count - 1 - suffix] == new[new.count - 1 - suffix] { suffix += 1 }
        let now = Array(new[prefix..<(new.count - suffix)])
        return correction(original: words(inserted), edited: now)
    }

    /// One short span replaced by another that sounds like it: "grog port" → "Grok Bot",
    /// "cuban at ease" → "Kubernetes". Anything else (rewrites, added sentences, punctuation) is nil.
    nonisolated static func correction(original: [String], edited: [String]) -> Correction? {
        guard !original.isEmpty, !edited.isEmpty, original != edited else { return nil }
        var prefix = 0
        while prefix < original.count, prefix < edited.count, original[prefix] == edited[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < original.count - prefix, suffix < edited.count - prefix,
              original[original.count - 1 - suffix] == edited[edited.count - 1 - suffix] { suffix += 1 }
        let heard = original[prefix..<(original.count - suffix)]
        let meant = edited[prefix..<(edited.count - suffix)]
        let span = 1...maxSpanWords
        guard span.contains(heard.count), span.contains(meant.count) else { return nil }

        let heardText = trimmed(heard.joined(separator: " "))
        let meantText = trimmed(meant.joined(separator: " "))
        let heardLetters = letters(heardText), meantLetters = letters(meantText)
        // Punctuation-only edits teach nothing; a different spelling or casing does.
        guard !meantLetters.isEmpty, meantLetters != heardLetters, soundsAlike(heardLetters, meantLetters) else { return nil }
        return Correction(heard: heardText, meant: meantText)
    }

    /// `text` with the corrected span swapped in.
    nonisolated static func applying(_ correction: Correction, to text: String) -> String {
        guard let range = text.range(of: correction.heard) else { return text }
        return text.replacingCharacters(in: range, with: correction.meant)
    }

    /// Whether a fix is plausibly the same sound heard wrong, not a different thought.
    nonisolated static func soundsAlike(_ a: String, _ b: String) -> Bool {
        let a = a.lowercased(), b = b.lowercased()
        if a == b { return true }  // casing
        if Phonetics.jaroWinkler(a, b) >= 0.8 { return true }
        let codeA = Phonetics.metaphone(a), codeB = Phonetics.metaphone(b)
        guard !codeA.isEmpty, !codeB.isEmpty else { return false }
        return Phonetics.levenshtein(codeA, codeB) <= max(1, max(codeA.count, codeB.count) / 3)
    }

    /// Letters and digits only, spaces dropped: "Grok Bot," → "GrokBot".
    private nonisolated static func letters(_ text: String) -> String {
        String(text.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    /// Surrounding punctuation off: "Bot," → "Bot".
    private nonisolated static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .punctuationCharacters.union(.whitespaces).union(.symbols))
    }
}

private extension AXUIElement {
    func value<T>(_ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, name as CFString, &value) == .success else { return nil }
        return value as? T
    }
}
