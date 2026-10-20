import AppKit
import CryptoKit
@testable import HostSupport
import XCTest

@MainActor
final class XPCTestHost: NSObject, NSTextViewDelegate {
    let view = NSTextView()
    let undo = UndoManager()
    var refuses = false
    override init() {
        super.init()
        undo.groupsByEvent = false
        view.delegate = self
        view.allowsUndo = true
        view.string = "前😀飞祥。尾文"
        view.setSelectedRange(NSRange(location: 6, length: 0))
        undo.removeAllActions()
    }
    func undoManager(for view: NSTextView) -> UndoManager? { undo }
    func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange,
                  replacementString: String?) -> Bool { !refuses }
    func capability() -> AppKitL3TextViewCapability {
        .init(textView: view, documentID: Data(repeating: 1, count: 32),
              initialRevision: 4, session: 1, activation: 2)
    }
}

@MainActor
final class L3HostXPCTests: XCTestCase {
    let range = NSRange(location: 1, length: 5)
    let binding = LingxiL3XPCBinding(inputMethodBundleID: "test.input", hostBundleID: "test.host",
                                    clientBinding: UUID())

    func testCodecRejectsOversizeAndInvalidRangeBeforeHostAccess() throws {
        XCTAssertThrowsError(try LingxiL3XPCCodec.decodeRequest(Data(repeating: 0, count: 32769)))
        let r = request(range: NSRange(location: Int.max, length: 2))
        XCTAssertThrowsError(try LingxiL3XPCCodec.encode(r))
        XCTAssertThrowsError(try LingxiL3XPCCodec.encode(request(text: String(repeating: "字", count: 4097))))
    }

    func testSigningConfigurationRequiresExplicitBundleAndTeamAndNoDefaultResolver() throws {
        XCTAssertNil(LingxiL3XPCSigningIdentity(bundleID: "test.host", teamID: ""))
        XCTAssertNil(LingxiL3XPCSigningIdentity(bundleID: "test.host\" or true", teamID: "ABCDEFGHIJ"))
        let identity = try XCTUnwrap(LingxiL3XPCSigningIdentity(bundleID: "test.host", teamID: "ABCDEFGHIJ"))
        XCTAssertTrue(identity.requirement.contains("anchor apple generic"))
        XCTAssertTrue(identity.requirement.contains("ABCDEFGHIJ"))
        XCTAssertNil(LingxiL3HostXPCConfiguration.installed(in: [:]))
        XCTAssertNil(LingxiL3HostXPCConfiguration.installed(in: ["LingxiL3CooperatingHosts": []]))
    }

    // 删除服务器的 bundle/session/snapshot 比对或提前写入都会使这些真实 XPC/AppKit 测试失败。
    func testAnonymousListenerSnapshotExactReplaceAndNativeUndoCallback() async throws {
        let host = XPCTestHost()
        let server = LingxiL3HostXPCServer(testing: host.capability(), hostBundleID: binding.hostBundleID,
                                          inputMethodBundleID: binding.inputMethodBundleID)
        server.resume()
        defer { server.invalidate() }
        let transport = LingxiL3HostXPCTransport(testing: server.endpoint)
        defer { transport.invalidate() }
        let initialValue = await exchange(transport, .snapshot, request())
        let initial = try XCTUnwrap(initialValue)
        let pre = try XCTUnwrap(initial.snapshot)
        XCTAssertEqual(pre.document.revision, 4)
        XCTAssertEqual(initial.exactText, "😀飞祥。")
        XCTAssertEqual(pre.session, 1)
        XCTAssertTrue(initial.available)
        let read = await exchange(transport, .exactText, request(snapshot: pre, text: "😀飞祥。"))
        XCTAssertEqual(read?.exactText, "😀飞祥。")
        let undone = expectation(description: "native undo crosses XPC")
        transport.onNativeUndo = { data in
            let event = try? LingxiL3XPCCodec.decodeUndo(data)
            XCTAssertEqual(event?.transactionID, 11)
            XCTAssertEqual(event?.binding, self.binding)
            undone.fulfill()
        }
        let replaced = await exchange(transport, .replaceOneSentence,
                                      request(snapshot: pre, text: "😀飞祥。", replacement: "😀飞翔。", transaction: 11))
        XCTAssertTrue(try XCTUnwrap(replaced).succeeded)
        XCTAssertEqual(replaced?.confirmation?.newRange, range)
        XCTAssertEqual(host.view.string, "前😀飞翔。尾文")
        XCTAssertGreaterThan(try XCTUnwrap(replaced?.confirmation?.postWrite.document.revision), 4)
        host.undo.undo()
        await fulfillment(of: [undone], timeout: 2)
        XCTAssertEqual(host.view.string, "前😀飞祥。尾文")
    }

