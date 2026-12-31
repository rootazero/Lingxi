/// 本地整句拼音解码；只产出本地候选文本与分数，调度与发布授权仍在宿主。
public protocol AILocalPinyinDecoding: Sendable {
    func decode(_ request: AIL2Request) async throws -> AILocalDecodeResult
}
