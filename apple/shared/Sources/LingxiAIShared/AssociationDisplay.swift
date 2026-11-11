import Foundation

/// `core/crates/ai/src/l2_contract.rs::AssociationAcceptToken` 的 Swift 镜像。
///
/// 接受 owner 必须**原子消费** (request, frame, association) 三元组；克隆不授予另一次接受。
/// `requestId == frameId` 在 Rust 内部保证；Swift 端不二次校验，留给 host bridge 验证。
public struct AssociationAcceptToken: Equatable, Sendable {
    public let requestId: UInt64
    public let frameId: UInt64
    public let associationId: UInt64

    public init(requestId: UInt64, frameId: UInt64, associationId: UInt64) {
        self.requestId = requestId
        self.frameId = frameId
        self.associationId = associationId
    }
}

/// UI 投影：面板上展示的字符 + accept token + 当前 frame generation。
///
/// 三个字段绑定同一展示 token；`frameGeneration` 防止跨帧复用，host 接受时再次校验。
/// 文本只是 display，不构成接受权威。
public struct AssociationDisplay: Equatable, Sendable {
    public let text: String
    public let token: AssociationAcceptToken
    public let frameGeneration: UInt64
    public let anchorDigest: [UInt8]

    public init(text: String, token: AssociationAcceptToken, frameGeneration: UInt64,
                anchorDigest: [UInt8]) {
        precondition(anchorDigest.count == 32, "AssociationDisplay.anchorDigest must be 32 bytes")
        self.text = text
        self.token = token
        self.frameGeneration = frameGeneration
        self.anchorDigest = anchorDigest
    }
}
