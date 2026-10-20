import AIHostBridge
import AppKit
import CryptoKit
import Foundation
import HostSupport
@testable import InputController
import RustHostBridge
import XCTest

@MainActor
private final class DigestCooperatingTextHost: NSObject, NSTextViewDelegate {
    let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 200))
    let manager = UndoManager()

    override init() {
        super.init()
        manager.groupsByEvent = false
        view.delegate = self
        view.allowsUndo = true
        view.string = "前😀飞祥。尾文"
        view.setSelectedRange(NSRange(location: 6, length: 0))
        manager.removeAllActions()
    }
    func undoManager(for view: NSTextView) -> UndoManager? { manager }
    func capability() -> AppKitL3TextViewCapability {
        AppKitL3TextViewCapability(textView: view, documentID: Data(repeating: 1, count: 32),
                                  initialRevision: 4, session: 1, activation: 2)
    }
}

@MainActor
final class L3HostDigestInteropTests: XCTestCase {
    /// 与 core/crates/ffi/tests/l3_host_digest_interop.rs 的 Rust encoder 输出完全相同。
    /// 这是 **Cloud** 自动 L3 排程（`L3AutoProviderMode::Cloud`，wire mode = 2），
    /// nested tag 106 的 provider_scope 是 `cloud-l3-auto-v1:produced-sentence`；
    /// 早期 byok 时期的 mode = 3 golden 已退役，Swift 只镜像 Rust 字节，不改协议。
    /// tag137 中嵌套 tag106 与 tag123；此处不使用 Swift writer 自证互操作。
    private let rustDispatchHex = [
        "010000004c585231890000000800000000000000e8030000000000000200000080000000010000",
        "004c5852316a00000001000000090000007479706f5f6f6e6c790000000d000000f09f9880e9a3",
        "9ee7a5a5e380820000000887643a93fee04e7343284f1c8b58d4161c44a88cdc1d73a1d03d5301",
        "69aa050400000022000000636c6f75642d6c332d6175746f2d76313a70726f64756365642d7365",
        "6e74656e6365000014010000010000004c5852317b000000070000000000000001000000000000",
        "0006000000000000000d000000f09f9880e9a39ee7a5a5e380820000000887643a93fee04e7343",
        "284f1c8b58d4161c44a88cdc1d73a1d03d530169aa050101010101010101010101010101010101",
        "0101010101010101010101010101010600000000000000010000001a0a2824264ff1ed84d57b6c",
        "e6374605bb58a01f19ae5a23d1d806dc6fa1244501010101010101010101010101010101010101",
        "0101010101010101010101010104000000000000006044e9f095e0b5e4d6282d554aa63a8d4954",
        "cade4afec314ad035baf8cccbc529f92e82000d5c13a49a834049ac1bcd157e1911d192c93c170",
        "4d1fa759da7adc0300000000000000"
    ].joined()

    private func hex(_ value: String) throws -> Data {
        let chars = Array(value)
        return Data(try stride(from: 0, to: chars.count, by: 2).map {
            try XCTUnwrap(UInt8(String(chars[$0...$0 + 1]), radix: 16))
        })
    }

    private func dispatch() throws -> (AIL3Request, Data) {
        let identity = AITransportIdentity(session_id: 1, generation: 1, request_id: 8, cohort_id: 1,
            client_token: 3, activation_token: 2, input_epoch: 1, composition_revision: 1, context_revision: 0,
            candidate_revision: 1, publication_revision: 1, anchor_revision: 1, frame_generation: 1,
            transaction_id: 0, apply_nonce: 0)
        let effect = AITransportEffect(kind: 71, identity: identity, arg0: 2, arg1: 1000,
                                       payload: try hex(rustDispatchHex))
        guard case .l3Auto(_, let auto) = try AIWireCodec.decode(effect),
              case .request(let id, let deadline, let mode, let body, let proof) = auto else {
            throw L3HostRangeProofError.tag
        }
        let request = try AIL3WireCodec.decodeProviderRequest(body, requestID: id, deadline: deadline, mode: mode)
        XCTAssertEqual(id, 8); XCTAssertEqual(deadline, 1000); XCTAssertEqual(mode, 2)
        XCTAssertEqual(request.expectedText, "😀飞祥。")
        XCTAssertEqual(request.sentenceLengthScalars, 4)
        return (request, proof)
    }

