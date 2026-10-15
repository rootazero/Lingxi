import AIHostBridge
import CloudAI
import Foundation
import Testing

// Cloud L2 传输层单测（Task 7）：覆盖词法检查、解码器、临时注册表、body 编码。
// 不触网、不发真实凭据、不创建任何 Foundation RunLoop 长期对象。

@Suite("CloudL2LexicalJSONCheck")
struct CloudL2LexicalJSONCheckTests {
    private let allowed: Set<String> = CloudL2ResponseField.topLevelAllowed

    @Test("accepts well-formed rank payload")
    func acceptsWellFormed() throws {
        let payload = #"{"operation":"rank","schema":2,"rank":[0,1,2]}"#
        try CloudL2LexicalJSONCheck.check(Data(payload.utf8), allowedTopLevel: allowed)
    }

    @Test("rejects unknown top-level field")
    func rejectsUnknownTopLevelField() {
        let payload = #"{"operation":"rank","schema":2,"eavesdrop":[1,2]}"#
        do {
            try CloudL2LexicalJSONCheck.check(Data(payload.utf8), allowedTopLevel: allowed)
            Issue.record("expected throw")
        } catch let e as CloudL2ResponseDecoderError {
            if case .unknownField = e { return }
            Issue.record("expected unknownField, got \(e)")
        } catch { Issue.record("wrong error: \(error)") }
    }

    @Test("rejects duplicate top-level field")
    func rejectsDuplicateTopLevel() {
        let payload = #"{"operation":"rank","operation":"continue","schema":2}"#
        do {
            try CloudL2LexicalJSONCheck.check(Data(payload.utf8), allowedTopLevel: allowed)
            Issue.record("expected throw")
        } catch let e as CloudL2ResponseDecoderError {
            if case .duplicateField = e { return }
            Issue.record("expected duplicateField, got \(e)")
        } catch { Issue.record("wrong error: \(error)") }
    }

    @Test("detects escape-equivalent duplicate key")
    func rejectsEscapeEquivalentDuplicate() {
        // "operation" 与 "op\u0065ration" 是同 key；词法层必须解出转义比较。
        let payload = #"{"operation":"rank","op\u0065ration":"continue","schema":2}"#
        do {
            try CloudL2LexicalJSONCheck.check(Data(payload.utf8), allowedTopLevel: allowed)
            Issue.record("expected throw")
        } catch let e as CloudL2ResponseDecoderError {
            if case .duplicateField = e { return }
            Issue.record("expected duplicateField, got \(e)")
        } catch { Issue.record("wrong error: \(error)") }
    }

    @Test("rejects depth greater than eight")
    func rejectsDepthExceeded() {
        let inner = String(repeating: "[", count: 9) + "1" + String(repeating: "]", count: 9)
        let payload = #"{"operation":"rank","schema":2,"rank":\#(inner)}"#
        do {
            try CloudL2LexicalJSONCheck.check(Data(payload.utf8), allowedTopLevel: allowed)
            Issue.record("expected throw")
        } catch let e as CloudL2ResponseDecoderError {
            if case .depthExceeded = e { return }
            Issue.record("expected depthExceeded, got \(e)")
        } catch { Issue.record("wrong error: \(error)") }
    }

    @Test("rejects illegal number with leading plus")
    func rejectsLeadingPlusNumber() {
        let payload = #"{"operation":"rank","schema":2,"rank":[+1,0,2]}"#
        do {
            try CloudL2LexicalJSONCheck.check(Data(payload.utf8), allowedTopLevel: allowed)
            Issue.record("expected throw")
        } catch let e as CloudL2ResponseDecoderError {
            if case .illegalNumber = e { return }
            Issue.record("expected illegalNumber, got \(e)")
        } catch { Issue.record("wrong error: \(error)") }
    }

    @Test("rejects illegal number with leading zero")
    func rejectsLeadingZeroNumber() {
        let payload = #"{"operation":"rank","schema":2,"rank":[00,1,2]}"#
        do {
            try CloudL2LexicalJSONCheck.check(Data(payload.utf8), allowedTopLevel: allowed)
            Issue.record("expected throw")
        } catch let e as CloudL2ResponseDecoderError {
            if case .illegalNumber = e { return }
            Issue.record("expected illegalNumber, got \(e)")
        } catch { Issue.record("wrong error: \(error)") }
    }

