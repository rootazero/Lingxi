import AppKit
@testable import HostSupport
import XCTest

@MainActor
final class L3HostXPCFailureTests: XCTestCase {
    private let range = NSRange(location: 1, length: 5)
    private let binding = LingxiL3XPCBinding(inputMethodBundleID: "test.input", hostBundleID: "test.host",
                                            clientBinding: UUID())

    func testUnknownHostAndMissingServiceStayUnavailable() throws {
        let config = try configuration()
        XCTAssertNil(config.serviceName(for: "unknown.host"))
        XCTAssertNil(LingxiL3HostXPCClient(hostBundleID: "unknown.host", configuration: config))
        let client = try XCTUnwrap(LingxiL3HostXPCClient(hostBundleID: binding.hostBundleID, configuration: config))
        defer { client.invalidate() }
        XCTAssertFalse(client.supportsAtomicReplacementAndNativeUndo)
        XCTAssertNil(client.snapshot(for: range))
        XCTAssertNil(client.exactText(in: range))
        XCTAssertFalse(client.supportsAtomicReplacementAndNativeUndo)
    }

    func testWrongSignedIdentityRejectsAnonymousPeer() async throws {
        let host = XPCTestHost()
        let server = LingxiL3HostXPCServer(testing: host.capability(), hostBundleID: binding.hostBundleID,
                                          inputMethodBundleID: binding.inputMethodBundleID)
        server.resume()
        defer { server.invalidate() }
        let wrong = try XCTUnwrap(LingxiL3XPCSigningIdentity(bundleID: "wrong.signed.host", teamID: "ABCDEFGHIJ"))
        let transport = LingxiL3HostXPCTransport(testing: server.endpoint, requiring: wrong)
        defer { transport.invalidate() }
        let result = await exchange(transport)
        XCTAssertNil(result)
        XCTAssertFalse(transport.isAvailable)
        XCTAssertEqual(host.view.string, "前😀飞祥。尾文")
        XCTAssertFalse(host.undo.canUndo)
    }

    func testTimeoutRevokesAndClientCannotReadOrWriteAfterwards() async throws {
        let peer = UnresponsiveXPCPeer()
        peer.listener.resume()
        defer { peer.listener.invalidate() }
        let transport = LingxiL3HostXPCTransport(testing: peer.listener.endpoint)
        defer { transport.invalidate() }
        let client = try XCTUnwrap(LingxiL3HostXPCClient(testing: transport, hostBundleID: binding.hostBundleID,
                                                       configuration: configuration()))
        XCTAssertFalse(client.supportsAtomicReplacementAndNativeUndo)
        let result = await exchange(transport)
        XCTAssertNil(result)
        XCTAssertFalse(transport.isAvailable)
        XCTAssertFalse(client.supportsAtomicReplacementAndNativeUndo)
        XCTAssertNil(client.snapshot(for: range))
        XCTAssertNil(client.exactText(in: range))
        XCTAssertNil(client.replaceOneSentence(range: range, expectedText: "😀飞祥。", replacementText: "😀飞翔。",
            expectedSnapshot: L3HostXPCProofTests.snapshot(), transactionID: 11, nativeUndo: { XCTFail() }))
    }

    func testServiceDeathRevokesEstablishedTransportAndFacade() async throws {
        let host = XPCTestHost()
        let server = LingxiL3HostXPCServer(testing: host.capability(), hostBundleID: binding.hostBundleID,
                                          inputMethodBundleID: binding.inputMethodBundleID)
        server.resume()
        defer { server.invalidate() }
        let transport = LingxiL3HostXPCTransport(testing: server.endpoint)
        defer { transport.invalidate() }
        let client = try XCTUnwrap(LingxiL3HostXPCClient(testing: transport, hostBundleID: binding.hostBundleID,
                                                       configuration: configuration()))
        let connected = await exchange(transport)
        XCTAssertNotNil(connected)
        let revoked = expectation(description: "service death revokes facade")
        client.onRevoke = { revoked.fulfill() }
        server.invalidate()
        await fulfillment(of: [revoked], timeout: 2)
        XCTAssertFalse(transport.isAvailable)
        XCTAssertFalse(client.supportsAtomicReplacementAndNativeUndo)
        XCTAssertNil(client.snapshot(for: range))
        XCTAssertNil(client.exactText(in: range))
        XCTAssertEqual(host.view.string, "前😀飞祥。尾文")
        XCTAssertFalse(host.undo.canUndo)
    }

    func testMissingOrMalformedRustProofCannotWrite() async throws {
        for proof in [Data(), Data(repeating: 1, count: 32)] {
            let host = XPCTestHost()
            let server = LingxiL3HostXPCServer(testing: host.capability(), hostBundleID: binding.hostBundleID,
                                              inputMethodBundleID: binding.inputMethodBundleID)
            server.resume()
            let transport = LingxiL3HostXPCTransport(testing: server.endpoint)
            let pre = try XCTUnwrap(host.capability().snapshot(for: range))
            let request = LingxiL3XPCRequest(binding: binding, range: range, expectedSnapshot: pre,
                expectedText: "😀飞祥。", expectedTextSHA256: LingxiL3XPCCodec.sha256("😀飞祥。"),
                replacementText: "😀飞翔。", transactionID: 11,
                expiresAtUptimeNS: DispatchTime.now().uptimeNanoseconds + 1_000_000_000, rustHostRangeProof: proof)
            let result = await exchange(transport, operation: .replaceOneSentence, request: request)
            XCTAssertNil(result)
            XCTAssertEqual(host.view.string, "前😀飞祥。尾文")
            XCTAssertFalse(host.undo.canUndo)
            transport.invalidate(); server.invalidate()
        }
    }

