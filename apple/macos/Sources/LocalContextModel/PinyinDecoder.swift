import AIHostBridge
import CryptoKit
import Foundation
import ORTContextBridge

public enum PinyinDecoderError: Error, Equatable, Sendable {
    case unavailable, invalidPackage, invalidRequest, inference
}

/// 独立本地整句拼音解码器。
///
/// 只在模型包被显式选择、逐文件校验通过后可用；任何失败都只影响解码补充项，
/// 调用方原有的 L1 候选保持不变。
public actor PinyinDecoder: AILocalPinyinDecoding {
    /// 宿主接受的解码策略版本，与 Rust `LOCAL_DECODE_POLICY_VERSION` 一致。
    public static let policyVersion: UInt32 = 1
    /// 导出契约 `max_results`：解码最多两个候选。
    public static let maxResults = 2
    /// 导出契约 `max_syllables`：一次解码的音节数上限。
    public static let maxSyllables = 32

    private let resourceDirectory: URL
    private var loaded: Result<NativePinyinDecoder, PinyinDecoderError>?

    public init(resourceDirectory: URL) { self.resourceDirectory = resourceDirectory }

    /// 后台校验并预热模型包；失败只标记不可用，不影响传统路径。
    public func prepare() async {
        _ = try? load().decode(syllables: ["ni"], limit: 1)
    }

    /// 派发信封入口：音节路径取自未锁定段的规范拼音，与宿主权威路径一致。
    public func decode(_ request: AIL2Request) async throws -> AILocalDecodeResult {
        try Task.checkCancellation()
        guard request.privacy == .local else { throw PinyinDecoderError.invalidRequest }
        let syllables = request.payload.normalized_pinyin
            .split(whereSeparator: { $0 == " " })
            .map(String.init)
        guard !syllables.isEmpty, syllables.count <= AILocalDecodeWireLimit.textScalars,
              syllables.joined(separator: " ") == request.payload.normalized_pinyin else {
            throw PinyinDecoderError.invalidRequest
        }
        let native = try load()
        try Task.checkCancellation()
        let results = native.decode(syllables: syllables, limit: Self.maxResults)
        // ORT cannot interrupt this native call. Discard a revoked task on return.
        try Task.checkCancellation()
        return AILocalDecodeResult(request: request.stamp, model_digest: native.modelDigest,
                                   policy_version: Self.policyVersion,
                                   candidates: results.map { AILocalDecodeCandidate(text: $0.0, score: $0.1) })
    }

    /// 纯音节路径解码；不需要任何 L1 候选预览。
    ///
    /// 语义与离线导出工具 `core/tools/experiments/pinyin_decoder/export.py` 一致：
    /// 非法输入与失败的推理都返回空结果，由调用方保留原有候选。
    public func decode(syllables: [String], limit: Int) async throws -> [(String, Float)] {
        try Task.checkCancellation()
        return try load().decode(syllables: syllables, limit: limit)
    }

    private func load() throws -> NativePinyinDecoder {
        if loaded == nil {
            loaded = Result { try NativePinyinDecoder(directory: resourceDirectory) }
                .mapError { error in (error as? PinyinDecoderError) ?? .unavailable }
        }
        return try loaded!.get()
    }
}

/// 已校验的模型包内容。只在逐文件摘要校验通过后构造。
internal struct PinyinDecoderPackage {
    let modelData: Data
    let modelDigest: AIL2Digest
    let syllableIDs: [String: Int]
    let characters: [String]
    /// 每个音节的字符下标分组，保持字符表原序。
    let groups: [[Int]]

    /// 项目核验过的清单摘要（任务 6 的隔离导出包）。
    static let manifestDigest = "c43193be8612f5f0b34daa1bed6001165ac8922defe3856317dfa7dd8673d8b4"
    static let manifestLimit = 32768
    static let fileLimits: [String: Int] = [
        "decoder.onnx": 8 << 20,
        "characters.json": 128 << 10,
        "syllables.json": 8192,
        "NOTICE": 8192,
        "LICENSE-CC-BY-SA-3.0.txt": 65536,
        "LICENSE-CC-BY-SA-4.0.txt": 65536,
        "pages.txt": 16 << 20
    ]
    static let syllableCount = 414
    static let maximumCharacters = 4096

