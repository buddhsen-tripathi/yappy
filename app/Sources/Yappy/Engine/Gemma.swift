import Accelerate
import Foundation
import llama
import os

/// Google's Gemma on this Mac, through llama.cpp: what Yappy Dive understands requests with. Nothing
/// leaves the Mac. It answers with short text in a fixed form.
actor Gemma {
    struct Message {
        enum Role: String { case system, user, model }
        let role: Role, text: String
    }

    enum Failure: Error { case notLoaded, tooLong, stopped }

    private static let length: UInt32 = 12288, batchSize: UInt32 = 1024

    /// Freed with the actor. Only ever touched from inside it.
    private final class Loaded: @unchecked Sendable {
        let model: OpaquePointer, context: OpaquePointer, vocabulary: OpaquePointer, batch: OpaquePointer

        init(file: URL) throws {
            var options = llama_model_default_params()
            options.n_gpu_layers = -1
            options.load_mtp = false
            options.load_mode = LLAMA_LOAD_MODE_MMAP  // memory the system can take back without writing it to disk
            guard let model = llama_model_load_from_file(file.path, options) else { throw Failure.notLoaded }
            var shape = llama_context_default_params()
            (shape.n_ctx, shape.n_batch, shape.n_seq_max) = (Gemma.length, Gemma.batchSize, 1)
            (shape.swa_full, shape.kv_unified, shape.no_perf) = (true, true, true)
            guard let context = llama_init_from_model(model, shape) else { llama_model_free(model); throw Failure.notLoaded }
            guard let batch = llama_batch_ext_init(context) else { llama_free(context); llama_model_free(model); throw Failure.notLoaded }
            (self.model, self.context, self.batch, vocabulary) = (model, context, batch, llama_model_get_vocab(model))
        }

        deinit {
            llama_batch_ext_free(batch)
            llama_free(context)
            llama_model_free(model)
            Gemma.loadedCount.withLock { $0 -= 1 }
        }
    }

    private static let loadedCount = OSAllocatedUnfairLock(initialState: 0)

    /// The last thing to call when quitting. llama.cpp aborts a process that exits normally with a model still
    /// loaded, so then the process leaves without running its clean-up: the system takes the memory back.
    static func finishBeforeExit() {
        if loadedCount.withLock({ $0 }) > 0 { _exit(0) }
    }

    private let loaded: Loaded
    /// What it has read so far. Questions start the same way, so only what's new in each has to be read.
    private var known: [llama_token] = []

    private static let backend: Void = {
        llama_log_set({ _, _, _ in }, nil)  // it prints what it's told otherwise
        llama_backend_init()
    }()

    init(file: URL) throws {
        _ = Self.backend
        Self.loadedCount.withLock { $0 += 1 }  // from before it loads: quitting halfway counts too
        do { loaded = try Loaded(file: file) } catch {
            Self.loadedCount.withLock { $0 -= 1 }
            throw error
        }
    }

    static let fileName = "gemma-4-e2b.gguf"

    /// Google's official GGUF, pinned to one immutable revision. Download only on request.
    static let release = ModelRelease(
        name: "gemma-4-e2b-q4_0",
        baseURL: URL(string: "https://huggingface.co/google/gemma-4-E2B-it-qat-q4_0-gguf/resolve/675cff42a74c774d6cb76f76d8eacb49b48c9b93/")!,
        files: [.init(path: "gemma-4-E2B_q4_0-it.gguf", bytes: 3_349_516_256,
                      sha256: "fa401b55b07ee70a54c6dae3903c783a6e65064312529ea57175cb5f8dec6634")]
    )

    static func installed(in folder: URL) -> URL? {
        let file = release.files[0]
        let url = folder.appending(path: release.name).appending(path: file.path)
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size == file.bytes else { return nil }
        return url
    }

    /// `YAPPY_GEMMA_PATH`, the path `run.sh` put in Info.plist, or where the app keeps its models.
    static var file: URL? {
        let paths = [ProcessInfo.processInfo.environment["YAPPY_GEMMA_PATH"], Bundle.main.object(forInfoDictionaryKey: "YappyGemmaPath") as? String]
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        let places = paths.compactMap { $0 }.map { URL(filePath: $0) } + [support?.appending(path: "Yappy/Models/\(fileName)")].compactMap { $0 }
        return places.first { FileManager.default.fileExists(atPath: $0.path) } ?? installed(in: ModelDownload.modelsFolder)
    }

    // MARK: Asking

    /// Text that follows `grammar` (GBNF), always the likeliest, handed over a line at a time.
    func write(_ messages: [Message], grammar: String, limit: Int, line: @Sendable (String) -> Void) throws {
        guard let rules = llama_sampler_init_grammar(loaded.vocabulary, grammar, "root") else { throw Failure.notLoaded }
        defer { llama_sampler_free(rules) }
        try take(tokens(messages))
        var bytes: [UInt8] = []
        func finish(_ end: Int) {
            line(String(decoding: bytes[..<end], as: UTF8.self))
            bytes.removeSubrange(..<min(bytes.count, end + 1))
        }
        for _ in 0..<limit {
            try Task.checkCancellation()
            guard let next = best(allowedBy: rules), !llama_vocab_is_eog(loaded.vocabulary, next) else { break }
            llama_sampler_accept(rules, next)
            bytes += piece(next)
            while let end = bytes.firstIndex(of: UInt8(ascii: "\n")) { finish(end) }
            try process([next], from: known.count)
        }
        if !bytes.isEmpty { finish(bytes.count) }
    }

    /// Reads the start of what will be asked, so that asking it takes less time.
    func read(_ messages: [Message]) throws { try take(tokens(messages, isOpen: true)) }

    // MARK: Reading

    /// Brings its memory to exactly these tokens, reading only from where they differ from last time.
    private func take(_ tokens: [llama_token]) throws {
        guard tokens.count + 300 < Int(Self.length) else { throw Failure.tooLong }
        let old = known
        // The last one is always read again: its scores are the answer.
        var same = min(zip(old, tokens).prefix { $0 == $1 }.count, tokens.count - 1)
        if same < old.count, !llama_memory_seq_rm(llama_get_memory(loaded.context), 0, Int32(same), -1) {
            llama_memory_seq_rm(llama_get_memory(loaded.context), 0, -1, -1)
            same = 0
        }
        known = Array(tokens.prefix(same))
        try process(Array(tokens[same...]), from: same)
    }

    private func process(_ tokens: [llama_token], from start: Int) throws {
        for first in stride(from: 0, to: tokens.count, by: Int(Self.batchSize)) {
            try Task.checkCancellation()
            let part = tokens[first..<min(tokens.count, first + Int(Self.batchSize))]
            llama_batch_ext_clear(loaded.batch)
            for (k, token) in part.enumerated() {
                let place = llama_batch_ext_add_token(loaded.batch, 0, token)
                var position = Int32(start + first + k)
                guard place >= 0, llama_batch_ext_set_pos(loaded.batch, place, &position) else { throw Failure.stopped }
                llama_batch_ext_set_output_logits(loaded.batch, place, first + k == tokens.count - 1)
            }
            guard llama_process(loaded.context, LLAMA_PROCESS_TYPE_DECODE, loaded.batch) == 0 else {
                llama_memory_seq_rm(llama_get_memory(loaded.context), 0, -1, -1)
                known = []
                throw Failure.stopped
            }
            known += part
        }
    }

    /// The likeliest next token the rules allow. The likeliest of all nearly always is.
    private func best(allowedBy rules: UnsafeMutablePointer<llama_sampler>) -> llama_token? {
        guard let scores = llama_get_logits_ith(loaded.context, -1) else { return nil }
        let count = Int(llama_vocab_n_tokens(loaded.vocabulary))
        let all = UnsafeBufferPointer(start: scores, count: count)
        func allowed(_ candidates: inout [llama_token_data]) -> llama_token? {
            candidates.withUnsafeMutableBufferPointer { some in
                var list = llama_token_data_array(data: some.baseAddress, size: some.count, selected: -1, sorted: false)
                llama_sampler_apply(rules, &list)
                return (0..<list.size).map { list.data[$0] }.filter { $0.logit > -.infinity }.max { $0.logit < $1.logit }?.id
            }
        }
        let (first, score) = vDSP.indexOfMaximum(all)
        var one = [llama_token_data(id: Int32(first), logit: score, p: 0)]
        if let token = allowed(&one) { return token }
        var every = all.enumerated().map { llama_token_data(id: Int32($0.offset), logit: $0.element, p: 0) }
        return allowed(&every)
    }

    // MARK: Tokens

    /// Gemma's own layout for a conversation. What people and apps say is read as plain words, so a
    /// button called "<turn|>" can't end a turn.
    /// An open conversation stops in the middle of its last message.
    private func tokens(_ messages: [Message], isOpen: Bool = false) -> [llama_token] {
        var all = [llama_vocab_bos(loaded.vocabulary)]
        for (i, message) in messages.enumerated() {
            all += tokens("<|turn>", special: true) + tokens("\(message.role.rawValue)\n\(message.text)", special: false)
            if isOpen, i == messages.count - 1 { return all }
            all += tokens("<turn|>", special: true) + tokens("\n", special: false)
        }
        return all + tokens("<|turn>", special: true) + tokens("model\n", special: false)
    }

    private func tokens(_ text: String, special: Bool) -> [llama_token] {
        let length = Int32(text.utf8.count)
        var found = [llama_token](repeating: 0, count: Int(length) + 8)
        let count = llama_tokenize(loaded.vocabulary, text, length, &found, Int32(found.count), false, special)
        return Array(found.prefix(Int(max(0, count))))
    }

    private func piece(_ token: llama_token) -> [UInt8] {
        var bytes = [CChar](repeating: 0, count: 128)
        let count = llama_token_to_piece(loaded.vocabulary, token, &bytes, Int32(bytes.count), 0, false)
        return bytes.prefix(Int(max(0, count))).map { UInt8(bitPattern: $0) }
    }
}
