import Foundation

/// XPC I/O 与 reply 在后台队列；不泵主线程 run loop、不执行目标应用的任意 undo。
/// timeout/中断后此连接永久不可用，不自动重连或重放未知结果的写请求。
public final class LingxiL3HostXPCTransport: NSObject, LingxiL3HostXPCCallbackProtocol, @unchecked Sendable {
    private let connection: NSXPCConnection
    private let lock = NSLock()
    private var live = true
    private let queue = DispatchQueue(label: "org.lingxi.l3-host-xpc", qos: .userInitiated)
    @MainActor public var onNativeUndo: (@MainActor @Sendable (Data) -> Void)?
    @MainActor public var onRevoke: (@MainActor @Sendable () -> Void)?
    /// 仅表示连接尚未撤销，不表示签名握手/宿主能力已证实；业务只能使用 facade 的 supports。
    public var isAvailable: Bool { lock.withLock { live } }

    /// 生产服务名只从签名 allowlist 派生；不能接受 IMK client 传入任意 endpoint/service。
    public init?(hostBundleID: String, configuration: LingxiL3HostXPCConfiguration) {
        guard let service = configuration.serviceName(for: hostBundleID),
              let host = configuration.hosts[hostBundleID] else { return nil }
        connection = NSXPCConnection(machServiceName: service)
        super.init()
        connection.setCodeSigningRequirement(host.requirement)
        configure()
    }
    /// unsigned anonymous endpoint 仅供 @testable 异步测试；生产只能用显式 allowlist 的 mach service。
    init(testing endpoint: NSXPCListenerEndpoint, requiring identity: LingxiL3XPCSigningIdentity? = nil) {
        connection = NSXPCConnection(listenerEndpoint: endpoint)
        super.init()
        if let identity { connection.setCodeSigningRequirement(identity.requirement) }
        configure()
    }
    private func configure() {
        connection.remoteObjectInterface = NSXPCInterface(with: LingxiL3HostXPCProtocol.self)
        connection.exportedInterface = NSXPCInterface(with: LingxiL3HostXPCCallbackProtocol.self)
        // 弱转发器避免 connection → exportedObject → connection 保持整个能力存活。
        connection.exportedObject = XPCUndoForwarder(self)
        connection.interruptionHandler = { [weak self] in self?.invalidate() }
        connection.invalidationHandler = { [weak self] in self?.invalidate() }
        connection.resume()
    }
    deinit { connection.invalidate() }
    public func invalidate() {
        let changed = lock.withLock { let old = live; live = false; return old }
        guard changed else { return }
        connection.invalidate()
        Task { @MainActor [weak self] in self?.onRevoke?() }
    }
    public func nativeUndo(_ event: Data) {
        guard isAvailable, (try? LingxiL3XPCCodec.decodeUndo(event)) != nil else { return }
        Task { @MainActor [weak self] in
            guard let self, self.isAvailable else { return }; self.onNativeUndo?(event)
        }
    }
    public func send(_ operation: LingxiL3XPCOperation, data: Data,
                     reply: @escaping @Sendable (Data?) -> Void) {
        guard isAvailable, let request = try? LingxiL3XPCCodec.decodeRequest(data) else { reply(nil); return }
        let pending = XPCPendingReply(reply)
        queue.async { [weak self] in
            guard let self, self.isAvailable else { pending.finish(nil); return }
            guard let proxy = self.connection.remoteObjectProxyWithErrorHandler({ [weak self] _ in
                self?.invalidate(); pending.finish(nil)
            }) as? LingxiL3HostXPCProtocol else { self.invalidate(); pending.finish(nil); return }
            let answer: @Sendable (Data?) -> Void = { [weak self] data in
                guard let self, self.isAvailable else { pending.finish(nil); return }
                guard let data, let response = try? LingxiL3XPCCodec.decodeResponse(data),
                      Self.valid(response, for: operation, request: request) else {
                    self.invalidate(); pending.finish(nil); return
                }
                pending.finish(data)
            }
            switch operation {
            case .snapshot: proxy.snapshot(data, reply: answer)
            case .exactText: proxy.exactText(data, reply: answer)
            case .replaceOneSentence: proxy.replaceOneSentence(data, reply: answer)
            }
        }
        queue.asyncAfter(deadline: .now() + .milliseconds(250)) { [weak self] in
            pending.finish(nil, beforeReply: { self?.invalidate() })
        }
    }
    private static func valid(_ response: LingxiL3XPCResponse, for operation: LingxiL3XPCOperation,
                              request: LingxiL3XPCRequest) -> Bool {
        guard response.available, response.succeeded, response.binding == request.binding,
              response.transactionID == request.transactionID,
              let snapshot = response.snapshot, let text = response.exactText else { return false }
        if operation != .replaceOneSentence {
            return response.confirmation == nil && text.utf16.count == request.range.length
                && (request.expectedSnapshot == nil || snapshot == request.expectedSnapshot)
                && (request.expectedText.isEmpty || text.utf8.elementsEqual(request.expectedText.utf8))
        }
        guard let pre = request.expectedSnapshot, let confirmation = response.confirmation,
              confirmation.postWrite == snapshot,
              confirmation.newRange == NSRange(location: request.range.location, length: request.replacementText.utf16.count),
              text.utf8.elementsEqual(request.replacementText.utf8),
              snapshot.session == pre.session, snapshot.activation == pre.activation,
              snapshot.document.documentID == pre.document.documentID,
              snapshot.document.revision > pre.document.revision,
              snapshot.document.prefixDigest == pre.document.prefixDigest,
              snapshot.document.suffixDigest == pre.document.suffixDigest,
              snapshot.cursor.selectionEmpty, pre.cursor.utf16Offset >= NSMaxRange(request.range),
              pre.cursor.utf16Offset - request.range.length <= Int.max - request.replacementText.utf16.count
        else { return false }
        return snapshot.cursor.utf16Offset == pre.cursor.utf16Offset - request.range.length + request.replacementText.utf16.count
    }
    /// 只用于同步 L3 capability（预测回调阶段，绝不在 Track A 按键同步段调用）。
    /// 同进程 listener 必须使用 send 的异步接口；不可从其 MainActor 等待自身 MainActor。
    public func exchange(_ operation: LingxiL3XPCOperation, request: LingxiL3XPCRequest) -> LingxiL3XPCResponse? {
        guard let data = try? LingxiL3XPCCodec.encode(request) else { return nil }
        let result = XPCSyncResult()
        send(operation, data: data) { result.set($0) }
        guard result.semaphore.wait(timeout: .now() + .milliseconds(300)) == .success else {
            invalidate(); return nil
        }
        guard isAvailable, let data = result.value(), let response = try? LingxiL3XPCCodec.decodeResponse(data),
              response.binding == request.binding, response.transactionID == request.transactionID else { return nil }
        return response
    }
}
private final class XPCUndoForwarder: NSObject, LingxiL3HostXPCCallbackProtocol, @unchecked Sendable {
    weak var transport: LingxiL3HostXPCTransport?
    init(_ transport: LingxiL3HostXPCTransport) { self.transport = transport }
    func nativeUndo(_ event: Data) { transport?.nativeUndo(event) }
}
private final class XPCPendingReply: @unchecked Sendable {
    private let lock = NSLock()
    private var reply: (@Sendable (Data?) -> Void)?
    init(_ reply: @escaping @Sendable (Data?) -> Void) { self.reply = reply }
    @discardableResult func finish(_ data: Data?, beforeReply: () -> Void = {}) -> Bool {
        let action = lock.withLock { let action = reply; reply = nil; return action }
        guard let action else { return false }
        // timeout 必须先撤销连接，再发布 nil；不让等待方观察到 nil 但 capability 仍 live。
        beforeReply(); action(data); return true
    }
}
private final class XPCSyncResult: @unchecked Sendable {
    let semaphore = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var data: Data?
    func set(_ data: Data?) { lock.withLock { self.data = data }; semaphore.signal() }
    func value() -> Data? { lock.withLock { data } }
}