    @Test("rejects unknown field inside corrections array element")
    func rejectsUnknownFieldInCorrection() {
        // eavesdrop 不在 correction 白名单中；词法层必须在 JSONDecoder 前抛 unknownField。
        let payload = Data("""
        {"operation":"rank","schema":2,"rank":[0,1,2],
         "corrections":[{
           "original_keys":"ni-hao",
           "corrected_keys":"ni hao",
           "text":"你好",
           "confidence_bps":9500,
           "eavesdrop":"x"
         }]}
        """.utf8)
        do {
            try CloudL2LexicalJSONCheck.check(payload, allowedTopLevel: allowed)
            Issue.record("expected throw")
        } catch let e as CloudL2ResponseDecoderError {
            if case .unknownField(let key) = e {
                #expect(key == "eavesdrop", "unknown field 应报告 eavesdrop")
                return
            }
            Issue.record("expected unknownField, got \(e)")
        } catch { Issue.record("wrong error: \(error)") }
    }

    @Test("rejects number with dot not followed by digit")
    func rejectsBareDot() {
        let payload = #"{"operation":"rank","schema":2,"rank":[1.,0,2]}"#
        do {
            try CloudL2LexicalJSONCheck.check(Data(payload.utf8), allowedTopLevel: allowed)
            Issue.record("expected throw")
        } catch let e as CloudL2ResponseDecoderError {
            if case .illegalNumber = e { return }
            Issue.record("expected illegalNumber, got \(e)")
        } catch { Issue.record("wrong error: \(error)") }
    }

    @Test("rejects trailing content")
    func rejectsTrailingContent() {
        let payload = #"{"operation":"rank","schema":2} {"junk":1}"#
        do {
            try CloudL2LexicalJSONCheck.check(Data(payload.utf8), allowedTopLevel: allowed)
            Issue.record("expected throw")
        } catch let e as CloudL2ResponseDecoderError {
            if case .trailingContent = e { return }
            Issue.record("expected trailingContent, got \(e)")
        } catch { Issue.record("wrong error: \(error)") }
    }

    @Test("rejects total size over hard limit")
    func rejectsOversizeTotal() {
        let pad = String(repeating: "a", count: CloudL2Limit.maxResponseBytes + 1)
        let payload = "{\"operation\":\"rank\",\"schema\":2,\"junk\":\"\(pad)\"}"
        do {
            try CloudL2LexicalJSONCheck.check(Data(payload.utf8), allowedTopLevel: allowed)
            Issue.record("expected throw")
        } catch let e as CloudL2ResponseDecoderError {
            if case .oversizeTotal = e { return }
            Issue.record("expected oversizeTotal, got \(e)")
        } catch { Issue.record("wrong error: \(error)") }
    }

    @Test("rejects oversize string")
    func rejectsOversizeString() {
        let pad = String(repeating: "x", count: CloudL2Limit.maxJSONStringBytes + 1)
        let payload = "{\"operation\":\"rank\",\"schema\":2,\"frozen_rank\":\"\(pad)\"}"
        do {
            try CloudL2LexicalJSONCheck.check(Data(payload.utf8), allowedTopLevel: allowed)
            Issue.record("expected throw")
        } catch let e as CloudL2ResponseDecoderError {
            if case .oversizeString = e { return }
            Issue.record("expected oversizeString, got \(e)")
        } catch { Issue.record("wrong error: \(error)") }
    }

    @Test("rejects oversize array")
    func rejectsOversizeArray() {
        let items = (0..<(CloudL2Limit.maxJSONArrayItems + 1)).map(String.init).joined(separator: ",")
        let payload = "{\"operation\":\"rank\",\"schema\":2,\"rank\":[\(items)]}"
        do {
            try CloudL2LexicalJSONCheck.check(Data(payload.utf8), allowedTopLevel: allowed)
            Issue.record("expected throw")
        } catch let e as CloudL2ResponseDecoderError {
            if case .oversizeArray = e { return }
            Issue.record("expected oversizeArray, got \(e)")
        } catch { Issue.record("wrong error: \(error)") }
    }

