import Accelerate
import CoreML
import Foundation

/// The small model that decides what "Yappy, …" asks for: the kind of request, which control on screen it
/// means and what to do with it (`train/decide.py`). It reads the request and each control's name separately, so an app's controls can be read before the user has finished talking.
/// A pass over 32 texts takes a few milliseconds on the Neural Engine.
actor DecisionModel {
    struct Decision: Sendable {
        /// "show", "do", "text", "answer", "lookup", "cancel", or the name of a Mac action.
        var route: String
        /// How sure it is of `route`, 0 to 1.
        var confidence: Double
        /// What to do with the control: "press", "turnOn", "set" and so on.
        var operation: String

        /// Sure that it's about finding or using something in the app in front.
        var isAboutTheApp: Bool { ["show", "do"].contains(route) && confidence >= DecisionModel.sureEnough }
        /// Whether a control of this kind can take what's asked: a menu command has no value to set.
        func fits(_ kind: ScreenItem.Kind) -> Bool {
            guard route == "do" else { return true }
            switch operation {
            case "set", "type": return [.field, .slider, .popup].contains(kind)
            case "choose": return [.popup, .menuButton, .radio, .tab, .row, .menu, .menuItem].contains(kind)
            default: return true
            }
        }
        /// Sure that it's a question about anything else.
        var isQuestion: Bool { ["answer", "lookup"].contains(route) && confidence >= DecisionModel.sureEnough }
        fileprivate var embedding: [Float]
        fileprivate var none: Float
    }

    /// How well each control fits a request. `likely` is best first; the shares and `none` add up to 1.
    struct Match: Sendable {
        var likely: [(index: Int, share: Double)]
        var none: Double
    }

    /// How sure it has to be to decide by itself; less than this and Apple's model does. Chosen on
    /// generated apps it wasn't trained on: above it, the control it picks is right 89% of the time.
    static let sureEnough = 0.7

    private struct Config: Decodable {
        let routes, ops: [String]
        let batch, length: Int
        let scale: Float
    }

    private let model: MLModel
    private let config: Config
    private let tokenizer: WordPiece
    /// Names already read: an app's controls barely change from one request to the next.
    private var known: [String: [Float]] = [:]

    init(folder: URL) throws {
        config = try JSONDecoder().decode(Config.self, from: Data(contentsOf: folder.appending(path: "decide.json")))
        guard let tokenizer = WordPiece(vocabulary: folder.appending(path: "vocab.txt")) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.tokenizer = tokenizer
        let units = MLModelConfiguration()
        units.computeUnits = .cpuAndNeuralEngine
        model = try MLModel(contentsOf: folder.appending(path: "Decide.mlmodelc"), configuration: units)
    }

    /// The model that came with the app, warmed up; nil when this copy doesn't have it.
    static func installed() async -> DecisionModel? {
        guard let folder = Bundle.main.resourceURL?.appending(path: "Models/decide"),
              let model = try? DecisionModel(folder: folder) else { return nil }
        _ = try? await model.decide("Where is this?")
        return model
    }

    func decide(_ request: String) throws -> Decision {
        let out = try run([tokenizer.ids(request, limit: config.length)])
        func scores(_ name: String) -> [Float] { out.featureValue(for: name)!.multiArrayValue!.floats }
        let route = Self.shares(scores("route")), operation = scores("op"), embeddings = scores("embedding")
        let best = route.indices.max { route[$0] < route[$1] }!
        return Decision(route: config.routes[best], confidence: Double(route[best]),
                        operation: config.ops[operation.indices.max { operation[$0] < operation[$1] }!],
                        embedding: Array(embeddings.prefix(embeddings.count / config.batch)), none: scores("none")[0])
    }

    /// Reads controls ahead of time, so matching them later is instant.
    func learn(_ items: [ScreenItem]) throws { try read(items.map(Self.text)) }

    private func read(_ texts: [String]) throws {
        if known.count > 20_000 { known.removeAll() }
        let new = Array(Set(texts).subtracting(known.keys))
        for from in stride(from: 0, to: new.count, by: config.batch) {
            try Task.checkCancellation()
            let names = new[from..<min(new.count, from + config.batch)]
            let out = try run(names.map { tokenizer.ids($0, limit: config.length) })
            let all = out.featureValue(for: "embedding")!.multiArrayValue!.floats, width = all.count / config.batch
            for (r, name) in names.enumerated() { known[name] = Array(all[(r * width)..<((r + 1) * width)]) }
        }
    }

    /// The names nearest in meaning to any of `wanted`, nearest first: indices into `names`.
    func closest(to wanted: [String], among names: [String], limit: Int) throws -> [Int] {
        try read(names + wanted)
        let asked = wanted.map { known[$0]! }
        let scores = names.map { name in asked.map { vDSP.dot($0, known[name]!) }.max() ?? 0 }
        return Array(names.indices.sorted { (scores[$0], -$0) > (scores[$1], -$1) }.prefix(limit))
    }

    /// The controls that fit `decision`, best first.
    func match(_ decision: Decision, to items: [ScreenItem], limit: Int) throws -> Match {
        try learn(items)
        // The same command listed twice is one choice, not two that each look half as likely: the first that works.
        var place: [String: Int] = [:], choices: [Int] = []
        for (i, item) in items.enumerated() {
            if let k = place[Self.text(item)] {
                if item.isEnabled, !items[choices[k]].isEnabled { choices[k] = i }
            } else {
                place[Self.text(item)] = choices.count
                choices.append(i)
            }
        }
        let scores = choices.map { config.scale * vDSP.dot(decision.embedding, known[Self.text(items[$0])]!) }
        let shares = Self.shares(scores + [decision.none])
        let likely = choices.indices.sorted { shares[$0] > shares[$1] }.prefix(limit).map { (choices[$0], Double(shares[$0])) }
        return Match(likely: likely, none: Double(shares[choices.count]))
    }

    /// A control as the model learned to read them: "File > Export as PDF".
    static func text(_ item: ScreenItem) -> String {
        (item.path + [item.name]).joined(separator: " > ").replacingOccurrences(of: "…", with: "")
    }

    private func run(_ texts: [[Int32]]) throws -> MLFeatureProvider {
        let shape = [config.batch, config.length] as [NSNumber]
        let ids = try MLMultiArray(shape: shape, dataType: .int32), mask = try MLMultiArray(shape: shape, dataType: .int32)
        let count = config.batch * config.length, length = config.length
        ids.withUnsafeMutableBufferPointer(ofType: Int32.self) { i, _ in
            mask.withUnsafeMutableBufferPointer(ofType: Int32.self) { m, _ in
                for k in 0..<count { (i[k], m[k]) = (0, 0) }
                for (r, ids) in texts.enumerated() {
                    for (k, id) in ids.enumerated() { (i[r * length + k], m[r * length + k]) = (id, 1) }
                }
            }
        }
        return try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["input_ids": ids, "attention_mask": mask]))
    }

    private static func shares(_ scores: [Float]) -> [Float] {
        let top = scores.max() ?? 0
        let powers = scores.map { exp($0 - top) }
        return vDSP.divide(powers, vDSP.sum(powers))
    }
}

private extension MLMultiArray {
    /// Every number, in order, whatever type and padding CoreML chose.
    var floats: [Float] { MLShapedArray<Float>(converting: self).scalars }
}
