import Accelerate
import Foundation
import NaturalLanguage

final class NativeEmbedder: @unchecked Sendable {
    static let shared = NativeEmbedder()

    private let lock = NSLock()
    private var sentenceEmbedding: NLEmbedding?
    private var wordEmbedding: NLEmbedding?
    private var loaded = false

    private(set) var dimension: Int = 512

    func warmup() {
        lock.lock()
        defer { lock.unlock() }
        guard !loaded else { return }
        sentenceEmbedding = NLEmbedding.sentenceEmbedding(for: .english)
        wordEmbedding = NLEmbedding.wordEmbedding(for: .english)
        if let dim = sentenceEmbedding?.dimension ?? wordEmbedding?.dimension {
            dimension = dim
        }
        loaded = true
    }

    func embed(_ text: String) -> [Float]? {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }

        // NLEmbedding is not guaranteed thread-safe across concurrent vector(for:) calls.
        lock.lock()
        defer { lock.unlock() }

        if !loaded {
            sentenceEmbedding = NLEmbedding.sentenceEmbedding(for: .english)
            wordEmbedding = NLEmbedding.wordEmbedding(for: .english)
            if let dim = sentenceEmbedding?.dimension ?? wordEmbedding?.dimension {
                dimension = dim
            }
            loaded = true
        }

        // NLEmbedding sentenceEmbedding works best on <= ~512 chars / single-line text.
        let normalizedInput = cleaned
            .replacingOccurrences(of: "\n", with: " ")
            .prefix(1000)

        if let sEmb = sentenceEmbedding, let vec = sEmb.vector(for: String(normalizedInput)) {
            return normalize(vec.map { Float($0) })
        }

        // Fallback: average word embeddings
        if let wEmb = wordEmbedding {
            let tokens = cleaned.lowercased().split { !$0.isLetter && !$0.isNumber }.prefix(64)
            var sum = [Double](repeating: 0, count: wEmb.dimension)
            var count = 0
            for token in tokens {
                if let vec = wEmb.vector(for: String(token)) {
                    for i in 0..<sum.count { sum[i] += vec[i] }
                    count += 1
                }
            }
            if count > 0 {
                let inv = 1.0 / Double(count)
                return normalize(sum.map { Float($0 * inv) })
            }
        }
        return nil
    }

    func normalize(_ vec: [Float]) -> [Float] {
        var norm: Float = 0
        vDSP_svesq(vec, 1, &norm, vDSP_Length(vec.count))
        let denom = sqrt(norm)
        guard denom > 1e-8 else { return vec }
        var scale = 1.0 / denom
        var out = [Float](repeating: 0, count: vec.count)
        vDSP_vsmul(vec, 1, &scale, &out, 1, vDSP_Length(vec.count))
        return out
    }

    static func cosineSimilarity(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot: Float = 0
        vDSP_dotpr(a, 1, b, 1, &dot, vDSP_Length(a.count))
        return dot
    }
}