    @Test("rejects unknown nested field in correction")
    func rejectsUnknownNestedField() {
        let payload = """
        {"operation":"rank","schema":2,"rank":[0],
         "corrections":[{"original_keys":"n","corrected_keys":"n","text":"x",
                          "eavesdrop":1,"confidence_bps":9999}]}
        """
        do {
            try CloudL2LexicalJSONCheck.check(Data(payload.utf8), allowedTopLevel: allowed)
            Issue.record("expected throw")
        } catch let e as CloudL2ResponseDecoderError {
            if case .unknownField = e { return }
            Issue.record("expected unknownField, got \(e)")
        } catch { Issue.record("wrong error: \(error)") }
    }
}

@Suite("CloudL2ResponseDecoder")
struct CloudL2ResponseDecoderTests {
    private let registry: CloudL2CandidateTempRegistry
    private let frozen: [UInt64]

    init() throws {
        let ids: [UInt64] = [101, 202, 303]
        self.frozen = ids
        self.registry = try CloudL2CandidateTempRegistry(stableIDs: ids)
    }

    @Test("rank explicit empty is rejected as rankExplictlyEmpty")
    func rankExplictlyEmptyRejected() {
        let payload = Data(#"{"operation":"rank","schema":2,"rank":[],"frozen_rank":[101,202,303]}"#.utf8)
        do {
            _ = try CloudL2ResponseDecoder.decode(payload, registry: registry, schema: 2,
                                                  keyText: "ni-hao", frozenRank: frozen)
            Issue.record("expected throw")
        } catch let e as CloudL2ResponseDecoderError {
            if case .rankExplictlyEmpty = e { return }
            Issue.record("expected rankExplictlyEmpty, got \(e)")
        } catch { Issue.record("wrong error: \(error)") }
    }

    @Test("rank nil uses frozen order")
    func rankNilUsesFrozen() throws {
        let payload = Data(#"{"operation":"rank","schema":2}"#.utf8)
        let r = try CloudL2ResponseDecoder.decode(payload, registry: registry, schema: 2,
                                                  keyText: "ni-hao", frozenRank: frozen)
        #expect(r.rank == [101, 202, 303])
        #expect(r.frozenRank == [101, 202, 303])
        #expect(r.corrections.isEmpty)
    }

    @Test("rank complete permutation maps to stable IDs")
    func rankPermutationMaps() throws {
        let payload = Data(#"{"operation":"rank","schema":2,"rank":[2,0,1]}"#.utf8)
        let r = try CloudL2ResponseDecoder.decode(payload, registry: registry, schema: 2,
                                                  keyText: "ni-hao", frozenRank: frozen)
        #expect(r.rank == [303, 101, 202])
    }

    @Test("rank missing index is rejected")
    func rankIncompleteRejected() {
        let payload = Data(#"{"operation":"rank","schema":2,"rank":[0,1]}"#.utf8)
        do {
            _ = try CloudL2ResponseDecoder.decode(payload, registry: registry, schema: 2,
                                                  keyText: "ni-hao", frozenRank: frozen)
            Issue.record("expected throw")
        } catch let e as CloudL2ResponseDecoderError {
            if case .incompleteRank = e { return }
            Issue.record("expected incompleteRank, got \(e)")
        } catch { Issue.record("wrong error: \(error)") }
    }

    @Test("rank duplicate index is rejected")
    func rankDuplicateIndexRejected() {
        let payload = Data(#"{"operation":"rank","schema":2,"rank":[0,0,1]}"#.utf8)
        do {
            _ = try CloudL2ResponseDecoder.decode(payload, registry: registry, schema: 2,
                                                  keyText: "ni-hao", frozenRank: frozen)
            Issue.record("expected throw")
        } catch let e as CloudL2ResponseDecoderError {
            if case .duplicateRankIndex = e { return }
            Issue.record("expected duplicateRankIndex, got \(e)")
        } catch { Issue.record("wrong error: \(error)") }
    }

    @Test("rank out of range rejected")
    func rankOutOfRangeRejected() {
        let payload = Data(#"{"operation":"rank","schema":2,"rank":[0,1,3]}"#.utf8)
        do {
            _ = try CloudL2ResponseDecoder.decode(payload, registry: registry, schema: 2,
                                                  keyText: "ni-hao", frozenRank: frozen)
            Issue.record("expected throw")
        } catch let e as CloudL2ResponseDecoderError {
            if case .rankIndexOutOfRange = e { return }
            Issue.record("expected rankIndexOutOfRange, got \(e)")
        } catch { Issue.record("wrong error: \(error)") }
    }

    @Test("correction passing local evidence is kept")
    func correctionKept() throws {
        let payload = Data("""
        {"operation":"rank","schema":2,"rank":[0,1,2],
         "corrections":[{
           "original_keys":"ni-hao",
           "corrected_keys":"ni\u{0020}hao",
           "text":"你好",
           "syllables":[{"value":110}],
           "edits":[{"at":2,"from":2,"to":32}],
           "confidence_bps":9500
         }]}
        """.utf8)
        let r = try CloudL2ResponseDecoder.decode(payload, registry: registry, schema: 2,
                                                  keyText: "ni-hao", frozenRank: frozen)
        #expect(r.corrections.count == 1, "合法 correction 必须在词法与本地证据后保留")
        #expect(r.corrections[0].text == "你好")
        #expect(r.corrections[0].confidenceBps == 9500)
        #expect(r.rank == [101, 202, 303], "合法 correction 不得污染 rank")
    }

    @Test("correction with confidence over 10000 dropped")
    func correctionInvalidConfidenceDropped() throws {
        let payload = Data("""
        {"operation":"rank","schema":2,"rank":[0,1,2],
         "corrections":[{
           "original_keys":"ni-hao","corrected_keys":"ni hao","text":"x",
           "confidence_bps":12000
         }]}
        """.utf8)
        let r = try CloudL2ResponseDecoder.decode(payload, registry: registry, schema: 2,
                                                  keyText: "ni-hao", frozenRank: frozen)
        #expect(r.corrections.isEmpty, "本地证据不合格的 correction 单独丢弃，不应污染合法 rank")
        #expect(r.rank == [101, 202, 303])
    }

    @Test("correction with edit at beyond key utf16 dropped")
    func correctionEditOutOfRangeDropped() throws {
        let payload = Data("""
        {"operation":"rank","schema":2,"rank":[0,1,2],
         "corrections":[{
           "original_keys":"ni-hao","corrected_keys":"ni hao","text":"x",
           "edits":[{"at":99,"from":0,"to":0}],
           "confidence_bps":9500
         }]}
        """.utf8)
        let r = try CloudL2ResponseDecoder.decode(payload, registry: registry, schema: 2,
                                                  keyText: "ni-hao", frozenRank: frozen)
        #expect(r.corrections.isEmpty)
    }

    @Test("correction for non-matching original key dropped")
    func correctionLocalEvidenceMissing() throws {
        let payload = Data("""
        {"operation":"rank","schema":2,"rank":[0,1,2],
         "corrections":[{
           "original_keys":"zxcv","corrected_keys":"zxcv","text":"x",
           "confidence_bps":9500
         }]}
        """.utf8)
        let r = try CloudL2ResponseDecoder.decode(payload, registry: registry, schema: 2,
                                                  keyText: "ni-hao", frozenRank: frozen)
        #expect(r.corrections.isEmpty)
    }

    @Test("structural error rejects whole packet")
    func structuralErrorRejectsWhole() {
        let payload = Data(#"{"operation":"rank","schema":2,"rank":[0,1,2],"extra":1}"#.utf8)
        do {
            _ = try CloudL2ResponseDecoder.decode(payload, registry: registry, schema: 2,
                                                  keyText: "ni-hao", frozenRank: frozen)
            Issue.record("expected throw")
        } catch let e as CloudL2ResponseDecoderError {
            if case .unknownField = e { return }
            Issue.record("expected unknownField, got \(e)")
        } catch { Issue.record("wrong error: \(error)") }
    }

    @Test("rank with extra correction bytes rejected when over per-packet correction limit")
    func rankWithOversizeArrayRejected() {
        let items = (0..<(CloudL2Limit.maxJSONArrayItems + 1)).map(String.init).joined(separator: ",")
        let payload = "{\"operation\":\"rank\",\"schema\":2,\"rank\":[\(items)]}"
        do {
            _ = try CloudL2ResponseDecoder.decode(Data(payload.utf8), registry: registry, schema: 2,
                                                  keyText: "ni-hao", frozenRank: frozen)
            Issue.record("expected throw")
        } catch let e as CloudL2ResponseDecoderError {
            if case .oversizeArray = e { return }
            Issue.record("expected oversizeArray, got \(e)")
        } catch { Issue.record("wrong error: \(error)") }
    }
}

@Suite("CloudL2BodyEncoder")
struct CloudL2BodyEncoderTests {
    @Test("encoder emits operation schema key candidates context with snake_case model_identity")
    func encoderFieldNames() throws {
        let key = CloudL2Redaction(original: "k", redacted: "k")
        let cands = (0..<3).map { CloudL2Redaction(original: "c\($0)", redacted: "c\($0)") }
        let ctx = [CloudL2Redaction(original: "ctx", redacted: "ctx")]
        let body = CloudL2RequestBody(operation: "rank", schema: 2, key: "k",
                                      candidates: cands.enumerated().map { i, r in
                                          .init(tempIndex: UInt32(i), text: r.redacted)
                                      },
                                      context: ctx.map(\.redacted),
                                      modelIdentity: L2ModelIdentity(providerRevision: "p",
                                                                     modelRevision: "m",
                                                                     promptRevision: "q"))
        let data = try CloudL2BodyEncoder.encode(body)
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("\"operation\""))
        #expect(text.contains("\"schema\""))
        #expect(text.contains("\"key\""))
        #expect(text.contains("\"candidates\""))
        #expect(text.contains("\"context\""))
        #expect(text.contains("\"model_identity\""))
        #expect(text.contains("\"provider_revision\":\"p\""))
        #expect(text.contains("\"model_revision\":\"m\""))
        #expect(text.contains("\"prompt_revision\":\"q\""))
        #expect(text.contains("\"index\":0"))
        #expect(text.contains("\"index\":2"))
        #expect(!text.contains("stable_id"))
        #expect(!text.contains("lifecycle"))
    }
}

@Suite("CloudL2CandidateTempRegistry")
struct CloudL2CandidateTempRegistryTests {
    @Test("init throws on empty stableIDs")
    func emptyThrows() {
        do {
            _ = try CloudL2CandidateTempRegistry(stableIDs: [])
            Issue.record("expected throw")
        } catch { return }
    }

    @Test("init throws on duplicates")
    func duplicatesThrow() {
        do {
            _ = try CloudL2CandidateTempRegistry(stableIDs: [1, 2, 1])
            Issue.record("expected throw")
        } catch { return }
    }

    @Test("count matches stable IDs count")
    func countMatches() throws {
        let r = try CloudL2CandidateTempRegistry(stableIDs: [10, 20, 30])
        #expect(r.count == 3)
    }

    @Test("isCompletePermutation accepts any complete ordering")
    func completePermutationAccept() throws {
        let r = try CloudL2CandidateTempRegistry(stableIDs: [10, 20, 30])
        #expect(r.isCompletePermutation([0, 1, 2]))
        #expect(r.isCompletePermutation([2, 1, 0]))
        #expect(r.isCompletePermutation([1, 2, 0]))
    }

    @Test("isCompletePermutation rejects incomplete, duplicate, out-of-range")
    func completePermutationReject() throws {
        let r = try CloudL2CandidateTempRegistry(stableIDs: [10, 20, 30])
        #expect(!r.isCompletePermutation([0, 1]))
        #expect(!r.isCompletePermutation([0, 1, 3]))
        #expect(!r.isCompletePermutation([0, 0, 1]))
        #expect(!r.isCompletePermutation([]))
    }
}
