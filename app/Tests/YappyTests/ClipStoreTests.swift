import ApplicationServices
import AVFoundation
import Foundation
import Testing
@testable import Yappy

@Suite("Clips")
struct ClipStoreTests {
    func temporaryStore() -> ClipStore {
        ClipStore(directory: FileManager.default.temporaryDirectory.appending(path: "yappy-clips-\(UUID().uuidString)"))
    }

    @Test func wavHeaderDescribes16kMono16Bit() {
        let data = ClipStore.wav([0, 0.5, -1, 2], sampleRate: 16_000)
        #expect(data.count == 44 + 8)
        #expect(String(decoding: data[0..<4], as: UTF8.self) == "RIFF")
        #expect(String(decoding: data[8..<12], as: UTF8.self) == "WAVE")
        func u32(_ at: Int) -> UInt32 { data[at..<at + 4].enumerated().reduce(0) { $0 | UInt32($1.element) << (8 * $1.offset) } }
        func i16(_ at: Int) -> Int16 { Int16(bitPattern: UInt16(data[at]) | UInt16(data[at + 1]) << 8) }
        #expect(u32(24) == 16_000)
        #expect(u32(40) == 8)
        #expect(i16(44) == 0)
        #expect(i16(46) == 16_384)
        #expect(i16(48) == -Int16.max)
        #expect(i16(50) == Int16.max)  // clipped
    }

    @Test func savedClipPlaysBack() throws {
        let store = temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let id = UUID()
        let tone = (0..<16_000).map { Float(sin(Double($0) * 2 * .pi * 440 / 16_000)) * 0.3 }
        try store.save(tone, sampleRate: 16_000, id: id)
        #expect(store.contains(id))
        let file = try AVAudioFile(forReading: store.url(for: id))
        #expect(file.fileFormat.sampleRate == 16_000)
        #expect(file.fileFormat.channelCount == 1)
        #expect(file.length == 16_000)
    }

    @Test func noteTravelsWithItsClip() throws {
        let store = temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let (kept, pruned) = (UUID(), UUID())
        let note = ClipStore.Note(at: Date(timeIntervalSince1970: 1_800_000_000), app: "Slack",
                                  bundleID: "com.tinyspeck.slackmacgap", profile: .chat, heard: "Okay, press enter.", typed: "Okay",
                                  actions: ["send(enter)"], previous: nil)
        try store.save([0.1], sampleRate: 16_000, id: pruned, note: note)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 0)],
                                              ofItemAtPath: store.url(for: pruned).path(percentEncoded: false))
        try store.save([0.1], sampleRate: 16_000, id: kept, note: note, limit: 1)
        #expect(store.note(for: kept) == note)
        #expect(store.note(for: pruned) == nil)  // pruned with its clip
        store.delete(kept)
        #expect(store.note(for: kept) == nil)
    }

    @Test func keepsOnlyTheNewest() throws {
        let store = temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        var ids: [UUID] = []
        for index in 0..<5 {
            let id = UUID()
            ids.append(id)
            try store.save([0.1], sampleRate: 16_000, id: id, limit: 3)
            // Distinct modification times, oldest first.
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(index))],
                                                  ofItemAtPath: store.url(for: id).path(percentEncoded: false))
        }
        store.prune(keeping: 3)
        #expect(ids.map(store.contains) == [false, false, true, true, true])
        #expect(store.usage().count == 3)

        store.delete(ids[4])
        #expect(!store.contains(ids[4]))
        store.clear()
        #expect(store.usage().count == 0)
    }

    @Test func copyTakesTheDictatedWordsOnly() {
        let mixed = AppState.Dictation(text: "ship it · ↳ Enter", typed: "ship it", isCommand: true, commitMs: 90)
        #expect(mixed.copyText == "ship it")
        let commandOnly = AppState.Dictation(text: "↳ Enter", isCommand: true, commitMs: 90)
        #expect(!commandOnly.canCopy)
        let plain = AppState.Dictation(text: "hello there", isCommand: false, commitMs: 90)
        #expect(plain.copyText == "hello there")
    }

    @Test @MainActor func historyDropsClipFlagsPastTheLimit() {
        let state = AppState()
        for _ in 0..<(ClipStore.limit + 2) {
            state.record(.init(text: "x", isCommand: false, commitMs: 1, hasClip: true))
        }
        #expect(state.history.prefix(ClipStore.limit).allSatisfy { $0.hasClip })
        #expect(state.history.dropFirst(ClipStore.limit).allSatisfy { !$0.hasClip })
        state.forgetClips()
        #expect(state.history.allSatisfy { !$0.hasClip })
        let first = state.history[0].id
        state.removeDictation(first)
        #expect(!state.history.contains { $0.id == first })
    }

    @Test func oldPreferencesKeepClipsByDefault() throws {
        let prefs = try JSONDecoder().decode(Preferences.self, from: Data(#"{"keepStats": false}"#.utf8))
        #expect(prefs.keepClips)
        #expect(!prefs.keepAllClips)  // the last 50 unless asked for all
        #expect(!prefs.keepStats)
    }
}

@Suite("Paste target")
struct PasteTargetTests {
    @Test func onlyADefiniteNothingSkipsThePaste() {
        typealias F = FocusContext
        #expect(F.pasteTarget(focusedElement: .success, focusedWindow: .noValue) == .available)
        #expect(F.pasteTarget(focusedElement: .noValue, focusedWindow: .success) == .available)
        #expect(F.pasteTarget(focusedElement: .noValue, focusedWindow: .noValue) == .none)
        // An app that doesn't answer, or doesn't describe its focus, still gets the paste.
        #expect(F.pasteTarget(focusedElement: .cannotComplete, focusedWindow: .noValue) == .unknown)
        #expect(F.pasteTarget(focusedElement: .attributeUnsupported, focusedWindow: .noValue) == .unknown)
        #expect(F.pasteTarget(focusedElement: .noValue, focusedWindow: .apiDisabled) == .unknown)
    }
}