    static func verify(_ directory: URL) throws -> PinyinDecoderPackage {
        do {
            let manifestData = try readVerified(directory, name: "manifest.json", limit: manifestLimit,
                                                digest: manifestDigest)
            let manifest = try JSONDecoder().decode(PackageManifest.self, from: manifestData)
            try verifyContract(manifest)
            var files: [String: Data] = [:]
            for name in fileLimits.keys {
                guard let digest = manifest.sha256[name] else { throw PinyinDecoderError.invalidPackage }
                files[name] = try readVerified(directory, name: name, limit: fileLimits[name]!, digest: digest)
            }
            guard Set(manifest.sha256.keys) == Set(fileLimits.keys) else {
                throw PinyinDecoderError.invalidPackage
            }
            let syllables = try JSONDecoder().decode([String].self, from: files["syllables.json"]!)
            guard syllables.count == syllableCount,
                  syllables == syllables.sorted(), Set(syllables).count == syllableCount else {
                throw PinyinDecoderError.invalidPackage
            }
            let entries = try JSONDecoder().decode([[IntOrString]].self, from: files["characters.json"]!)
            guard !entries.isEmpty, entries.count <= maximumCharacters else {
                throw PinyinDecoderError.invalidPackage
            }
            var characters: [String] = []
            var groups = [[Int]](repeating: [], count: syllableCount)
            var seen: Set<String> = []
            for (index, entry) in entries.enumerated() {
                guard entry.count == 2, let character = entry[0].text, let sid = entry[1].number,
                      character.unicodeScalars.count == 1, isHan(character.unicodeScalars.first!),
                      (0..<syllableCount).contains(sid), seen.insert(character).inserted else {
                    throw PinyinDecoderError.invalidPackage
                }
                characters.append(character)
                groups[sid].append(index)
            }
            guard manifest.output.shape == [.number(1), .text("length"), .number(characters.count)] else {
                throw PinyinDecoderError.invalidPackage
            }
            let modelDigest = try digestBytes(manifest.sha256["decoder.onnx"]!)
            var syllableIDs: [String: Int] = [:]
            syllableIDs.reserveCapacity(syllables.count)
            for (index, syllable) in syllables.enumerated() { syllableIDs[syllable] = index }
            return PinyinDecoderPackage(modelData: files["decoder.onnx"]!, modelDigest: modelDigest, syllableIDs: syllableIDs,
                                         characters: characters, groups: groups)
        } catch let error as PinyinDecoderError {
            throw error
        } catch {
            throw PinyinDecoderError.invalidPackage
        }
    }

    private static func verifyContract(_ manifest: PackageManifest) throws {
        guard manifest.version == 1,
              manifest.preprocessing == "wiki-nfkc-han-mono-v1",
              manifest.max_syllables == 32,
              manifest.max_results == 2,
              manifest.weights == false,
              manifest.opset == 17,
              manifest.runtime == "onnxruntime-1.24.2-cpu",
              manifest.source == "20231101.zh",
              manifest.input.name == "syllables",
              manifest.input.type == "tensor(int64)",
              manifest.input.shape == [.number(1), .text("length")],
              manifest.output.name == "scores",
              manifest.output.type == "tensor(float)" else {
            throw PinyinDecoderError.invalidPackage
        }
    }

    private static func isHan(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        return (0x3400...0x4DBF).contains(value) || (0x4E00...0x9FFF).contains(value)
    }

