import Foundation

/// 合作 AppKit 宿主显式持有 server。宿主的 NSXPCListener service 必须由安装配置注册，
/// 或把 anonymous endpoint 通过已认证的本机通道交给输入法；不广播/搜索任意服务。
/// production listener 在 delegate 之前由系统验证 caller 的 bundle + Apple team 签名。
public final class LingxiL3HostXPCServer: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    private let listener: NSXPCListener
    private let hostBundleID: String
    private let inputMethodBundleID: String
    private let callerRequirement: String?
    private let capability: any LingxiL3HostCapability
    private let lock = NSLock()
    private var connections: [NSXPCConnection] = []
    private var stopped = false

    @MainActor
    public init(capability: any LingxiL3HostCapability, host: LingxiL3XPCSigningIdentity,
                inputMethod: LingxiL3XPCSigningIdentity, machService: Bool = false) {
        self.capability = capability; hostBundleID = host.bundleID; inputMethodBundleID = inputMethod.bundleID
        callerRequirement = inputMethod.requirement
        listener = machService ? NSXPCListener(machServiceName: host.bundleID + ".LingxiL3Host") : .anonymous()
        super.init()
        listener.setConnectionCodeSigningRequirement(inputMethod.requirement)
        listener.delegate = self
    }
    /// 仅 @testable 可见的同进程 unsigned listener。生产构造器没有可关闭签名校验的开关。
    @MainActor
    init(testing capability: any LingxiL3HostCapability, hostBundleID: String, inputMethodBundleID: String) {
        self.capability = capability; self.hostBundleID = hostBundleID; self.inputMethodBundleID = inputMethodBundleID
        callerRequirement = nil; listener = .anonymous()
        super.init(); listener.delegate = self
    }
    public var endpoint: NSXPCListenerEndpoint { listener.endpoint }
    public func resume() { listener.resume() }
    public func invalidate() {
        let old = lock.withLock { stopped = true; let old = connections; connections.removeAll(); return old }
        listener.invalidate()
        old.forEach {
            // 不等异步 invalidationHandler：先使已排队但尚未执行的 MainActor 请求失效。
            ($0.exportedObject as? HostXPCSession)?.revoke()
            $0.invalidate()
        }
    }
    public func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        lock.lock(); defer { lock.unlock() }
        // 生产禁止同进程同步 facade，避免等待本进程 MainActor；测试只使用 async transport。
        guard !stopped, connections.count < 8,
              callerRequirement == nil || connection.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return false }
        if let callerRequirement { connection.setCodeSigningRequirement(callerRequirement) }
        let session = HostXPCSession(capability: capability, connection: connection,
                                     hostBundleID: hostBundleID, inputMethodBundleID: inputMethodBundleID)
        connection.exportedInterface = NSXPCInterface(with: LingxiL3HostXPCProtocol.self)
        connection.exportedObject = session
        connection.remoteObjectInterface = NSXPCInterface(with: LingxiL3HostXPCCallbackProtocol.self)
        connection.invalidationHandler = { [weak self, weak connection] in
            session.revoke()
            self?.lock.withLock { self?.connections.removeAll { $0 === connection } }
        }
        connection.interruptionHandler = { [weak connection] in session.revoke(); connection?.invalidate() }
        connections.append(connection)
        connection.resume()
        return true
    }
}

