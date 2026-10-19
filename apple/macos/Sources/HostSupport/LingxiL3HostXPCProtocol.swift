import Foundation
import CryptoKit

/// 只在本机 XPC 传输有界句子与宿主事实；不传 provider body、凭据或全文历史。
@objc public protocol LingxiL3HostXPCProtocol {
    func snapshot(_ request: Data, reply: @escaping @Sendable (Data?) -> Void)
    func exactText(_ request: Data, reply: @escaping @Sendable (Data?) -> Void)
    func replaceOneSentence(_ request: Data, reply: @escaping @Sendable (Data?) -> Void)
}
@objc public protocol LingxiL3HostXPCCallbackProtocol {
    func nativeUndo(_ event: Data)
}
public enum LingxiL3XPCOperation: Sendable { case snapshot, exactText, replaceOneSentence }

/// clientBinding 只绑定同一连接的客户上下文，不是签名、文档身份或 proof。
public struct LingxiL3XPCBinding: Codable, Equatable, Sendable {
    public let inputMethodBundleID: String
    public let hostBundleID: String
    public let clientBinding: UUID
    public init(inputMethodBundleID: String, hostBundleID: String, clientBinding: UUID) {
        self.inputMethodBundleID = inputMethodBundleID; self.hostBundleID = hostBundleID
        self.clientBinding = clientBinding
    }
}
public struct LingxiL3XPCRequest: Codable, Sendable {
    public var binding: LingxiL3XPCBinding
    public let range: NSRange
    /// 首次 snapshot 没有预期事实；该请求不能写。此后每次读写都携带完整 session/activation/anchors。
    public let expectedSnapshot: LingxiL3HostSnapshot?
    public let expectedText: String
    /// 本机传输完整性 SHA256，不是 Rust frozen wire fingerprint，不授予 ledger 权限。
    public let expectedTextSHA256: Data
    public let replacementText: String
    public let transactionID: UInt64
    /// Rust 铸发、输入法校验并回显的 tag 123；只在本机传输，写操作必须与宿主事实匹配。
    public let rustHostRangeProof: Data
    public var expiresAtUptimeNS: UInt64
    public init(binding: LingxiL3XPCBinding, range: NSRange, expectedSnapshot: LingxiL3HostSnapshot?,
                expectedText: String, expectedTextSHA256: Data, replacementText: String,
                transactionID: UInt64, expiresAtUptimeNS: UInt64, rustHostRangeProof: Data = Data()) {
        self.binding = binding; self.range = range; self.expectedSnapshot = expectedSnapshot
        self.expectedText = expectedText; self.expectedTextSHA256 = expectedTextSHA256
        self.replacementText = replacementText; self.transactionID = transactionID
        self.rustHostRangeProof = rustHostRangeProof
        self.expiresAtUptimeNS = expiresAtUptimeNS
    }
}
public struct LingxiL3XPCResponse: Codable, Sendable {
    public let binding: LingxiL3XPCBinding
    public let transactionID: UInt64
    public let available: Bool
    public let succeeded: Bool
    public let snapshot: LingxiL3HostSnapshot?
    public let exactText: String?
    public let confirmation: LingxiL3AtomicWriteConfirmation?
}
public struct LingxiL3XPCUndo: Codable, Sendable {
    public let binding: LingxiL3XPCBinding
    public let transactionID: UInt64
}
public enum LingxiL3XPCCodec {
    public static let maximumBytes = 32768
    public static let maximumTextBytes = 4096
    public enum Failure: Error { case malformed, capacity }
    public static func encode(_ request: LingxiL3XPCRequest) throws -> Data {
        try validate(request); return try encodeValue(request)
    }
    public static func decodeRequest(_ data: Data) throws -> LingxiL3XPCRequest {
        let r: LingxiL3XPCRequest = try decodeValue(data); try validate(r); return r
    }
    public static func decodeResponse(_ data: Data) throws -> LingxiL3XPCResponse {
        let r: LingxiL3XPCResponse = try decodeValue(data)
        guard valid(r.binding), r.exactText.map({ $0.utf8.count <= maximumTextBytes }) ?? true,
              r.snapshot.map(valid) ?? true,
              r.confirmation.map({ valid($0.postWrite) && valid($0.newRange) }) ?? true
        else { throw Failure.malformed }
        return r
    }
    public static func decodeUndo(_ data: Data) throws -> LingxiL3XPCUndo {
        let r: LingxiL3XPCUndo = try decodeValue(data)
        guard valid(r.binding), r.transactionID > 0 else { throw Failure.malformed }
        return r
    }
    static func encodeValue<T: Encodable>(_ value: T) throws -> Data {
        let encoder = PropertyListEncoder(); encoder.outputFormat = .binary
        let data = try encoder.encode(value)
        guard data.count <= maximumBytes else { throw Failure.capacity }; return data
    }
    private static func decodeValue<T: Decodable>(_ data: Data) throws -> T {
        guard !data.isEmpty, data.count <= maximumBytes else { throw Failure.capacity }
        return try PropertyListDecoder().decode(T.self, from: data)
    }
    static func sha256(_ text: String) -> Data { Data(SHA256.hash(data: Data(text.utf8))) }
    static func valid(_ range: NSRange) -> Bool {
        range.location >= 0 && range.location != NSNotFound && range.length > 0
            && range.length <= maximumTextBytes && range.location <= Int.max - range.length
    }
    static func valid(_ binding: LingxiL3XPCBinding) -> Bool {
        LingxiL3XPCSigningIdentity.validBundleID(binding.inputMethodBundleID)
            && LingxiL3XPCSigningIdentity.validBundleID(binding.hostBundleID)
    }
    static func valid(_ s: LingxiL3HostSnapshot) -> Bool {
        s.session > 0 && s.activation > 0 && s.document.revision < UInt64.max
            && s.cursor.documentID == s.document.documentID
            && s.cursor.utf16Offset >= 0 && s.cursor.utf16Offset != NSNotFound
            && [s.document.documentID, s.document.prefixDigest, s.document.suffixDigest,
                s.cursor.surroundingDigest].allSatisfy { $0.count == 32 && $0.contains { $0 != 0 } }
    }
    private static func validate(_ r: LingxiL3XPCRequest) throws {
        guard valid(r.binding), valid(r.range), r.rustHostRangeProof.count <= 8192,
              r.expectedText.utf8.count <= maximumTextBytes,
              r.replacementText.utf8.count <= maximumTextBytes,
              r.expectedTextSHA256.count == 32,
              r.expectedTextSHA256 == sha256(r.expectedText),
              r.expectedSnapshot.map(valid) ?? true else { throw Failure.malformed }
    }
}