    func testSameTextReplacementCannotCreateCorrectionOrUndoGroup() async throws {
        let host = XPCTestHost()
        let server = LingxiL3HostXPCServer(testing: host.capability(), hostBundleID: binding.hostBundleID,
                                          inputMethodBundleID: binding.inputMethodBundleID)
        server.resume()
        defer { server.invalidate() }
        let transport = LingxiL3HostXPCTransport(testing: server.endpoint)
        defer { transport.invalidate() }
        let pre = try XCTUnwrap(host.capability().snapshot(for: range))
        let request = LingxiL3XPCRequest(
            binding: binding, range: range, expectedSnapshot: pre,
            expectedText: "😀飞祥。", expectedTextSHA256: LingxiL3XPCCodec.sha256("😀飞祥。"),
            replacementText: "😀飞祥。", transactionID: 12,
            expiresAtUptimeNS: DispatchTime.now().uptimeNanoseconds + 1_000_000_000,
            rustHostRangeProof: try L3HostXPCProofTests.proof())
        let result = await exchange(transport, operation: .replaceOneSentence, request: request)
        XCTAssertFalse(result?.succeeded ?? false)
        XCTAssertEqual(host.view.string, "前😀飞祥。尾文")
        XCTAssertFalse(host.undo.canUndo)
    }

    func testPreflightReadbackMismatchCursorAndDocumentRevisionNeverWrite() async throws {
        for mode in 0..<3 {
            let host = XPCTestHost()
            let capability = host.capability()
            let server = LingxiL3HostXPCServer(testing: capability, hostBundleID: binding.hostBundleID,
                                              inputMethodBundleID: binding.inputMethodBundleID)
            server.resume()
            let transport = LingxiL3HostXPCTransport(testing: server.endpoint)
            let pre = try XCTUnwrap(capability.snapshot(for: range))
            let expectedText = mode == 0 ? "😀飞翔。" : "😀飞祥。"
            let request = LingxiL3XPCRequest(
                binding: binding, range: range, expectedSnapshot: pre,
                expectedText: expectedText, expectedTextSHA256: LingxiL3XPCCodec.sha256(expectedText),
                replacementText: "😀飞翔。", transactionID: 13,
                expiresAtUptimeNS: DispatchTime.now().uptimeNanoseconds + 1_000_000_000,
                rustHostRangeProof: try L3HostXPCProofTests.proof())
            switch mode {
            case 0: break
            case 1:
                host.view.setSelectedRange(NSRange(location: 5, length: 0))
            default:
                host.view.didChangeText()
            }
            let result = await exchange(transport, operation: .replaceOneSentence, request: request)
            XCTAssertFalse(result?.succeeded ?? false)
            XCTAssertEqual(host.view.string, "前😀飞祥。尾文")
            XCTAssertFalse(host.undo.canUndo)
            transport.invalidate()
            server.invalidate()
        }
    }

    private func configuration() throws -> LingxiL3HostXPCConfiguration {
        let input = try XCTUnwrap(LingxiL3XPCSigningIdentity(bundleID: binding.inputMethodBundleID, teamID: "ABCDEFGHIJ"))
        let host = try XCTUnwrap(LingxiL3XPCSigningIdentity(bundleID: binding.hostBundleID, teamID: "ABCDEFGHIJ"))
        return try XCTUnwrap(LingxiL3HostXPCConfiguration(inputMethod: input, hosts: [host]))
    }
    private func exchange(_ transport: LingxiL3HostXPCTransport, operation: LingxiL3XPCOperation = .snapshot,
                          request: LingxiL3XPCRequest? = nil) async -> LingxiL3XPCResponse? {
        let request = request ?? .init(binding: binding, range: range, expectedSnapshot: nil,
            expectedText: "", expectedTextSHA256: LingxiL3XPCCodec.sha256(""), replacementText: "", transactionID: 0,
            expiresAtUptimeNS: DispatchTime.now().uptimeNanoseconds + 1_000_000_000)
        guard let data = try? LingxiL3XPCCodec.encode(request) else { return nil }
        return await withCheckedContinuation { continuation in
            transport.send(operation, data: data) { data in
                continuation.resume(returning: data.flatMap { try? LingxiL3XPCCodec.decodeResponse($0) })
            }
        }
    }
}

/// 故意不回复，只测试只读 snapshot 的 timeout；不执行/模拟远端写。
private final class UnresponsiveXPCPeer: NSObject, NSXPCListenerDelegate, LingxiL3HostXPCProtocol {
    let listener = NSXPCListener.anonymous()
    override init() { super.init(); listener.delegate = self }
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: LingxiL3HostXPCProtocol.self)
        connection.exportedObject = self
        connection.resume()
        return true
    }
    func snapshot(_ request: Data, reply: @escaping @Sendable (Data?) -> Void) {}
    func exactText(_ request: Data, reply: @escaping @Sendable (Data?) -> Void) {}
    func replaceOneSentence(_ request: Data, reply: @escaping @Sendable (Data?) -> Void) {}
}