private final class HostXPCSession: NSObject, LingxiL3HostXPCProtocol, @unchecked Sendable {
    let capability: any LingxiL3HostCapability
    weak var connection: NSXPCConnection?
    let hostBundleID: String
    let inputMethodBundleID: String
    private let lock = NSLock()
    private var revoked = false
    @MainActor private var binding: LingxiL3XPCBinding?
    @MainActor private var transactions: Set<UInt64> = []
    init(capability: any LingxiL3HostCapability, connection: NSXPCConnection,
         hostBundleID: String, inputMethodBundleID: String) {
        self.capability = capability; self.connection = connection
        self.hostBundleID = hostBundleID; self.inputMethodBundleID = inputMethodBundleID
    }
    func revoke() { lock.withLock { revoked = true } }
    func snapshot(_ request: Data, reply: @escaping @Sendable (Data?) -> Void) { run(.snapshot, request, reply) }
    func exactText(_ request: Data, reply: @escaping @Sendable (Data?) -> Void) { run(.exactText, request, reply) }
    func replaceOneSentence(_ request: Data, reply: @escaping @Sendable (Data?) -> Void) { run(.replaceOneSentence, request, reply) }
    private func run(_ operation: LingxiL3XPCOperation, _ data: Data, _ reply: @escaping @Sendable (Data?) -> Void) {
        guard let r = try? LingxiL3XPCCodec.decodeRequest(data) else { reply(nil); return }
        Task { @MainActor [self] in
            let now = DispatchTime.now().uptimeNanoseconds
            guard !self.lock.withLock({ self.revoked }), self.connection != nil,
                  r.binding.hostBundleID == self.hostBundleID,
                  r.binding.inputMethodBundleID == self.inputMethodBundleID,
                  self.binding == nil || self.binding == r.binding,
                  r.expiresAtUptimeNS > now, r.expiresAtUptimeNS - now <= 2_000_000_000,
                  self.capability.supportsAtomicReplacementAndNativeUndo,
                  let pre = self.capability.snapshot(for: r.range), LingxiL3XPCCodec.valid(pre),
                  r.expectedSnapshot == nil || r.expectedSnapshot == pre,
                  let exact = self.capability.exactText(in: r.range), exact.utf8.count <= 4096,
                  exact.utf16.count == r.range.length else { reply(nil); return }
            // 一连接一 binding、一宿主 capability；更换文档/激活必须重建 server/capability。
            self.binding = r.binding
            var confirmation: LingxiL3AtomicWriteConfirmation?
            if operation == .replaceOneSentence {
                guard let proof = try? LingxiL3RustHostRangeProof.decode(r.rustHostRangeProof),
                      proof.matches(range: r.range, text: exact, snapshot: pre),
                      r.expectedSnapshot != nil, r.transactionID > 0, self.transactions.count < 64,
                      !self.transactions.contains(r.transactionID),
                      !r.replacementText.isEmpty, pre.cursor.selectionEmpty,
                      pre.cursor.utf16Offset >= NSMaxRange(r.range),
                      exact.utf8.elementsEqual(r.expectedText.utf8),
                      LingxiL3XPCCodec.sha256(exact) == r.expectedTextSHA256,
                      r.expectedText.utf16.count == r.replacementText.utf16.count,
                      DispatchTime.now().uptimeNanoseconds < r.expiresAtUptimeNS,
                      !self.lock.withLock({ self.revoked }) else { reply(nil); return }
                // 只接收已认证输入法在 Rust validator 后提交的 compare/replace。
                // range/proof 本身绝不是 authority：宿主在唯一写调用内再次复核全部宿主事实。
                self.transactions.insert(r.transactionID)
                confirmation = self.capability.replaceOneSentence(range: r.range, expectedText: r.expectedText,
                    replacementText: r.replacementText, expectedSnapshot: pre, transactionID: r.transactionID,
                    nativeUndo: { [weak self] in
                        guard let self, !self.lock.withLock({ self.revoked }),
                              let data = try? LingxiL3XPCCodec.encodeValue(LingxiL3XPCUndo(
                                binding: r.binding, transactionID: r.transactionID)),
                              let proxy = self.connection?.remoteObjectProxy as? LingxiL3HostXPCCallbackProtocol else { return }
                        proxy.nativeUndo(data)
                    })
            } else if r.expectedSnapshot != nil && !r.expectedText.isEmpty {
                guard exact.utf8.elementsEqual(r.expectedText.utf8),
                      LingxiL3XPCCodec.sha256(exact) == r.expectedTextSHA256 else { reply(nil); return }
            }
            let response = LingxiL3XPCResponse(binding: r.binding, transactionID: r.transactionID, available: true,
                succeeded: operation != .replaceOneSentence || confirmation != nil,
                snapshot: confirmation?.postWrite ?? pre,
                exactText: confirmation == nil ? exact : r.replacementText, confirmation: confirmation)
            reply(try? LingxiL3XPCCodec.encodeValue(response))
        }
    }
}