/// 只生成固定格式的 Apple 签名 requirement；不接受任意字符串 requirement、ad-hoc 或空 team。
public struct LingxiL3XPCSigningIdentity: Equatable, Sendable {
    public let bundleID: String
    public let teamID: String
    public init?(bundleID: String, teamID: String) {
        guard Self.validBundleID(bundleID), teamID.utf8.count == 10,
              teamID.utf8.allSatisfy({ (65...90).contains($0) || (48...57).contains($0) }) else { return nil }
        self.bundleID = bundleID; self.teamID = teamID
    }
    public var requirement: String {
        "anchor apple generic and identifier \"\(bundleID)\" and certificate leaf[subject.OU] = \"\(teamID)\""
    }
    static func validBundleID(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 255 && value.contains(".")
            && value.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0)
                || (48...57).contains($0) || $0 == 45 || $0 == 46 }
    }
}

/// 从输入法签名包 Info.plist 读取，不能从 IMK client、UserDefaults、网络响应取 service name。
/// 安装方需显式提供本机输入法与宿主签名 team，配置缺失/重复/无效全部 fail-closed。
public struct LingxiL3HostXPCConfiguration: Sendable {
    public let inputMethod: LingxiL3XPCSigningIdentity
    public let hosts: [String: LingxiL3XPCSigningIdentity]
    public init?(inputMethod: LingxiL3XPCSigningIdentity, hosts: [LingxiL3XPCSigningIdentity]) {
        guard !hosts.isEmpty, hosts.count <= 16, Set(hosts.map(\.bundleID)).count == hosts.count else { return nil }
        self.inputMethod = inputMethod
        self.hosts = Dictionary(uniqueKeysWithValues: hosts.map { ($0.bundleID, $0) })
    }
    public func serviceName(for bundleID: String) -> String? {
        guard hosts[bundleID] != nil else { return nil }; return bundleID + ".LingxiL3Host"
    }
    public static func installed(in info: [String: Any]) -> Self? {
        guard let bundle = info["CFBundleIdentifier"] as? String,
              let team = info["LingxiL3InputMethodTeamID"] as? String,
              let input = LingxiL3XPCSigningIdentity(bundleID: bundle, teamID: team),
              let rows = info["LingxiL3CooperatingHosts"] as? [[String: String]], rows.count <= 16 else { return nil }
        var hosts: [LingxiL3XPCSigningIdentity] = []
        for row in rows {
            guard let bundle = row["bundleID"], let team = row["teamID"],
                  let identity = LingxiL3XPCSigningIdentity(bundleID: bundle, teamID: team) else { return nil }
            hosts.append(identity)
        }
        return Self(inputMethod: input, hosts: hosts)
    }
}