    private func admission() -> L3AutoAdmission {
        L3AutoAdmission(masterEnabled: true, autoSentenceEnabled: true, independentConsent: true,
            providerScopeMatches: true, safeTarget: true, exactTextAllowed: true,
            configRevision: 1, privacyRevision: 2, capabilityRevision: 3)
    }

    func testRustTag137AndTag123VerifyThenAtomicReceiptAndNativeUndoUseWireBindings() throws {
        let (request, proof) = try dispatch()
        let host = DigestCooperatingTextHost(), capability = host.capability()
        let verified = try XCTUnwrap(L3HostRangeProofVerifier.verify(rustProof: proof, request: request, host: capability))
        XCTAssertTrue(verified.atomicReady)
        XCTAssertEqual(verified.bytes, proof, "原样回显 Rust proof，不能由宿主重新铸发")
        let decoded = try L3HostRangeProofCodec.decode(proof)
        let pre = try XCTUnwrap(capability.snapshot(for: decoded.range))
        XCTAssertEqual(decoded.document, pre.document)
        XCTAssertEqual(decoded.cursor, pre.cursor)
        XCTAssertEqual(pre.document.prefixDigest, Data(SHA256.hash(data: Data("前".utf8))))
        XCTAssertEqual(pre.document.suffixDigest, Data(SHA256.hash(data: Data("尾文".utf8))))
        XCTAssertEqual(pre.cursor.surroundingDigest, Data(SHA256.hash(data: Data(host.view.string.utf8))))
        XCTAssertNotEqual(decoded.expectedDigest, Data(SHA256.hash(data: Data(request.expectedText.utf8))))

        let atomic = AtomicReplaceRequest(sourceSentenceID: decoded.sourceSentenceID, transactionID: 8,
            correctionGeneration: 1, range: decoded.range, expectedText: decoded.expectedText,
            expectedDigest: decoded.expectedDigest, replacementText: "😀飞翔。", preWrite: L3HostSnapshot(pre),
            configRevision: 1, privacyRevision: 2, capabilityRevision: decoded.capabilityRevision)
        let adapter = L3AtomicHostAdapter(admission: { self.admission() })
        let client = LingxiL3HostCapabilityAdapter(capability)
        XCTAssertEqual(adapter.probeAtomicReplaceExactUTF16Range(atomic, client: client), .exactUTF16NativeUndo(revision: 3))
        var undone: [UInt64] = []
        let receipt = adapter.atomicReplaceExactUTF16Range(atomic, client: client) { undone.append($0) }
        XCTAssertTrue(receipt.hostSucceeded)
        XCTAssertEqual(receipt.oldDigest, try hex("0887643a93fee04e7343284f1c8b58d4161c44a88cdc1d73a1d03d530169aa05"))
        XCTAssertEqual(receipt.newDigest, try hex("c7a7610797075d9af07b530a43cb470bb1bcb5b208e8b68a9ae7984e79ca4022"))
        XCTAssertEqual(host.view.string, "前😀飞翔。尾文")
        XCTAssertEqual(undone, [])
        host.manager.undo()
        XCTAssertEqual(host.view.string, "前😀飞祥。尾文")
        XCTAssertEqual(undone, [8])
    }

