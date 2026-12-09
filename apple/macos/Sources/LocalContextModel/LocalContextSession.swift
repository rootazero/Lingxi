import AIHostBridge
import Foundation
import ORTContextBridge

/// Separate from admission: a blocking Run here must never prevent public cancel from executing.
internal actor LocalContextSession {
    private let resourceDirectory: URL
    private var loaded: Result<NativeContextScorer, LocalContextModelError>?

    init(resourceDirectory: URL) { self.resourceDirectory = resourceDirectory }

    func score(_ request: AIL2Request) throws -> AILocalContextScores {
        let candidates = request.payload.l1_preview
        guard request.privacy == .local, (1...12).contains(candidates.count),
              candidates.allSatisfy({ (1...4).contains($0.text.unicodeScalars.count) }),
              let context = LocalContextInput.context(request) else {
            throw LocalContextModelError.invalidRequest
        }
        if loaded == nil {
            loaded = Result { try NativeContextScorer(directory: resourceDirectory) }
                .mapError { _ in .unavailable }
        }
        let native = try loaded!.get()
        let bodies = try native.tokenizer.candidates(candidates.map(\.text))
        let withContext = try native.score(context: context, bodies: bodies)
        let withoutContext = try native.score(context: "", bodies: bodies)
        return AILocalContextScores(
            request: request.stamp, model_digest: LocalContextModel.modelDigest, policy_version: 1,
            context_digest: AIL2RustDigest.digest(Array(context.utf8)),
            scores: candidates.indices.map { index in
                AILocalCandidateScore(source_digest: candidates[index].source_digest,
                                      with_context: withContext[index], without_context: withoutContext[index])
            })
    }
}

private struct ModelInfo: Decodable {
    let layers: Int
    let heads: Int
    let head_dim: Int
    let width: Int
    let bos: Int64
    let unk: Int64
}
private struct Vocabulary: Decodable { let tokens: [String] }

/// Owned only by LocalContextSession. No cross-request KV/prefix state survives score().
internal final class NativeContextScorer {
    let tokenizer: LocalContextTokenizer
    private let info: ModelInfo
    private let session: LXContextORTSession

    init(directory: URL) throws {
        try LocalContextResources.verify(directory)
        info = try JSONDecoder().decode(ModelInfo.self, from: Data(contentsOf: directory.appendingPathComponent("model.json")))
        let vocabulary = try JSONDecoder().decode(Vocabulary.self, from: Data(contentsOf: directory.appendingPathComponent("vocab.json")))
        tokenizer = LocalContextTokenizer(tokens: vocabulary.tokens, bos: info.bos, unk: info.unk)
        session = try LXContextORTSession(modelPath: directory.appendingPathComponent("lm_step.ort").path)
    }

    private func tensor<T>(_ values: [T], _ type: LXContextORTElementType, _ shape: [Int]) throws -> LXContextORTTensor {
        let data = values.withUnsafeBytes { NSMutableData(bytes: $0.baseAddress, length: $0.count) }
        return try LXContextORTTensor(data: data, elementType: type, shape: shape.map(NSNumber.init(value:)))
    }

    func score(context: String, bodies: [[Int64]]) throws -> [Float] {
        do {
            let encoded = tokenizer.context(context)
            let cache = try initialState(encoded)
            let inputs = try candidateInputs(encodedCount: encoded.count, bodies: bodies, cache: cache)
            let output = try session.run(withInputs: inputs)
            guard let result = output["scores"] else { throw LocalContextModelError.inference }
            let data = try result.copyFloatData()
            let scores = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            guard scores.count == bodies.count, scores.allSatisfy(\.isFinite) else { throw LocalContextModelError.inference }
            return scores
        } catch { throw LocalContextModelError.inference }
    }

    private func initialState(_ encoded: [Int64]) throws -> [String: LXContextORTTensor] {
        let count = encoded.count
        return try session.run(withInputs: [
            "cache_k": tensor([Float](), .float, [info.layers, info.heads, 0, info.head_dim]),
            "cache_v": tensor([Float](), .float, [info.layers, info.heads, 0, info.head_dim]),
            "cache_h": tensor([Float](), .float, [0, info.width]),
            "cache_z": tensor([Float](), .float, [0]),
            "nodes": tensor(encoded, .int64, [count]),
            "positions": tensor((0..<count).map(Int64.init), .int64, [count]),
            "visible": tensor((0..<count).flatMap { row in (0..<count).map { $0 <= row } }, .bool, [count, count]),
            "candidates": tensor([encoded[0]], .int64, [1, 1]),
            "steps": tensor([Int64(0)], .int64, [1, 1]),
            "lengths": tensor([Int64(1)], .int64, [1])
        ])
    }

    private func candidateInputs(encodedCount count: Int, bodies: [[Int64]],
                                 cache: [String: LXContextORTTensor]) throws -> [String: LXContextORTTensor] {
        var indices: [[Int64]: Int] = [:]
        var prefixes: [[Int64]] = []
        for body in bodies where body.count > 1 {
            for end in 1..<body.count {
                let prefix = Array(body.prefix(end))
                if indices[prefix] == nil {
                    indices[prefix] = count + prefixes.count
                    prefixes.append(prefix)
                }
            }
        }
        let width = bodies.map(\.count).max()!
        let padded = bodies.flatMap { $0 + Array(repeating: Int64(0), count: width - $0.count) }
        let steps: [Int64] = bodies.flatMap { body in
            (0..<width).map { column in
                column >= body.count ? 0 : column == 0 ? Int64(count - 1) : Int64(indices[Array(body.prefix(column))]!)
            }
        }
        let visible = prefixes.flatMap { prefix in
            Array(repeating: true, count: count) + prefixes.map { prefix.starts(with: $0) }
        }
        guard let k = cache["next_k"], let v = cache["next_v"], let h = cache["next_h"], let z = cache["next_z"] else {
            throw LocalContextModelError.inference
        }
        return try [
            "cache_k": k, "cache_v": v, "cache_h": h, "cache_z": z,
            "nodes": tensor(prefixes.map { $0.last! }, .int64, [prefixes.count]),
            "positions": tensor(prefixes.map { Int64(count + $0.count - 1) }, .int64, [prefixes.count]),
            "visible": tensor(visible, .bool, [prefixes.count, count + prefixes.count]),
            "candidates": tensor(padded, .int64, [bodies.count, width]),
            "steps": tensor(steps, .int64, [bodies.count, width]),
            "lengths": tensor(bodies.map { Int64($0.count) }, .int64, [bodies.count])
        ]
    }
}