    func testWrongBundleStaleSnapshotAndHostRefusalNeverWrite() async throws {
        for mode in 0..<4 {
            let host = XPCTestHost()
            let capability = host.capability()
            let server = LingxiL3HostXPCServer(testing: capability, hostBundleID: binding.hostBundleID,
                                              inputMethodBundleID: binding.inputMethodBundleID)
            server.resume()
            let transport = LingxiL3HostXPCTransport(testing: server.endpoint)
            let pre = try XCTUnwrap(capability.snapshot(for: range))
            var r = request(snapshot: pre, text: "😀飞祥。", replacement: "😀飞翔。", transaction: 11)
            switch mode {
            case 0: r.binding = .init(inputMethodBundleID: "evil.input", hostBundleID: "test.host", clientBinding: UUID())
            case 1: host.view.didChangeText()
            case 2: host.refuses = true
            default: r.expiresAtUptimeNS = 1
            }
            let result = await exchange(transport, .replaceOneSentence, r)
            XCTAssertFalse(result?.succeeded ?? false)
            XCTAssertEqual(host.view.string, "前😀飞祥。尾文")
            XCTAssertFalse(host.undo.canUndo)
            transport.invalidate()
            server.invalidate()
        }
    }

    func testDisconnectRevokesTransportAndReplayDoesNotWriteTwice() async throws {
        let host = XPCTestHost()
        let server = LingxiL3HostXPCServer(testing: host.capability(), hostBundleID: binding.hostBundleID,
                                          inputMethodBundleID: binding.inputMethodBundleID)
        server.resume()
        let transport = LingxiL3HostXPCTransport(testing: server.endpoint)
        let pre = try XCTUnwrap(host.capability().snapshot(for: range))
        let r = request(snapshot: pre, text: "😀飞祥。", replacement: "😀飞翔。", transaction: 11)
        let first = await exchange(transport, .replaceOneSentence, r)
        XCTAssertTrue(first?.succeeded ?? false)
        let second = await exchange(transport, .replaceOneSentence, r)
        XCTAssertFalse(second?.succeeded ?? false)
        transport.invalidate()
        let disconnected = await exchange(transport, .snapshot, request())
        XCTAssertNil(disconnected)
        server.invalidate()
        XCTAssertEqual(host.view.string, "前😀飞翔。尾文")
    }

    private func request(range: NSRange? = nil, snapshot: LingxiL3HostSnapshot? = nil,
                         text: String = "", replacement: String = "", transaction: UInt64 = 0) -> LingxiL3XPCRequest {
        LingxiL3XPCRequest(binding: binding, range: range ?? self.range, expectedSnapshot: snapshot,
            expectedText: text, expectedTextSHA256: Data(SHA256.hash(data: Data(text.utf8))),
            replacementText: replacement, transactionID: transaction,
            expiresAtUptimeNS: DispatchTime.now().uptimeNanoseconds + 1_000_000_000,
            rustHostRangeProof: transaction == 0 ? Data() : try! L3HostXPCProofTests.proof())
    }
    private func exchange(_ transport: LingxiL3HostXPCTransport, _ operation: LingxiL3XPCOperation,
                          _ request: LingxiL3XPCRequest) async -> LingxiL3XPCResponse? {
        guard let data = try? LingxiL3XPCCodec.encode(request) else { return nil }
        return await withCheckedContinuation { continuation in
            transport.send(operation, data: data) { data in
                continuation.resume(returning: data.flatMap { try? LingxiL3XPCCodec.decodeResponse($0) })
            }
        }
    }
}