    private static func readVerified(_ directory: URL, name: String, limit: Int,
                                     digest: String) throws -> Data {
        let url = directory.appendingPathComponent(name)
        let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .fileSizeKey])
        guard values.isSymbolicLink != true, let size = values.fileSize, size > 0, size <= limit else {
            throw PinyinDecoderError.invalidPackage
        }
        let data = try Data(contentsOf: url)
        guard data.count == size, sha256Hex(data) == digest else { throw PinyinDecoderError.invalidPackage }
        return data
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func digestBytes(_ hex: String) throws -> AIL2Digest {
        guard hex.count == 64 else { throw PinyinDecoderError.invalidPackage }
        var bytes: AIL2Digest = []
        bytes.reserveCapacity(32)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else {
                throw PinyinDecoderError.invalidPackage
            }
            bytes.append(byte)
            index = next
        }
        return bytes
    }
}

/// 模型包清单。字段名与离线导出契约一一对应。
private struct PackageManifest: Decodable {
    struct Tensor: Decodable {
        let name: String
        let type: String
        let shape: [ShapeValue]
    }
    let version: Int
    let preprocessing: String
    let max_syllables: Int
    let max_results: Int
    let weights: Bool
    let opset: Int
    let runtime: String
    let source: String
    let input: Tensor
    let output: Tensor
    let sha256: [String: String]
}

private enum ShapeValue: Decodable, Equatable {
    case number(Int)
    case text(String)

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let number = try? container.decode(Int.self) { self = .number(number); return }
        self = .text(try container.decode(String.self))
    }
}

/// 字符表条目：单字与音节下标。
private enum IntOrString: Decodable {
    case number(Int)
    case text(String)

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let number = try? container.decode(Int.self) { self = .number(number); return }
        self = .text(try container.decode(String.self))
    }

    var number: Int? {
        if case let .number(value) = self { return value }
        return nil
    }

    var text: String? {
        if case let .text(value) = self { return value }
        return nil
    }
}

/// 已校验模型包的原生执行体：ORT 会话与字符表。
internal final class NativePinyinDecoder {
    let modelDigest: AIL2Digest
    private let session: LXContextORTSession
    private let syllableIDs: [String: Int]
    private let characters: [String]
    private let groups: [[Int]]

    init(directory: URL) throws {
        let package = try PinyinDecoderPackage.verify(directory)
        modelDigest = package.modelDigest
        syllableIDs = package.syllableIDs
        characters = package.characters
        groups = package.groups
        session = try LXContextORTSession(modelData: package.modelData)
    }

    func decode(syllables: [String], limit: Int) -> [(String, Float)] {
        guard limit == 1 || limit == 2,
              !syllables.isEmpty, syllables.count <= PinyinDecoder.maxSyllables else { return [] }
        var ids: [Int] = []
        ids.reserveCapacity(syllables.count)
        for syllable in syllables {
            guard let id = syllableIDs[syllable] else { return [] }
            ids.append(id)
        }
        do {
            let input = try tensor(ids.map(Int64.init), .int64, [1, ids.count])
            let output = try session.run(withInputs: ["syllables": input], outputNames: ["scores"])
            guard let scoresTensor = output["scores"] else { return [] }
            let data = try scoresTensor.copyFloatData()
            let scores = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            return Self.rank(scores: scores, ids: ids, characters: characters, groups: groups, limit: limit)
        } catch {
            // 失败的推理不得影响调用方原有的 L1 结果。
            return []
        }
    }

    private func tensor(_ values: [Int64], _ type: LXContextORTElementType,
                        _ shape: [Int]) throws -> LXContextORTTensor {
        let data = values.withUnsafeBytes { NSMutableData(bytes: $0.baseAddress, length: $0.count) }
        return try LXContextORTTensor(data: data, elementType: type, shape: shape.map(NSNumber.init(value:)))
    }

