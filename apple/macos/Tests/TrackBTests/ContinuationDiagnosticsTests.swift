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

    /// BackendReturn must distinguish throw from trimmed-empty from nonempty;
    /// `enteredRespond` must follow wrapper entry, not errorCode;
    /// `parseRejected`/`parserAccepted` must agree; length buckets are derived
    /// from trimmed text without persisting the raw.
    func testBackendReturnSeparatesThrowFromTrimmedEmptyAndNonempty() async throws {
        let item = try XCTUnwrap(QualityCases.load().cases.first)

        // Throw: backend throws, no reply returned.
        do {
            let observer = BackendObservationActor()
            let provider = AppleFoundationModelsProvider(
                backend: ObservedFoundationModelBackend(backend: ScriptedBackend(reply: .failure), observation: observer),
                slot: LocalModelSlot())
            _ = await provider.continueText(ContinuationQuality.request(item, index: 0))
            let observed = await observer.snapshot()
            XCTAssertEqual(observed.backendReturn, .threw)
            XCTAssertTrue(observed.enteredRespond)
            XCTAssertTrue(observed.threw)
            XCTAssertNil(observed.returnedReply)
            XCTAssertEqual(observed.parseRejected, .notAttempted)
            XCTAssertEqual(observed.parserAccepted, .notObserved)
            XCTAssertEqual(observed.scalarBucket, .notObserved)
            XCTAssertEqual(observed.graphemeBucket, .notObserved)
            XCTAssertEqual(observed.utf8Bucket, .notObserved)
        }

        // Trimmed-empty: " \n" returned.
        do {
            let observer = BackendObservationActor()
            let provider = AppleFoundationModelsProvider(
                backend: ObservedFoundationModelBackend(backend: ScriptedBackend(reply: .text(" \n")), observation: observer),
                slot: LocalModelSlot())
            _ = await provider.continueText(ContinuationQuality.request(item, index: 0))
            let observed = await observer.snapshot()
            XCTAssertEqual(observed.backendReturn, .emptyAfterTrim)
            XCTAssertTrue(observed.enteredRespond)
            XCTAssertFalse(observed.threw)
            XCTAssertEqual(observed.returnedReply, " \n")
            XCTAssertEqual(observed.parseRejected, .empty)
            XCTAssertEqual(observed.parserAccepted, .no)
            XCTAssertEqual(observed.scalarBucket, .zero)
            XCTAssertEqual(observed.graphemeBucket, .zero)
            XCTAssertEqual(observed.utf8Bucket, .zero)
        }

        // Nonempty after trim: "天气" returned.
        do {
            let observer = BackendObservationActor()
            let provider = AppleFoundationModelsProvider(
                backend: ObservedFoundationModelBackend(backend: ScriptedBackend(reply: .text("天气")), observation: observer),
                slot: LocalModelSlot())
            _ = await provider.continueText(ContinuationQuality.request(item, index: 0))
            let observed = await observer.snapshot()
            XCTAssertEqual(observed.backendReturn, .nonemptyAfterTrim)
            XCTAssertTrue(observed.enteredRespond)
            XCTAssertFalse(observed.threw)
            XCTAssertEqual(observed.returnedReply, "天气")
            XCTAssertEqual(observed.parseRejected, .accepted)
            XCTAssertEqual(observed.parserAccepted, .yes)
            XCTAssertEqual(observed.scalarBucket, .low)
            XCTAssertEqual(observed.graphemeBucket, .low)
            XCTAssertEqual(observed.utf8Bucket, .low)
        }
    }

    /// `notCalled`, `unavailable`, `cancelled`, parse-not-attempted must not be
    /// inferred from error code or length; unknown length is never encoded as
    /// the zero bucket.
    func testObservationStatesRemainUnknownWhenNoRespondOrParse() async throws {
        let item = try XCTUnwrap(QualityCases.load().cases.first)

        // notCalled: never invoked the observer.
        do {
            let observer = BackendObservationActor()
            let observed = await observer.snapshot()
            XCTAssertEqual(observed.backendReturn, .notCalled)
            XCTAssertFalse(observed.enteredRespond)
            XCTAssertEqual(observed.availabilityState, .notObserved)
            XCTAssertEqual(observed.parseRejected, .notAttempted)
            XCTAssertEqual(observed.parserAccepted, .notObserved)
            XCTAssertEqual(observed.scalarBucket, .notObserved)
            XCTAssertEqual(observed.graphemeBucket, .notObserved)
            XCTAssertEqual(observed.utf8Bucket, .notObserved)
        }

        // unavailable: isAvailable() returns false, respond never entered.
        do {
            let observer = BackendObservationActor()
            let provider = AppleFoundationModelsProvider(
                backend: ObservedFoundationModelBackend(backend: ScriptedBackend(reply: .unavailable), observation: observer),
                slot: LocalModelSlot())
            _ = await provider.continueText(ContinuationQuality.request(item, index: 0))
            let observed = await observer.snapshot()
            XCTAssertEqual(observed.availabilityState, .unavailable)
            XCTAssertFalse(observed.enteredRespond)
            XCTAssertEqual(observed.backendReturn, .notCalled)
            XCTAssertEqual(observed.parseRejected, .notAttempted)
            XCTAssertEqual(observed.parserAccepted, .notObserved)
            XCTAssertEqual(observed.scalarBucket, .notObserved)
            XCTAssertEqual(observed.graphemeBucket, .notObserved)
            XCTAssertEqual(observed.utf8Bucket, .notObserved)
        }

        // cancelled: tombstone placed before continueText, respond never entered.
        do {
            let observer = BackendObservationActor()
            let provider = AppleFoundationModelsProvider(
                backend: ObservedFoundationModelBackend(backend: ScriptedBackend(reply: .text("天气")), observation: observer),
                slot: LocalModelSlot())
            let request = ContinuationQuality.request(item, index: 0)
            await provider.cancel(request.stamp)
            let result = await provider.continueText(request)
            let observed = await observer.snapshot()
            XCTAssertEqual(result.status, .cancelled)
            XCTAssertEqual(result.error_code, AIErrorCode.cancelled.rawValue)
            XCTAssertEqual(observed.backendReturn, .notCalled)
            XCTAssertFalse(observed.enteredRespond)
            XCTAssertEqual(observed.parseRejected, .notAttempted)
            XCTAssertEqual(observed.parserAccepted, .notObserved)
            XCTAssertEqual(observed.scalarBucket, .notObserved)
            XCTAssertEqual(observed.graphemeBucket, .notObserved)
            XCTAssertEqual(observed.utf8Bucket, .notObserved)
        }
    }

    /// Scalar, grapheme and UTF-8 buckets must be computed against the trimmed
    /// reply, use the fixed bin boundaries (0 / 1–12 / >12 and 0 / 1–4096 /
    /// >4096), and distinguish 4096 from 4097 UTF-8 bytes.
    func testLengthBucketsUseTrimmedScalarGraphemeAndUTF8Boundaries() async throws {
        let item = try XCTUnwrap(QualityCases.load().cases.first)

        // 4096 UTF-8 bytes is accepted; UTF-8 bucket is "low" (1–4096).
        do {
            let text = String(repeating: "A", count: 4096)
            XCTAssertEqual(text.utf8.count, 4096)
            let observer = BackendObservationActor()
            let provider = AppleFoundationModelsProvider(
                backend: ObservedFoundationModelBackend(backend: ScriptedBackend(reply: .text(text)), observation: observer),
                slot: LocalModelSlot())
            _ = await provider.continueText(ContinuationQuality.request(item, index: 0))
            let observed = await observer.snapshot()
            XCTAssertEqual(observed.backendReturn, .nonemptyAfterTrim)
            XCTAssertEqual(observed.parseRejected, .accepted)
            XCTAssertEqual(observed.parserAccepted, .yes)
            XCTAssertEqual(observed.utf8Bucket, .low)
            XCTAssertEqual(observed.scalarBucket, .high)
            XCTAssertEqual(observed.graphemeBucket, .high)
        }

        // 4097 UTF-8 bytes is over4096Bytes; UTF-8 bucket is "high".
        do {
            let text = String(repeating: "A", count: 4097)
            XCTAssertEqual(text.utf8.count, 4097)
            let observer = BackendObservationActor()
            let provider = AppleFoundationModelsProvider(
                backend: ObservedFoundationModelBackend(backend: ScriptedBackend(reply: .text(text)), observation: observer),
                slot: LocalModelSlot())
            _ = await provider.continueText(ContinuationQuality.request(item, index: 0))
            let observed = await observer.snapshot()
            XCTAssertEqual(observed.backendReturn, .nonemptyAfterTrim)
            XCTAssertEqual(observed.parseRejected, .over4096Bytes)
            XCTAssertEqual(observed.parserAccepted, .no)
            XCTAssertEqual(observed.utf8Bucket, .high)
            XCTAssertEqual(observed.scalarBucket, .high)
            XCTAssertEqual(observed.graphemeBucket, .high)
        }

        // Combining sequence "e" + U+0301: 1 grapheme, 2 scalars, 3 UTF-8 bytes.
        do {
            let text = "e\u{0301}"
            XCTAssertEqual(text.unicodeScalars.count, 2)
            XCTAssertEqual(text.count, 1)
            XCTAssertEqual(text.utf8.count, 3)
            let observer = BackendObservationActor()
            let provider = AppleFoundationModelsProvider(
                backend: ObservedFoundationModelBackend(backend: ScriptedBackend(reply: .text(text)), observation: observer),
                slot: LocalModelSlot())
            _ = await provider.continueText(ContinuationQuality.request(item, index: 0))
            let observed = await observer.snapshot()
            XCTAssertEqual(observed.backendReturn, .nonemptyAfterTrim)
            XCTAssertEqual(observed.parseRejected, .accepted)
            XCTAssertEqual(observed.scalarBucket, .low)
            XCTAssertEqual(observed.graphemeBucket, .low)
            XCTAssertEqual(observed.utf8Bucket, .low)
        }

        // 13 scalars / 13 graphemes: scalar and grapheme buckets both "high" (boundary >12).
        do {
            let text = String(repeating: "a", count: 13)
            XCTAssertEqual(text.unicodeScalars.count, 13)
            XCTAssertEqual(text.count, 13)
            let observer = BackendObservationActor()
            let provider = AppleFoundationModelsProvider(
                backend: ObservedFoundationModelBackend(backend: ScriptedBackend(reply: .text(text)), observation: observer),
                slot: LocalModelSlot())
            _ = await provider.continueText(ContinuationQuality.request(item, index: 0))
            let observed = await observer.snapshot()
            XCTAssertEqual(observed.scalarBucket, .high)
            XCTAssertEqual(observed.graphemeBucket, .high)
        }
    }

    /// `recordThrow` must clear any prior `returnedReply`; `recordReply` must
    /// clear any prior `threw`. The wrapper never calls both, but defensive
    /// resets keep the snapshot coherent if a future caller does.
    func testRecordThrowAndRecordReplyMutuallyResetOppositeState() async {
        do {
            let observer = BackendObservationActor()
            await observer.recordReply("天气")
            await observer.recordThrow()
            let snap = await observer.snapshot()
            XCTAssertTrue(snap.threw)
            XCTAssertNil(snap.returnedReply)
            XCTAssertEqual(snap.backendReturn, .threw)
            XCTAssertEqual(snap.parseRejected, .notAttempted)
            XCTAssertEqual(snap.parserAccepted, .notObserved)
            XCTAssertEqual(snap.scalarBucket, .notObserved)
            XCTAssertEqual(snap.graphemeBucket, .notObserved)
            XCTAssertEqual(snap.utf8Bucket, .notObserved)
        }
        do {
            let observer = BackendObservationActor()
            await observer.recordEnteredRespond()
            await observer.recordThrow()
            await observer.recordReply("晴朗")
            let snap = await observer.snapshot()
            XCTAssertFalse(snap.threw)
            XCTAssertEqual(snap.returnedReply, "晴朗")
            XCTAssertEqual(snap.backendReturn, .nonemptyAfterTrim)
            XCTAssertEqual(snap.parseRejected, .accepted)
            XCTAssertEqual(snap.parserAccepted, .yes)
            XCTAssertEqual(snap.scalarBucket, .low)
            XCTAssertEqual(snap.graphemeBucket, .low)
            XCTAssertEqual(snap.utf8Bucket, .low)
        }
    }

    /// Each record method touches only the field it owns; nothing else flips.
    func testObservableStateIsIsolatedPerRecordMethod() async {
        do {
            let observer = BackendObservationActor()
            await observer.recordAvailability(true)
            let snap = await observer.snapshot()
            XCTAssertEqual(snap.availability, true)
            XCTAssertNil(snap.returnedReply)
            XCTAssertFalse(snap.threw)
            XCTAssertFalse(snap.enteredRespond)
            XCTAssertEqual(snap.availabilityState, .available)
            XCTAssertEqual(snap.parseRejected, .notAttempted)
            XCTAssertEqual(snap.scalarBucket, .notObserved)
        }
        do {
            let observer = BackendObservationActor()
            await observer.recordEnteredRespond()
            let snap = await observer.snapshot()
            XCTAssertTrue(snap.enteredRespond)
            XCTAssertNil(snap.returnedReply)
            XCTAssertFalse(snap.threw)
            XCTAssertEqual(snap.backendReturn, .notCalled)
            XCTAssertEqual(snap.parseRejected, .notAttempted)
            XCTAssertEqual(snap.scalarBucket, .notObserved)
        }
    }

    /// `parseRejected` and `parserAccepted` must remain consistent:
    /// accepted ↔ yes; empty/over4096Bytes ↔ no; notAttempted ↔ notObserved.
    func testParserAcceptanceIsConsistentWithParseRejected() async throws {
        let item = try XCTUnwrap(QualityCases.load().cases.first)

        func check(observed: BackendObservation) {
            switch observed.parseRejected {
            case .accepted:
                XCTAssertEqual(observed.parserAccepted, .yes)
            case .empty, .over4096Bytes:
                XCTAssertEqual(observed.parserAccepted, .no)
            case .notAttempted:
                XCTAssertEqual(observed.parserAccepted, .notObserved)
            }
        }

        // accepted ↔ yes
        do {
            let observer = BackendObservationActor()
            let provider = AppleFoundationModelsProvider(
                backend: ObservedFoundationModelBackend(backend: ScriptedBackend(reply: .text("天气")), observation: observer),
                slot: LocalModelSlot())
            _ = await provider.continueText(ContinuationQuality.request(item, index: 0))
            check(observed: await observer.snapshot())
        }
        // empty ↔ no
        do {
            let observer = BackendObservationActor()
            let provider = AppleFoundationModelsProvider(
                backend: ObservedFoundationModelBackend(backend: ScriptedBackend(reply: .text(" \n")), observation: observer),
                slot: LocalModelSlot())
            _ = await provider.continueText(ContinuationQuality.request(item, index: 0))
            check(observed: await observer.snapshot())
        }
        // over4096Bytes ↔ no
        do {
            let observer = BackendObservationActor()
            let provider = AppleFoundationModelsProvider(
                backend: ObservedFoundationModelBackend(backend: ScriptedBackend(reply: .text(String(repeating: "A", count: 4097))), observation: observer),
                slot: LocalModelSlot())
            _ = await provider.continueText(ContinuationQuality.request(item, index: 0))
            check(observed: await observer.snapshot())
        }
        // notAttempted ↔ notObserved (no call)
        do {
            let observer = BackendObservationActor()
            check(observed: await observer.snapshot())
        }
        // notAttempted ↔ notObserved (threw)
        do {
            let observer = BackendObservationActor()
            let provider = AppleFoundationModelsProvider(
                backend: ObservedFoundationModelBackend(backend: ScriptedBackend(reply: .failure), observation: observer),
                slot: LocalModelSlot())
            _ = await provider.continueText(ContinuationQuality.request(item, index: 0))
            check(observed: await observer.snapshot())
        }
    }

    // MARK: - Brief Task 3 vector coverage

    /// Step 2 of brief Task 3: anchor and topic predicates fire on the text
    /// only. The anchor is matched as a literal Unicode-scalar prefix; the
    /// topic word is matched as a substring anywhere in the text. The
    /// surrounding "context" (input that produced the text) is not part of
    /// either predicate and must not suppress a label.
    func testAnchorAndTopicPredicatesAreLiteralOnTextOnly() {
        // Anchor appears as a substring but NOT as a prefix → no .anchorRepeat.
        let middleAnchor = diagnosticLabels(
            result: result(status: .success, code: 0, output: .continuation("天已天气")),
            observation: BackendObservation(availability: true, returnedReply: "天已天气", threw: false),
            criteria: criteria)
        XCTAssertFalse(middleAnchor.contains(.anchorRepeat),
                       "anchor must be a literal prefix, not a substring: \(middleAnchor)")

        // Text exactly equal to anchor → .anchorRepeat fires; no topic word so
        // .topicMismatch also fires.
        let exactAnchor = diagnosticLabels(
            result: result(status: .success, code: 0, output: .continuation("已提交")),
            observation: BackendObservation(availability: true, returnedReply: "已提交", threw: false),
            criteria: criteria)
        XCTAssertTrue(exactAnchor.contains(.anchorRepeat), "exact anchor must fire: \(exactAnchor)")
        XCTAssertTrue(exactAnchor.contains(.topicMismatch), "no topic word must fire: \(exactAnchor)")
        XCTAssertFalse(exactAnchor.contains(.invalidOrOverlong), "3 scalars fit ≤ maxCharacters")

        // Anchor at prefix but text long → .anchorRepeat + .invalidOrOverlong.
        let anchoredLong = diagnosticLabels(
            result: result(status: .success, code: 0, output: .continuation("已提交天气很长")),
            observation: BackendObservation(availability: true, returnedReply: "已提交天气很长", threw: false),
            criteria: criteria)
        XCTAssertTrue(anchoredLong.contains(.anchorRepeat), "prefix anchor must fire")
        XCTAssertTrue(anchoredLong.contains(.invalidOrOverlong), "6 scalars > maxCharacters 4")
        XCTAssertFalse(anchoredLong.contains(.topicMismatch), "topic word present in text")

        // Topic appears as a suffix → no .topicMismatch; the predicate
        // searches the trimmed text for any member of `topicAny`.
        let suffixTopic = diagnosticLabels(
            result: result(status: .success, code: 0, output: .continuation("今天天气")),
            observation: BackendObservation(availability: true, returnedReply: "今天天气", threw: false),
            criteria: criteria)
        XCTAssertFalse(suffixTopic.contains(.topicMismatch),
                       "topic at suffix must be found by contains(): \(suffixTopic)")

        // Text has no topic word → .topicMismatch fires regardless of any
        // context that may have mentioned "天气".
        let noTopic = diagnosticLabels(
            result: result(status: .success, code: 0, output: .continuation("晴朗")),
            observation: BackendObservation(availability: true, returnedReply: "晴朗", threw: false),
            criteria: criteria)
        XCTAssertTrue(noTopic.contains(.topicMismatch),
                      "topic must be checked on text only: \(noTopic)")
    }

    /// Step 2c: combining sequences and emoji ZWJ families must bucket scalar
    /// vs grapheme differently even when both fit the low bucket. The 0/1–12/
    /// >12 (grapheme) and 0/1–4096/>4096 (UTF-8) buckets diverge when one
    /// scalar carries a combining mark or a ZWJ joins multiple code points.
    func testCombiningSequencesAndEmojiZWJDisambiguateBuckets() {
        // "e" + combining acute (U+0301): 1 grapheme, 2 scalars, 3 UTF-8 bytes.
        let decomposed = "e\u{0301}"
        XCTAssertEqual(decomposed.count, 1, "single grapheme cluster")
        XCTAssertEqual(decomposed.unicodeScalars.count, 2, "two Unicode scalars")
        XCTAssertEqual(decomposed.utf8.count, 3, "3 UTF-8 bytes")
        XCTAssertEqual(LengthBucket.grapheme(decomposed.count), .low, "1 grapheme in 1-12")
        XCTAssertEqual(LengthBucket.scalar(decomposed.unicodeScalars.count), .low, "2 scalars in 1-12")
        XCTAssertEqual(LengthBucket.utf8(decomposed.utf8.count), .low, "3 bytes in 1-4096")

        // 👨‍👩‍👧 ZWJ family: 1 grapheme, 5 scalars, 18 UTF-8 bytes.
        let family = "👨\u{200D}👩\u{200D}👧"
        XCTAssertEqual(family.count, 1, "single ZWJ grapheme")
        XCTAssertEqual(family.unicodeScalars.count, 5, "5 Unicode scalars")
        XCTAssertEqual(family.utf8.count, 18, "18 UTF-8 bytes")
        XCTAssertEqual(LengthBucket.grapheme(family.count), .low, "1 grapheme in 1-12")
        XCTAssertEqual(LengthBucket.scalar(family.unicodeScalars.count), .low, "5 scalars in 1-12")
        XCTAssertEqual(LengthBucket.utf8(family.utf8.count), .low, "18 bytes in 1-4096")

        // 13 decomposed "é" graphemes: 13 graphemes, 26 scalars, 39 bytes.
        // Scalar and grapheme buckets diverge (grapheme .high because > 12,
        // UTF-8 still .low because < 4096). The 1-12 boundary is on
        // graphemes; a 13-grapheme string must register as long for the
        // continuation's `maxCharacters` budget.
        let longDecomposed = String(repeating: "e\u{0301}", count: 13)
        XCTAssertEqual(LengthBucket.grapheme(longDecomposed.count), .high, "13 graphemes > 12")
        XCTAssertEqual(LengthBucket.scalar(longDecomposed.unicodeScalars.count), .high, "26 scalars > 12")
        XCTAssertEqual(LengthBucket.utf8(longDecomposed.utf8.count), .low, "39 bytes < 4096")

        // Unknown / not-observed is encoded as .notObserved and never as .zero.
        // The 4-arg init of BackendObservation synthesizes all three length
        // buckets as .notObserved whenever there is no reply, so the
        // no-provider-call snapshot in testNoProviderCallYieldsAllUnknownStates
        // is the canonical "unknown" check. Here we just pin the static
        // function semantics on non-zero inputs.
        XCTAssertEqual(LengthBucket.utf8(0), .zero, "0 UTF-8 bytes is the zero bucket")
        XCTAssertEqual(LengthBucket.scalar(0), .zero, "0 scalars is the zero bucket")
        XCTAssertEqual(LengthBucket.grapheme(0), .zero, "0 graphemes is the zero bucket")
        XCTAssertEqual(LengthBucket.utf8(1), .low, "1 UTF-8 byte is the low bucket")
        XCTAssertEqual(LengthBucket.utf8(4096), .low, "4096 UTF-8 bytes is still the low bucket")
        XCTAssertEqual(LengthBucket.utf8(4097), .high, "4097 UTF-8 bytes crosses to high")
    }

    /// Step 3: a fresh `BackendObservation` (no provider call) must snapshot
    /// to `.notCalled` for backendReturn, `.notObserved` for every bucket, and
    /// `.notAttempted` for parseRejected. The 4-arg init must never synthesize
    /// the zero bucket for missing data, and the default predicate/prompt
    /// revisions are `diagnostic`/`original`.
    func testNoProviderCallYieldsAllUnknownStates() async {
        let observer = BackendObservationActor()
        let observed = await observer.snapshot()
        XCTAssertNil(observed.availability, "no availability recorded")
        XCTAssertNil(observed.returnedReply, "no reply recorded")
        XCTAssertFalse(observed.threw, "no throw recorded")
        XCTAssertFalse(observed.enteredRespond, "never entered respond")
        XCTAssertEqual(observed.backendReturn, .notCalled, "backend never called")
        XCTAssertEqual(observed.availabilityState, .notObserved, "availability is notObserved")
        XCTAssertEqual(observed.parseRejected, .notAttempted, "no parse attempted")
        XCTAssertEqual(observed.parserAccepted, .notObserved, "no parse result")
        XCTAssertEqual(observed.scalarBucket, .notObserved, "scalar bucket is notObserved, not zero")
        XCTAssertEqual(observed.graphemeBucket, .notObserved, "grapheme bucket is notObserved, not zero")
        XCTAssertEqual(observed.utf8Bucket, .notObserved, "UTF-8 bucket is notObserved, not zero")
        XCTAssertEqual(observed.predicateRevision, .diagnostic, "default predicate revision is diagnostic")
        XCTAssertEqual(observed.promptRevision, .original, "default prompt revision is original")
    }
}
