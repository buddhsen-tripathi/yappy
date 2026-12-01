import CoreML

/// Typed reads and writes on `MLMultiArray`s that respect strides: Neural Engine outputs can be
/// padded, so element `[.., i]` is not always at offset `i`.
extension MLMultiArray {
    /// A new zero-filled Float32 array.
    static func zeros(_ shape: [Int]) throws -> MLMultiArray {
        let array = try MLMultiArray(shape: shape.map { NSNumber(value: $0) }, dataType: .float32)
        array.withUnsafeMutableBytes { raw, _ in _ = raw.initializeMemory(as: UInt8.self, repeating: 0) }
        return array
    }

    static func int32(_ values: [Int32], shape: [Int]) throws -> MLMultiArray {
        let array = try MLMultiArray(shape: shape.map { NSNumber(value: $0) }, dataType: .int32)
        array.withUnsafeMutableBytes { raw, strides in
            let p = raw.bindMemory(to: Int32.self)
            for (i, v) in values.enumerated() { p[i * strides[strides.count - 1]] = v }
        }
        return array
    }

    /// Element at a multi-dimensional index, as Double.
    func double(at index: [Int]) -> Double {
        withUnsafeBytes { raw in
            let offset = zip(index, strides).reduce(0) { $0 + $1.0 * $1.1.intValue }
            switch dataType {
            case .float32: return Double(raw.load(fromByteOffset: offset * 4, as: Float32.self))
            case .float16: return Double(raw.load(fromByteOffset: offset * 2, as: Float16.self))
            case .double: return raw.load(fromByteOffset: offset * 8, as: Double.self)
            case .int32: return Double(raw.load(fromByteOffset: offset * 4, as: Int32.self))
            default: return self[index.map { NSNumber(value: $0) }].doubleValue
            }
        }
    }

    func int(at index: [Int]) -> Int { Int(double(at: index)) }

    /// The last axis at a fixed leading index (e.g. the 64 entries of `[1, 1, 1, 64]`).
    func lastAxis(prefix: [Int]) -> [Double] {
        (0..<shape[shape.count - 1].intValue).map { double(at: prefix + [$0]) }
    }

    /// Copies `[0, :, t]` of a `[1, C, T]` array into `destination` (a contiguous `[1, C, 1]` Float32 array).
    func copyColumn(_ t: Int, into destination: MLMultiArray) {
        let channels = shape[1].intValue
        let cStride = strides[1].intValue, tStride = strides[2].intValue
        destination.withUnsafeMutableBytes { dst, dstStrides in
            let out = dst.bindMemory(to: Float32.self)
            let outStride = dstStrides[1]
            withUnsafeBytes { src in
                switch dataType {
                case .float16:
                    let p = src.bindMemory(to: Float16.self)
                    for c in 0..<channels { out[c * outStride] = Float32(p[c * cStride + t * tStride]) }
                default:
                    let p = src.bindMemory(to: Float32.self)
                    for c in 0..<channels { out[c * outStride] = p[c * cStride + t * tStride] }
                }
            }
        }
    }
}