    /// 与离线导出工具 `export.py` 的 `rank` 同语义：
    /// 逐位置在该音节的字符组内取最高分，累加 log-sum-exp；
    /// 第二候选只替换 log-gap 最大的一个位置。
    static func rank(scores: [Float], ids: [Int], characters: [String], groups: [[Int]],
                     limit: Int) -> [(String, Float)] {
        let positions = ids.count
        let vocabulary = characters.count
        guard positions > 0, scores.count == positions * vocabulary,
              scores.allSatisfy({ $0.isFinite }) else { return [] }
        var best: [String] = []
        best.reserveCapacity(positions)
        var total = 0.0
        var second: (gap: Double, position: Int, replacement: String)?
        for position in 0..<positions {
            let group = groups[ids[position]]
            guard !group.isEmpty else { return [] }
            let values = group.map { Double(scores[position * vocabulary + $0]) }
            let order = values.indices.sorted { left, right in
                values[left] == values[right] ? left < right : values[left] > values[right]
            }
            best.append(characters[group[order[0]]])
            let maximum = values[order[0]]
            let shifted = values.map { $0 - maximum }
            total -= log(shifted.reduce(0.0) { $0 + exp($1) })
            if limit == 2, group.count > 1 {
                let gap = shifted[order[1]]
                if second == nil || gap > second!.gap {
                    second = (gap, position, characters[group[order[1]]])
                }
            }
        }
        var result: [(String, Float)] = [(best.joined(), Float(total))]
        if let second {
            var variant = best
            variant[second.position] = second.replacement
            result.append((variant.joined(), Float(total + second.gap)))
        }
        return result
    }
}

/// 模型包的显式选择与导入。
///
/// 未选择时解码保持关闭；导入只接受逐文件摘要校验通过的包。
public enum PinyinDecoderPackageStore {
    /// 用户显式选择的模型包目录。
    public static let selectionKey = "LingxiPinyinDecoderPackage"

    public static func selectedDirectory(defaults: UserDefaults = .standard) -> URL? {
        guard let path = defaults.string(forKey: selectionKey), path.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    /// 导入模型包：先逐文件校验，再复制到目标目录并记录选择。
    ///
    /// 校验失败不写入任何内容，也不改变既有选择。
    @discardableResult
    public static func importPackage(from source: URL, into destination: URL,
                                     defaults: UserDefaults = .standard) async throws -> URL {
        try await Task.detached(priority: .utility) {
            try installVerifiedPackage(from: source, into: destination)
        }.value
        defaults.set(destination.path, forKey: selectionKey)
        return destination
    }

    private static func installVerifiedPackage(from source: URL, into destination: URL) throws {
        _ = try PinyinDecoderPackage.verify(source)
        let manager = FileManager.default
        let staging = destination.deletingLastPathComponent().appendingPathComponent("importing-\(UUID().uuidString)", isDirectory: true)
        do {
            try manager.createDirectory(at: staging, withIntermediateDirectories: true)
            for name in ["manifest.json"] + PinyinDecoderPackage.fileLimits.keys.sorted() {
                let file = source.appendingPathComponent(name)
                try manager.copyItem(at: file, to: staging.appendingPathComponent(name))
            }
            // 复制后按目标路径重新校验，避免复制过程引入不一致。
            _ = try PinyinDecoderPackage.verify(staging)
            if manager.fileExists(atPath: destination.path) {
                let attributes = try destination.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard attributes.isDirectory == true, attributes.isSymbolicLink == false else {
                    throw PinyinDecoderError.invalidPackage
                }
                let names = try manager.contentsOfDirectory(atPath: destination.path)
                if !names.isEmpty {
                    // 校验完整旧包，同时排除校验器不读取的额外文件。
                    guard Set(names) == Set(PinyinDecoderPackage.fileLimits.keys).union(["manifest.json"]) else {
                        throw PinyinDecoderError.invalidPackage
                    }
                    _ = try PinyinDecoderPackage.verify(destination)
                }
                _ = try manager.replaceItemAt(destination, withItemAt: staging)
            } else {
                try manager.moveItem(at: staging, to: destination)
            }
        } catch {
            try? manager.removeItem(at: staging)
            throw PinyinDecoderError.invalidPackage
        }
    }
}
