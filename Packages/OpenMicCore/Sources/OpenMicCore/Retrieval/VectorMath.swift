/// Embedding helpers. Vectors are L2-normalised once at write time so that
/// cosine similarity is a plain dot product at query time.
public enum VectorMath {
    public static func dot(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var sum: Float = 0
        for i in a.indices { sum += a[i] * b[i] }
        return sum
    }

    public static func normalized(_ v: [Double]) -> [Float]? {
        let norm = v.reduce(0) { $0 + $1 * $1 }.squareRoot()
        guard norm > 0, norm.isFinite else { return nil }
        return v.map { Float($0 / norm) }
    }

    /// Mean of several vectors (e.g. one per sentence), then normalised.
    public static func meanNormalized(_ vectors: [[Double]]) -> [Float]? {
        guard let dimension = vectors.first?.count, dimension > 0 else { return nil }
        var sum = [Double](repeating: 0, count: dimension)
        var count = 0
        for v in vectors where v.count == dimension {
            for i in 0..<dimension { sum[i] += v[i] }
            count += 1
        }
        guard count > 0 else { return nil }
        return normalized(sum)
    }

    public static func encode(_ v: [Float]) -> [UInt8] {
        v.withUnsafeBytes { Array($0) }
    }

    public static func decode(_ bytes: [UInt8]) -> [Float] {
        guard bytes.count % MemoryLayout<Float>.size == 0 else { return [] }
        return bytes.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }

    // MARK: Compact (int8) storage

    /// Unit vectors have components in -1...1, so int8 with a fixed scale keeps
    /// ranking intact at a quarter of the size.
    public static func quantize(_ v: [Float]) -> [UInt8] {
        v.map { UInt8(bitPattern: Int8(max(-127, min(127, ($0 * 127).rounded())))) }
    }

    public static func dequantize(_ bytes: [UInt8]) -> [Float] {
        bytes.map { Float(Int8(bitPattern: $0)) / 127 }
    }
}
