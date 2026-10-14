import AIHostBridge
import AIProvider
import XCTest

final class ContinuationDiagnosticsTests: XCTestCase {
    private let stamp = AIRequestStamp(handle_epoch: 1, identity: AIIdentity(
        session_id: 1, generation: 2, request_id: 3, cohort_id: 1, client_token: 3,
        activation_token: 4, input_epoch: 2, composition_revision: 1, context_revision: 1,
        candidate_revision: 1, publication_revision: 1, anchor_revision: 1, frame_generation: 1,
        transaction_id: 0, apply_nonce: 0))
    private let criteria = DiagnosticCriteria(anchor: "已提交", maxCharacters: 4, topicAny: ["天气"])

    private func result(status: AIProviderStatus, code: UInt64, output: AIProviderOutput = .none) -> AIProviderResult {
        AIProviderResult(stamp: stamp, status: status, kind: .continuation, error_code: code, output: output)
    }

    func testIndependentLabelsAndFallbackCodes() async throws {
        let empty = diagnosticLabels(result: result(status: .success, code: 0, output: .continuation(" ")),
                                      observation: BackendObservation(availability: true, returnedReply: " ", threw: false), criteria: criteria)
        XCTAssertEqual(empty, [.empty, .topicMismatch])
        XCTAssertEqual(diagnosticLabels(result: result(status: .success, code: 0, output: .continuation("已提交天气很长")),
                                        observation: BackendObservation(availability: true, returnedReply: "已提交天气很长", threw: false), criteria: criteria),
                       [.anchorRepeat, .invalidOrOverlong])
        XCTAssertTrue(diagnosticLabels(result: result(status: .success, code: 0, output: .continuation("晴朗")),
                                       observation: BackendObservation(availability: true, returnedReply: "晴朗", threw: false), criteria: criteria).contains(.topicMismatch))
        XCTAssertEqual(diagnosticLabels(result: result(status: .failure, code: AIErrorCode.providerFailure.rawValue),
                                        observation: BackendObservation(availability: true, returnedReply: " \n", threw: false), criteria: criteria), [.parseRejected, .empty, .topicMismatch])
        XCTAssertEqual(diagnosticLabels(result: result(status: .failure, code: AIErrorCode.providerFailure.rawValue),
                                        observation: BackendObservation(availability: true, returnedReply: nil, threw: true), criteria: criteria), [.backendFailure])
        XCTAssertEqual(diagnosticLabels(result: result(status: .failure, code: AIErrorCode.localUnavailable.rawValue), observation: .init(availability: false, returnedReply: nil, threw: false), criteria: criteria), [.unavailable])
        XCTAssertEqual(diagnosticLabels(result: result(status: .failure, code: AIErrorCode.localBusy.rawValue), observation: .init(availability: true, returnedReply: nil, threw: false), criteria: criteria), [.busy])
        XCTAssertEqual(diagnosticLabels(result: result(status: .cancelled, code: AIErrorCode.cancelled.rawValue), observation: .init(availability: true, returnedReply: nil, threw: false), criteria: criteria), [.cancelled])
        XCTAssertEqual(diagnosticLabels(result: result(status: .failure, code: AIErrorCode.timeout.rawValue), observation: .init(availability: true, returnedReply: nil, threw: false), criteria: criteria), [.timeout])
    }

    func testSharedVectorsAndIndependentContactLabels() throws {
        let cases = try QualityCases.load()
        for vector in cases.criteria_vectors {
            let item = try XCTUnwrap(cases.cases.first { $0.id == vector.case })
            let output = result(status: .success, code: 0, output: .continuation(vector.text))
            let labels = diagnosticLabels(result: output, observation: .init(availability: true, returnedReply: vector.text, threw: false),
                criteria: .init(anchor: item.expected_top1, maxCharacters: item.continuation.max_chars, topicAny: item.continuation.topic_any))
            XCTAssertEqual(labels.isEmpty, vector.passes, vector.text)
            XCTAssertEqual(labels.isEmpty, ContinuationQuality.passes(vector.text, case: item), vector.text)
            XCTAssertEqual(ContinuationQuality.classify(output, case: item), labels.isEmpty ? .pass : .fail)
        }
        let text = "已提交a@b.com 123-456-789"
        XCTAssertEqual(diagnosticLabels(result: result(status: .success, code: 0, output: .continuation(text)),
            observation: .init(availability: true, returnedReply: text, threw: false), criteria: criteria),
            [.anchorRepeat, .invalidOrOverlong, .topicMismatch])
        XCTAssertEqual(diagnosticLabels(result: result(status: .failure, code: AIErrorCode.providerFailure.rawValue),
            observation: .init(availability: nil, returnedReply: nil, threw: false), criteria: criteria), [.notProvided])
        XCTAssertEqual(diagnosticLabels(result: result(status: .failure, code: AIErrorCode.providerFailure.rawValue),
            observation: .init(availability: true, returnedReply: String(repeating: "长", count: 1400), threw: false), criteria: criteria), [.parseRejected, .invalidOrOverlong, .topicMismatch])
    }

    func testRealProviderSeparatesRawBlankFromBackendThrow() async throws {
        let item = try XCTUnwrap(QualityCases.load().cases.first)
        for reply in [ScriptedBackend.Reply.text(" \n"), .failure, .unavailable] {
            let observer = BackendObservationActor()
            let provider = AppleFoundationModelsProvider(
                backend: ObservedFoundationModelBackend(backend: ScriptedBackend(reply: reply), observation: observer),
                slot: LocalModelSlot())
            let output = await provider.continueText(ContinuationQuality.request(item, index: 0))
            let observed = await observer.snapshot()
            let labels = diagnosticLabels(result: output, observation: observed, criteria: criteria)
            XCTAssertEqual(ContinuationQuality.classify(output, case: item), .fallback)
            switch reply {
            case .text:
                XCTAssertEqual(observed.returnedReply, " \n")
                XCTAssertFalse(observed.threw)
                XCTAssertEqual(output.error_code, AIErrorCode.providerFailure.rawValue)
                XCTAssertEqual(labels, [.parseRejected, .empty, .topicMismatch])
            case .failure:
                XCTAssertNil(observed.returnedReply)
                XCTAssertTrue(observed.threw)
                XCTAssertEqual(output.error_code, AIErrorCode.providerFailure.rawValue)
                XCTAssertEqual(labels, [.backendFailure])
            case .unavailable:
                XCTAssertEqual(observed.availability, false)
                XCTAssertFalse(observed.threw)
                XCTAssertEqual(output.error_code, AIErrorCode.localUnavailable.rawValue)
                XCTAssertEqual(labels, [.unavailable])
            }
        }
    }

    func testObservationActorDoesNotRetainInputOrErrorText() async {
        let observer = BackendObservationActor()
        await observer.recordAvailability(true)
        await observer.recordReply("天气")
        let value = await observer.snapshot()
        XCTAssertEqual(value, BackendObservation(availability: true, returnedReply: "天气", threw: false))
    }
}