    func testSHA256InPlaceOfFrozenBindingIsRejectedEvenWhenRequestAndProofAgree() throws {
        let (request, proof) = try dispatch()
        let host = DigestCooperatingTextHost(), capability = host.capability()
        let oldBinding = Data(request.expectedUTF8Digest)
        let sha = Data(SHA256.hash(data: Data(request.expectedText.utf8)))
        var wrongProof = proof
        let digestRange = try XCTUnwrap(wrongProof.range(of: oldBinding))
        wrongProof.replaceSubrange(digestRange, with: sha)
        let wrongRequest = AIL3Request(requestID: request.requestID, deadline: request.deadline, mode: request.mode,
            schemaVersion: request.schemaVersion, correctionKind: request.correctionKind,
            expectedText: request.expectedText, expectedUTF8Digest: Array(sha),
            sentenceLengthScalars: request.sentenceLengthScalars, providerScope: request.providerScope)
        XCTAssertNil(L3HostRangeProofVerifier.verify(rustProof: wrongProof, request: wrongRequest, host: capability))
        XCTAssertNil(L3HostRangeProofVerifier.verify(rustProof: wrongProof, request: request, host: capability))
        let decoded = try L3HostRangeProofCodec.decode(wrongProof)
        let pre = try XCTUnwrap(capability.snapshot(for: decoded.range))
        let atomic = AtomicReplaceRequest(sourceSentenceID: 7, transactionID: 8, correctionGeneration: 1,
            range: decoded.range, expectedText: request.expectedText, expectedDigest: sha,
            replacementText: "😀飞翔。", preWrite: L3HostSnapshot(pre),
            configRevision: 1, privacyRevision: 2, capabilityRevision: 3)
        let adapter = L3AtomicHostAdapter(admission: { self.admission() })
        XCTAssertFalse(adapter.atomicReplaceExactUTF16Range(atomic, client: LingxiL3HostCapabilityAdapter(capability)) {
            _ in XCTFail("被拒绝的请求不应产生 undo")
        }.hostSucceeded)
        XCTAssertEqual(host.view.string, "前😀飞祥。尾文")
        XCTAssertFalse(host.manager.canUndo)
    }

    func testEmptyOrOverByteCapTextCannotAuthorizeAtomicWrite() throws {
        let host = DigestCooperatingTextHost(), capability = host.capability()
        let pre = try XCTUnwrap(capability.snapshot(for: NSRange(location: 1, length: 5)))
        let adapter = L3AtomicHostAdapter(admission: { self.admission() })
        for text in ["", String(repeating: "a", count: 4097)] {
            let request = AtomicReplaceRequest(sourceSentenceID: 7, transactionID: 8, correctionGeneration: 1,
                range: NSRange(location: 1, length: text.utf16.count), expectedText: text,
                expectedDigest: L3WireBindingDigestV1.digestUTF8(text) ?? Data(repeating: 1, count: 32),
                replacementText: text, preWrite: L3HostSnapshot(pre),
                configRevision: 1, privacyRevision: 2, capabilityRevision: 3)
            XCTAssertFalse(adapter.atomicReplaceExactUTF16Range(request,
                client: LingxiL3HostCapabilityAdapter(capability)) { _ in XCTFail() }.hostSucceeded)
        }
        XCTAssertEqual(host.view.string, "前😀飞祥。尾文")
        XCTAssertFalse(host.manager.canUndo)
    }

    func testStaleHostAnchorsAndMalformedProofFailClosed() throws {
        let (request, proof) = try dispatch()
        let host = DigestCooperatingTextHost(), capability = host.capability()
        host.view.setSelectedRange(NSRange(location: 5, length: 0))
        XCTAssertNil(L3HostRangeProofVerifier.verify(rustProof: proof, request: request, host: capability))
        host.view.setSelectedRange(NSRange(location: 6, length: 0))
        for malformed in [Data(proof.dropLast()), proof + Data([0]), Data()] {
            XCTAssertNil(L3HostRangeProofVerifier.verify(rustProof: malformed, request: request, host: capability))
        }
        XCTAssertEqual(host.view.string, "前😀飞祥。尾文")
        XCTAssertFalse(host.manager.canUndo)
    }
}