/// HostSupport 的同步 capability seam，disabled until explicit resolver：未接入 InputController。
/// 只有显式 allowlist 配置且签名服务完成真实回读后才有能力；无服务/失配/超时/断连为 false/nil。
/// 不能在 Track A、目标正在等待 IMK 返回时或同进程 MainActor 上调用同步 facade。
/// session/activation 是宿主事实，绝不由本地 token/hash/revision 伪造。
/// 写已执行但响应丢失属于未知结果：撤销、不重试；不承诺可回滚已执行的远端写。
@MainActor
public final class LingxiL3HostXPCClient: LingxiL3HostCapability {
    public let binding: LingxiL3XPCBinding
    private let transport: LingxiL3HostXPCTransport
    private var undo: [UInt64: @MainActor () -> Void] = [:]
    private var verifiedProof: Data?
    private var authenticatedReadback = false
    public var onRevoke: (@MainActor () -> Void)?
    public convenience init?(hostBundleID: String, configuration: LingxiL3HostXPCConfiguration) {
        guard let transport = LingxiL3HostXPCTransport(hostBundleID: hostBundleID, configuration: configuration) else { return nil }
        self.init(transport: transport, hostBundleID: hostBundleID, configuration: configuration)
    }
    /// 仅测试可注入 unsigned transport；仍须显式 allowlist，生产没有 endpoint/resolver 后门。
    convenience init?(testing transport: LingxiL3HostXPCTransport, hostBundleID: String,
                      configuration: LingxiL3HostXPCConfiguration) {
        guard configuration.serviceName(for: hostBundleID) != nil else { return nil }
        self.init(transport: transport, hostBundleID: hostBundleID, configuration: configuration)
    }
    private init(transport: LingxiL3HostXPCTransport, hostBundleID: String,
                 configuration: LingxiL3HostXPCConfiguration) {
        self.transport = transport
        binding = .init(inputMethodBundleID: configuration.inputMethod.bundleID,
                        hostBundleID: hostBundleID, clientBinding: UUID())
        transport.onNativeUndo = { [weak self] data in
            guard let self, let event = try? LingxiL3XPCCodec.decodeUndo(data), event.binding == self.binding,
                  let action = self.undo.removeValue(forKey: event.transactionID) else { return }
            action()
        }
        transport.onRevoke = { [weak self] in
            self?.undo.removeAll(); self?.verifiedProof = nil; self?.authenticatedReadback = false
            self?.onRevoke?()
        }
    }
    public var supportsAtomicReplacementAndNativeUndo: Bool { authenticatedReadback && transport.isAvailable }
    public func invalidate() {
        transport.invalidate(); undo.removeAll(); verifiedProof = nil; authenticatedReadback = false
    }
    /// 只能接收 Rust validator 铸发的 proof；不得从 provider absolute range 构造。
    public func retainVerifiedRustProof(_ data: Data) -> Bool {
        guard let proof = try? LingxiL3RustHostRangeProof.decode(data),
              let snapshot = snapshot(for: proof.range),
              let text = exactText(in: proof.range), proof.matches(range: proof.range, text: text, snapshot: snapshot)
        else { verifiedProof = nil; return false }
        verifiedProof = data; return true
    }
    public func snapshot(for range: NSRange) -> LingxiL3HostSnapshot? {
        guard let result = transport.exchange(.snapshot, request: request(range: range)), result.available,
              let snapshot = result.snapshot else { authenticatedReadback = false; return nil }
        authenticatedReadback = true
        return snapshot
    }
    public func exactText(in range: NSRange) -> String? {
        transport.exchange(.exactText, request: request(range: range))?.exactText
    }
    public func replaceOneSentence(range: NSRange, expectedText: String, replacementText: String,
        expectedSnapshot: LingxiL3HostSnapshot, transactionID: UInt64,
        nativeUndo: @escaping @MainActor () -> Void) -> LingxiL3AtomicWriteConfirmation? {
        guard supportsAtomicReplacementAndNativeUndo, let verifiedProof,
              let proof = try? LingxiL3RustHostRangeProof.decode(verifiedProof),
              proof.matches(range: range, text: expectedText, snapshot: expectedSnapshot),
              transactionID > 0, undo[transactionID] == nil, undo.count < 64 else { return nil }
        undo[transactionID] = nativeUndo
        let response = transport.exchange(.replaceOneSentence, request: request(range: range,
            expectedSnapshot: expectedSnapshot, expectedText: expectedText,
            replacementText: replacementText, transactionID: transactionID, rustProof: verifiedProof))
        self.verifiedProof = nil
        guard response?.succeeded == true, let confirmation = response?.confirmation else {
            undo.removeValue(forKey: transactionID); return nil
        }
        return confirmation
    }
    private func request(range: NSRange, expectedSnapshot: LingxiL3HostSnapshot? = nil,
                         expectedText: String = "", replacementText: String = "", transactionID: UInt64 = 0,
                         rustProof: Data = Data()) -> LingxiL3XPCRequest {
        .init(binding: binding, range: range, expectedSnapshot: expectedSnapshot,
              expectedText: expectedText, expectedTextSHA256: LingxiL3XPCCodec.sha256(expectedText),
              replacementText: replacementText, transactionID: transactionID,
              expiresAtUptimeNS: DispatchTime.now().uptimeNanoseconds + 100_000_000,
              rustHostRangeProof: rustProof)
    }
}
