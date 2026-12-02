import Foundation

/// A compiled Parakeet TDT export (`train/export_coreml.sh` + `train/compact_encoder.py`):
/// Preprocessor, Encoder_v2, Decoder and JointDecisionv3 `.mlmodelc`, the vocabulary,
/// and optionally `decoding.json` (the bundle's boosting profile).
struct ModelBundle: Sendable {
    static let modelNames = ["Preprocessor", "Encoder_v2", "Decoder", "JointDecisionv3"]

    let url: URL
    let vocabulary: [String]
    let profile: DecodingProfile?

    var name: String { url.lastPathComponent }

    func model(_ name: String) -> URL { url.appending(path: "\(name).mlmodelc") }

    init(url: URL) throws {
        let fm = FileManager.default
        for name in Self.modelNames where !fm.fileExists(atPath: url.appending(path: "\(name).mlmodelc").path) {
            throw ModelBundleError.missing("\(name).mlmodelc", in: url)
        }
        let vocabURL = url.appending(path: "parakeet_v3_vocab.json")
        guard let data = try? Data(contentsOf: vocabURL),
              let map = try? JSONDecoder().decode([String: String].self, from: data) else {
            throw ModelBundleError.missing("parakeet_v3_vocab.json", in: url)
        }
        vocabulary = try (0..<map.count).map { i in
            guard let piece = map[String(i)] else { throw ModelBundleError.badVocabulary }
            return piece
        }
        let profileURL = url.appending(path: "decoding.json")
        profile = (try? Data(contentsOf: profileURL)).flatMap { try? JSONDecoder().decode(DecodingProfile.self, from: $0) }
        self.url = url
    }

    /// Bundle folder names, newest first: the open release, then the earlier lab model (still loads
    /// until a `yappy-0.1-beta` export exists).
    static let names = ["yappy-0.1-beta-coreml", "tier1_v1-coreml"]

    /// Where to look for the model, in order (each location tries every name in `names`):
    /// 1. The folder chosen in Settings (`preferred`), then the `YAPPY_MODEL_PATH` environment variable
    /// 2. `YappyModelPath` in Info.plist (`app/run.sh` points it at the repo's `exports/<name>`)
    /// 3. `Contents/Resources/Models/<name>` inside the app (`run.sh --package` ships it there)
    /// 4. `~/Library/Application Support/Yappy/Models/<name>`
    /// 5. `exports/<name>` or `../exports/<name>` from the working directory (`swift run`)
    static func candidateURLs(preferred: String? = nil) -> [URL] {
        var paths: [String] = []
        if let preferred, !preferred.isEmpty { paths.append(preferred) }
        if let path = ProcessInfo.processInfo.environment["YAPPY_MODEL_PATH"] { paths.append(path) }
        if let path = Bundle.main.object(forInfoDictionaryKey: "YappyModelPath") as? String { paths.append(path) }
        var urls = paths.map { URL(filePath: ($0 as NSString).expandingTildeInPath) }
        var folders: [URL] = []
        if let resources = Bundle.main.resourceURL { folders.append(resources.appending(path: "Models")) }
        if let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            folders.append(support.appending(path: "Yappy/Models"))
        }
        let cwd = URL(filePath: FileManager.default.currentDirectoryPath)
        folders += [cwd.appending(path: "exports"), cwd.appending(path: "../exports").standardizedFileURL]
        for folder in folders {
            urls += names.map { folder.appending(path: $0) }
        }
        return urls
    }

    /// The first candidate that holds a complete bundle.
    static func locate(preferred: String? = nil) throws -> ModelBundle {
        let candidates = candidateURLs(preferred: preferred)
        for url in candidates {
            if let bundle = try? ModelBundle(url: url) { return bundle }
        }
        throw ModelBundleError.notFound(candidates)
    }
}

enum ModelBundleError: LocalizedError {
    case missing(String, in: URL)
    case badVocabulary
    case notFound([URL])

    var errorDescription: String? {
        switch self {
        case .missing(let file, let url): "\(file) is missing from \(url.path)"
        case .badVocabulary: "parakeet_v3_vocab.json has gaps"
        case .notFound(let urls): "No model bundle found. Looked in: " + urls.map(\.path).joined(separator: ", ")
        }
    }
}
