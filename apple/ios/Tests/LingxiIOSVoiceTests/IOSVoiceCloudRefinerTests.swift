import Foundation
import Synchronization
import Testing
import LingxiIOSAI
@testable import LingxiIOSVoice

@MainActor
struct IOSVoiceCloudRefinerTests {
    @Test func customAndPresetChatParameters() throws {
        func body(_ host: String, _ model: String) throws -> [String: Any] {
            let settings = try IOSCloudSettings(endpoint: "https://" + host, model: model)
            let data = try IOSVoiceCloudCodec.requestBody(text: "你好", locale: Locale(identifier: "zh"), settings: settings, speed: .fast)
            return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        for model in ["deepseek-chat", "minimax-text-01", "o3", "reasoning"] {
            let custom = try body("gateway.example", model)
            #expect(Set(custom.keys) == ["model", "messages", "stream"])
            #expect(custom["stream"] as? Bool == false)
            #expect(custom["model"] as? String == model)
        }
        let mini = try body("api.minimaxi.com", "MiniMax-Text-01")
        let deep = try body("api.deepseek.com", "deepseek-chat")
        #expect(mini["enable_thinking"] as? Bool == false)
        #expect(mini["response_format"] == nil)
        #expect(deep["reasoning_effort"] as? String == "none")
        for fields in [mini, deep] {
            #expect(fields["max_tokens"] as? Int == 512)
            #expect(fields["stream"] as? Bool == false)
            #expect((fields["messages"] as? [Any])?.count == 2)
        }
        #expect(mini.count == 5 && deep.count == 5)
    }

    @Test func legacyKeyAndSpacedModelRequireVoiceConsentOnly() async throws {
        let original = try cloudConfiguration(consent: false)
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
        json.removeValue(forKey: "cloudKeyTarget")
        json["cloudModel"] = "  legacy  "
        let legacy = try JSONDecoder().decode(IOSConfiguration.self, from: JSONSerialization.data(withJSONObject: json))
        try #require(legacy.cloudApiKey != nil)
        #expect(legacy.cloudModel == "legacy")
        let transport = ControlledVoiceCloudTransport(response: Data(#"{"choices":[{"message":{"content":"hello world."}}]}"#.utf8))
        let grant = try cloudConfiguration(consent: true).voiceCloudConsent
        for config in [legacy, legacy.withVoiceCloudConsent(grant)] {
            let request = makeRequest()
            let context = makeContext(request: request, configuration: config, cloudAllowed: true)
            let refiner = makeRefiner(configuration: config, context: context, transport: transport)
            refiner.begin(requestID: request.requestID, context: VoiceOutputContext(take: context.take, target: context.target))
            if config.voiceCloudConsent == nil {
                await #expect(throws: IOSAIProviderError.self) {
                    try await refiner.refine(text: request.text, locale: Locale(identifier: "en-US"), requestID: request.requestID)
                }
                #expect(transport.operation.starts == 0)
            } else {
                let result = try await refiner.refine(text: request.text, locale: Locale(identifier: "en-US"), requestID: request.requestID)
                #expect(result == "hello world.")
                #expect(transport.operation.starts == 1)
            }
        }
    }

    @Test func selectedCloudUsesIndependentVoiceConsentAndReturnsPlainText() async throws {
        let configuration = try cloudConfiguration(consent: true)
        let request = makeRequest()
        let target = VoiceTargetToken()
        let context = IOSVoiceRefinementContext(
            request: request,
            take: makeTake(),
            rawFinal: request.text,
            target: target,
            targetRevision: 4,
            configuration: IOSMainAppVoiceConfiguration(
                settings: configuration.voiceSettings,
                aiMasterEnabled: true,
                provider: .cloud,
                revision: configuration.behaviorRevision
            ),
            environment: IOSVoiceEnvironment(foreground: true, secure: false, target: target, targetRevision: 4),
            cloudAllowed: true
        )
        let transport = ControlledVoiceCloudTransport(response: Data(#"{"choices":[{"message":{"content":"hello world."}}]}"#.utf8))
        let refiner = IOSVoiceCloudRefiner(
            configuration: configuration,
            context: { _ in context },
            currentConfiguration: { configuration },
            transport: transport,
            credential: { $0.cloudApiKey },
            clock: CloudRefinerTestClock()
        )
        refiner.begin(requestID: request.requestID, context: VoiceOutputContext(take: context.take, target: target))

        let result = try await refiner.refine(text: request.text, locale: Locale(identifier: "en-US"), requestID: request.requestID)

        #expect(result == "hello world.")
        #expect(transport.operation.starts == 1)
        #expect(transport.operation.request?.value(forHTTPHeaderField: "Authorization") == "Bearer dummy-not-secret")
        #expect(transport.operation.request?.httpBody?.contains(Data("dummy-not-secret".utf8)) == false)
        let body = try #require(transport.operation.request?.httpBody)
        let fields = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(fields["max_tokens"] as? Int == 1_024)
        #expect(fields["stream"] as? Bool == false)
    }

    @Test(arguments: [IOSAIResponseSpeed.fast, .balanced, .deep],
          ["hello \"world\"\n你好🙂", String(repeating: "a", count: 4_096)])
    func outgoingVoiceRequestUsesChatCompletionsTextContent(_ speed: IOSAIResponseSpeed, _ text: String) async throws {
        let configuration = try cloudConfiguration(consent: true)
            .withAI(masterEnabled: true, l2Enabled: false, provider: .cloud,
                    responseSpeed: speed, consent: nil)
        let request = VoiceProviderRequest(requestID: UUID(), generation: 9,
            localeIdentifier: "zh-CN", text: text, privacy: .cloudAllowed)
        let context = makeContext(request: request, configuration: configuration, cloudAllowed: true)
        let response = try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": text]]]])
        let transport = ControlledVoiceCloudTransport(response: response)
        let refiner = makeRefiner(configuration: configuration, context: context, transport: transport)
        refiner.begin(requestID: request.requestID, context: VoiceOutputContext(take: context.take, target: context.target))
        let result = try await refiner.refine(text: text, locale: Locale(identifier: "zh-CN"), requestID: request.requestID)

        #expect(result == text)
        let outgoing = try #require(transport.operation.request)
        #expect(outgoing.httpMethod == "POST")
        #expect(outgoing.url?.path == "/v1/chat/completions")
        let body = try #require(outgoing.httpBody)
        #expect(body.count <= 16 * 1_024)
        let fields = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let budget: Int
        switch speed {
        case .fast: budget = 512
        case .balanced: budget = 1_024
        case .deep: budget = 2_048
        }
        #expect(fields["max_tokens"] as? Int == budget)
        let messages = try #require(fields["messages"] as? [[String: Any]])
        try #require(messages.count == 2)
        #expect(messages[0]["role"] as? String == "system")
        #expect(messages[0]["content"] is String)
        #expect(messages[1]["role"] as? String == "user")
        let content = try #require(messages[1]["content"] as? String)
        let payload = try #require(JSONSerialization.jsonObject(with: Data(content.utf8)) as? [String: String])
        #expect(payload == ["locale": "zh-CN", "transcript": text])
    }

    @Test func textEnvelopeRetainsTranscriptRequestAndResponseByteBudgets() throws {
        let settings = try IOSCloudSettings(endpoint: IOSCloudSettings.defaultEndpoint, model: IOSCloudSettings.defaultModel)
        let body = try IOSVoiceCloudCodec.requestBody(text: String(repeating: "🙂", count: 1_024),
            locale: Locale(identifier: "zh-CN"), settings: settings, speed: .fast)
        #expect(body.count <= 16 * 1_024)
        #expect(throws: IOSAIProviderError.invalidRequest) {
            try IOSVoiceCloudCodec.requestBody(text: String(repeating: "🙂", count: 1_025),
                locale: Locale(identifier: "zh-CN"), settings: settings, speed: .fast)
        }
        #expect(throws: IOSAIProviderError.requestTooLarge) {
            try IOSVoiceCloudCodec.requestBody(text: String(repeating: "\u{0}", count: 4_096),
                locale: Locale(identifier: "en-US"), settings: settings, speed: .fast)
        }
        var response = Data(#"{"choices":[{"message":{"content":"hello"}}]}"#.utf8)
        response.append(Data(repeating: 0x20, count: 64 * 1_024 - response.count))
        #expect(try IOSVoiceCloudCodec.responseText(response) == "hello")
        response.append(0x20)
        #expect(throws: IOSAIProviderError.responseTooLarge) { try IOSVoiceCloudCodec.responseText(response) }
    }

    @Test func initiallyPrivateSnapshotRejectsBeforeCredentialOrPreparation() async throws {
        let configuration = try cloudConfiguration(consent: true).withPrivacyMode(true)
        let request = makeRequest()
        let context = makeContext(request: request, configuration: configuration, cloudAllowed: true)
        let transport = ControlledVoiceCloudTransport(
            response: Data(#"{"choices":[{"message":{"content":"hello world."}}]}"#.utf8)
        )
        var keyReads = 0
        let refiner = IOSVoiceCloudRefiner(
            configuration: configuration, context: { _ in context }, currentConfiguration: { configuration },
            transport: transport, credential: { keyReads += 1; return $0.cloudApiKey },
            clock: CloudRefinerTestClock()
        )
        refiner.begin(requestID: request.requestID, context: VoiceOutputContext(take: context.take, target: context.target))

        await #expect(throws: IOSAIProviderError.admissionDenied) {
            try await refiner.refine(text: request.text, locale: Locale(identifier: "en-US"), requestID: request.requestID)
        }
        #expect(keyReads == 0)
        #expect(transport.preparations == 0)
        #expect(transport.operation.starts == 0)
    }

    @Test func privacyEnabledDuringPreparationCancelsBeforeCredentialOrStart() async throws {
        let configuration = try cloudConfiguration(consent: true)
        let request = makeRequest()
        let context = makeContext(request: request, configuration: configuration, cloudAllowed: true)
        let box = CloudContextBox(context: context, configuration: configuration)
        let transport = ControlledVoiceCloudTransport(
            response: Data(#"{"choices":[{"message":{"content":"hello world."}}]}"#.utf8),
            suspendPreparation: true
        )
        var keyReads = 0
        let refiner = IOSVoiceCloudRefiner(
            configuration: configuration, context: { _ in box.context }, currentConfiguration: { box.configuration },
            transport: transport, credential: { keyReads += 1; return $0.cloudApiKey },
            clock: CloudRefinerTestClock()
        )
        refiner.begin(requestID: request.requestID, context: VoiceOutputContext(take: context.take, target: context.target))
        let task = Task { try await refiner.refine(text: request.text, locale: Locale(identifier: "en-US"), requestID: request.requestID) }
        await settle { transport.preparations == 1 }
        #expect(keyReads == 0 && transport.operation.starts == 0)
        box.configuration = configuration.withPrivacyMode(true)
        #expect(box.configuration.privacyMode)
        transport.releasePreparation()

        await #expect(throws: IOSAIProviderError.staleRequest) { try await task.value }
        #expect(keyReads == 0)
        #expect(transport.operation.starts == 0)
        #expect(transport.operation.cancels == 1)
    }

    @Test(arguments: [false, true])
    func L2ConsentCannotAuthorizeVoiceCloud(_ l2Granted: Bool) async throws {
        var configuration = try cloudConfiguration(consent: false)
        configuration = configuration.withAI(
            masterEnabled: true,
            l2Enabled: true,
            provider: .cloud,
            responseSpeed: .fast,
            consent: IOSL2Consent(
                origin: "https://api.deepseek.com",
                policyRevision: 3,
                fieldScope: "cloud-l2-v1:composition.keys,composition.candidates,context",
                granted: l2Granted
            )
        )
        let request = makeRequest()
        let context = makeContext(request: request, configuration: configuration, cloudAllowed: true)
        let transport = ControlledVoiceCloudTransport(response: Data())
        let refiner = makeRefiner(configuration: configuration, context: context, transport: transport)
        refiner.begin(requestID: request.requestID, context: VoiceOutputContext(take: context.take, target: context.target))

        await #expect(throws: IOSAIProviderError.admissionDenied) {
            try await refiner.refine(text: request.text, locale: Locale(identifier: "en-US"), requestID: request.requestID)
        }
        #expect(transport.operation.starts == 0)
        #expect(transport.operation.cancels == 0)
    }

    @Test(arguments: ["missing", "wrongScope", "zeroRevision", "revoked", "missingKey", "wrongOrigin", "wrongTarget", "localProvider"])
    func consentAndProviderMatrixRejectsBeforeKeyOrStart(_ change: String) async throws {
        var configuration = try cloudConfiguration(consent: true)
        switch change {
        case "missing": configuration = configuration.withVoiceCloudConsent(nil)
        case "wrongScope": configuration = configuration.withVoiceCloudConsent(
            IOSVoiceCloudConsent(origin: "https://api.deepseek.com", policyRevision: 1, fieldScope: "cloud-l2-v1:context", granted: true)
        )
        case "zeroRevision": configuration = configuration.withVoiceCloudConsent(
            IOSVoiceCloudConsent(origin: "https://api.deepseek.com", policyRevision: 0, granted: true)
        )
        case "revoked": configuration = configuration.withVoiceCloudConsent(
            IOSVoiceCloudConsent(origin: "https://api.deepseek.com", policyRevision: 1, granted: false)
        )
        case "missingKey": configuration = try configuration.withCloudSettings(
            endpoint: configuration.cloudEndpoint, model: configuration.cloudModel, apiKey: nil
        )
        case "wrongTarget": configuration = configuration.withVoiceCloudConsent(
            IOSVoiceCloudConsent(origin: "https://api.deepseek.com", target: "https://api.deepseek.com/team/chat/completions",
                                 policyRevision: 1, granted: true)
        )
        case "wrongOrigin": configuration = configuration.withVoiceCloudConsent(
            IOSVoiceCloudConsent(origin: "https://api.minimaxi.com", policyRevision: 1, granted: true)
        )
        case "localProvider": configuration = configuration.withAI(
            masterEnabled: true, l2Enabled: false, provider: .local, responseSpeed: .fast, consent: nil
        )
        default: break
        }
        let request = makeRequest()
        let context = makeContext(request: request, configuration: configuration, cloudAllowed: true)
        let transport = ControlledVoiceCloudTransport(response: Data())
        var keyReads = 0
        let refiner = IOSVoiceCloudRefiner(
            configuration: configuration,
            context: { _ in context },
            currentConfiguration: { configuration },
            transport: transport,
            credential: { config in keyReads += 1; return config.cloudApiKey },
            clock: CloudRefinerTestClock()
        )
        refiner.begin(requestID: request.requestID, context: VoiceOutputContext(take: context.take, target: context.target))

        await #expect(throws: IOSAIProviderError.self) {
            try await refiner.refine(text: request.text, locale: Locale(identifier: "en-US"), requestID: request.requestID)
        }
        #expect(transport.operation.starts == 0)
        #expect(keyReads == (change == "missingKey" ? 1 : 0))
    }

    @Test(arguments: ["unknown", "localOnly", "secure", "background", "targetChanged", "cloudDenied", "revoked"])
    func liveAdmissionRejectsWithoutPreparingOrStarting(_ change: String) async throws {
        let configuration = try cloudConfiguration(consent: true)
        let request = makeRequest()
        let initialContext = makeContext(request: request, configuration: configuration, cloudAllowed: true)
        let box = CloudContextBox(context: initialContext, configuration: configuration)
        let transport = ControlledVoiceCloudTransport(response: Data())
        let refiner = IOSVoiceCloudRefiner(
            configuration: configuration,
            context: { _ in box.context },
            currentConfiguration: { box.configuration },
            transport: transport,
            credential: { $0.cloudApiKey },
            clock: CloudRefinerTestClock()
        )
        refiner.begin(requestID: request.requestID, context: VoiceOutputContext(take: initialContext.take, target: initialContext.target))
        switch change {
        case "unknown": box.context = nil
        case "localOnly": box.context = box.context!.withPrivacy(.localOnly)
        case "secure": box.context = box.context!.withEnvironment(secure: true)
        case "background": box.context = box.context!.withEnvironment(foreground: false)
        case "targetChanged": box.context = box.context!.withEnvironment(target: VoiceTargetToken())
        case "cloudDenied": box.context = box.context!.withCloudAllowed(false)
        case "revoked": box.configuration = configuration.withVoiceCloudConsent(nil)
        default: break
        }

        await #expect(throws: IOSAIProviderError.self) {
            try await refiner.refine(text: request.text, locale: Locale(identifier: "en-US"), requestID: request.requestID)
        }
        #expect(transport.preparations == 0)
        #expect(transport.operation.starts == 0)
    }

    @Test func transcriptLimitAndRedactionRejectBeforeTransportPreparation() async throws {
        let configuration = try cloudConfiguration(consent: true)
        for text in [String(repeating: "a", count: 4_097), "email me at test@example.com"] {
            let request = VoiceProviderRequest(requestID: UUID(), generation: 9, localeIdentifier: "en-US", text: text)
            let context = makeContext(request: request, configuration: configuration, cloudAllowed: true)
            let transport = ControlledVoiceCloudTransport(response: Data())
            let refiner = makeRefiner(configuration: configuration, context: context, transport: transport)
            refiner.begin(requestID: request.requestID, context: VoiceOutputContext(take: context.take, target: context.target))
            await #expect(throws: IOSAIProviderError.self) {
                try await refiner.refine(text: text, locale: Locale(identifier: "en-US"), requestID: request.requestID)
            }
            #expect(transport.preparations == 0 && transport.operation.starts == 0)
        }
    }

    @Test(arguments: ["malformed", "empty", "unrelated"])
    func responseAndPolicyFailuresNeverReturnCandidate(_ responseKind: String) async throws {
        let configuration = try cloudConfiguration(consent: true)
        let request = makeRequest()
        let context = makeContext(request: request, configuration: configuration, cloudAllowed: true)
        let response: Data
        switch responseKind {
        case "malformed": response = Data("not json".utf8)
        case "empty": response = Data(#"{"choices":[{"message":{"content":""}}]}"#.utf8)
        default: response = Data(#"{"choices":[{"message":{"content":"answer: unrelated"}}]}"#.utf8)
        }
        let transport = ControlledVoiceCloudTransport(response: response)
        let refiner = makeRefiner(configuration: configuration, context: context, transport: transport)
        refiner.begin(requestID: request.requestID, context: VoiceOutputContext(take: context.take, target: context.target))
        if responseKind == "unrelated" {
            await #expect(throws: VoiceRefinementError.sourceNotPreserved) {
                try await refiner.refine(text: request.text, locale: Locale(identifier: "en-US"), requestID: request.requestID)
            }
        } else {
            await #expect(throws: IOSAIProviderError.invalidResponse) {
                try await refiner.refine(text: request.text, locale: Locale(identifier: "en-US"), requestID: request.requestID)
            }
        }
        #expect(transport.operation.starts == 1)
    }

    @Test(arguments: [false, true])
    func largeInnerContentFallsBackWithoutUnboundedSimilarity(_ overRelativeLength: Bool) async throws {
        let configuration = try cloudConfiguration(consent: true)
        let text = String(repeating: "ab", count: 1_024)
        let candidate = overRelativeLength ? String(repeating: "a", count: 60_000) : String(repeating: "ba", count: 1_024)
        let request = VoiceProviderRequest(requestID: UUID(), generation: 9, localeIdentifier: "en-US", text: text)
        let context = makeContext(request: request, configuration: configuration, cloudAllowed: true)
        let response = try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": candidate]]]])
        #expect(response.count < 64 * 1_024)
        let transport = ControlledVoiceCloudTransport(response: response)
        let refiner = makeRefiner(configuration: configuration, context: context, transport: transport)
        refiner.begin(requestID: request.requestID, context: VoiceOutputContext(take: context.take, target: context.target))
        await #expect(throws: VoiceRefinementError.sourceNotPreserved) {
            try await refiner.refine(text: text, locale: Locale(identifier: "en-US"), requestID: request.requestID)
        }
        #expect(transport.operation.starts == 1)
        #expect(transport.operation.cancels >= 1)
    }

    @Test func invalidationCancelsStartedOperationAndIgnoresLateSuccess() async throws {
        let configuration = try cloudConfiguration(consent: true)
        let request = makeRequest()
        let context = makeContext(request: request, configuration: configuration, cloudAllowed: true)
        let transport = ControlledVoiceCloudTransport(
            response: Data(#"{"choices":[{"message":{"content":"hello world."}}]}"#.utf8), suspended: true
        )
        let refiner = makeRefiner(configuration: configuration, context: context, transport: transport)
        refiner.begin(requestID: request.requestID, context: VoiceOutputContext(take: context.take, target: context.target))
        let task = Task { try await refiner.refine(text: request.text, locale: Locale(identifier: "en-US"), requestID: request.requestID) }
        await settle { transport.operation.starts == 1 }
        refiner.invalidate()
        transport.operation.release()
        await #expect(throws: IOSAIProviderError.cancelled) { try await task.value }
        #expect(transport.operation.cancels >= 1)
    }

    @Test func preparationConsumesTheSameTwoSecondDeadline() async throws {
        let configuration = try cloudConfiguration(consent: true)
        let request = makeRequest()
        let context = makeContext(request: request, configuration: configuration, cloudAllowed: true)
        let transport = ControlledVoiceCloudTransport(response: Data())
        let refiner = IOSVoiceCloudRefiner(
            configuration: configuration, context: { _ in context }, currentConfiguration: { configuration },
            transport: transport, credential: { $0.cloudApiKey }, clock: AdvancingCloudRefinerClock()
        )
        refiner.begin(requestID: request.requestID, context: VoiceOutputContext(take: context.take, target: context.target))
        await #expect(throws: IOSAIProviderError.deadlineExceeded) {
            try await refiner.refine(text: request.text, locale: Locale(identifier: "en-US"), requestID: request.requestID)
        }
        #expect(transport.operation.starts == 0)
    }

#if os(iOS) || LINGXI_IOS_NATIVE_FFI_TESTS
    @Test(arguments: [true, false])
    func actualNativeCloudAllowedRequestProducesOneFinalThroughHost(_ success: Bool) async throws {
        let configuration = try cloudConfiguration(consent: true)
        let bridge = try IOSRustVoiceBridge()
        let owner = IOSVoiceEngineOwner(factory: { bridge })
        defer { owner.close() }
        let inventory = TestInventory(value: .ready)
        let backend = ControlledRecognitionBackend()
        let speech = AppleSpeechProvider(backend: backend, modelController: SpeechModelController(assetInventory: inventory))
        let response = success
            ? Data(#"{"choices":[{"message":{"content":"hello world."}}]}"#.utf8)
            : Data("not json".utf8)
        let transport = ControlledVoiceCloudTransport(response: response)
        let box = CloudHostBox()
        let target = VoiceTargetToken()
        var outputs: [(String, VoiceOutputContext)] = []
        let refiner = IOSVoiceCloudRefiner(
            configuration: configuration,
            context: { requestID in box.host?.pendingRefinementContext(for: requestID) },
            currentConfiguration: { configuration },
            transport: transport,
            credential: { $0.cloudApiKey },
            clock: TestClock()
        )
        let host = IOSMainAppVoiceHost(
            owner: owner,
            configuration: IOSMainAppVoiceConfiguration(
                settings: configuration.voiceSettings,
                aiMasterEnabled: true,
                provider: .cloud,
                revision: configuration.behaviorRevision
            ),
            permissions: TestPermission(), inventory: inventory, capture: TestCapture(), speech: speech,
            cloudRefiner: refiner, cloudAdmission: { true }, clock: TestClock(),
            environment: { IOSVoiceEnvironment(foreground: true, secure: false, target: target, targetRevision: 4) },
            output: { text, context in outputs.append((text, context)); return .accepted }
        )
        box.host = host
        #expect(host.pendingRefinementContext(for: UUID()) == nil)
        host.start()
        await settle { host.state == .listening }
        let take = try #require(host.currentTake)
        let session = try #require(await backend.session)
        await session.emit(start: 0, end: 100, text: "hello world", final: true)
        await settle { host.preview == "hello world" }
        host.finish()
        await settle { transport.operation.starts == 1 }
        await settle { host.state == .completed }

        #expect(bridge.privacy == .closed)
        #expect(outputs.count == 1)
        #expect(outputs.first?.0 == (success ? "hello world." : "hello world"))
        #expect(outputs.first?.1 == VoiceOutputContext(take: take, target: target))
        #expect(host.pendingRefinementContext(for: UUID()) == nil)
        #expect(transport.operation.request?.value(forHTTPHeaderField: "Authorization") == "Bearer dummy-not-secret")
    }
#endif

    private func makeRefiner(
        configuration: IOSConfiguration,
        context: IOSVoiceRefinementContext,
        transport: ControlledVoiceCloudTransport
    ) -> IOSVoiceCloudRefiner {
        IOSVoiceCloudRefiner(
            configuration: configuration,
            context: { _ in context },
            currentConfiguration: { configuration },
            transport: transport,
            credential: { $0.cloudApiKey },
            clock: CloudRefinerTestClock()
        )
    }

    private func cloudConfiguration(consent: Bool) throws -> IOSConfiguration {
        let base = try IOSConfiguration().withCloudSettings(
            endpoint: IOSCloudSettings.defaultEndpoint,
            model: IOSCloudSettings.defaultModel,
            apiKey: "dummy-not-secret"
        )
        return base
            .withVoiceSettings(IOSVoiceSettings(enabled: true, localeIdentifier: "en-US", refinementEnabled: true))
            .withAI(
                masterEnabled: true,
                l2Enabled: false,
                provider: .cloud,
                responseSpeed: .balanced,
                consent: nil
            )
            .withBehaviorRevision(1)
            .withVoiceCloudConsent(consent ? IOSVoiceCloudConsent(
                origin: "https://api.deepseek.com",
                policyRevision: 1,
                granted: true
            ) : nil)
    }

    private func makeRequest() -> VoiceProviderRequest {
        VoiceProviderRequest(
            requestID: UUID(), generation: 9, localeIdentifier: "en-US", text: "hello world", privacy: .cloudAllowed
        )
    }

    private func makeTake() -> VoiceTake {
        VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
    }

    private func makeContext(
        request: VoiceProviderRequest,
        configuration: IOSConfiguration,
        cloudAllowed: Bool
    ) -> IOSVoiceRefinementContext {
        let target = VoiceTargetToken()
        let take = makeTake()
        return IOSVoiceRefinementContext(
            request: request,
            take: take,
            rawFinal: request.text,
            target: target,
            targetRevision: 4,
            configuration: IOSMainAppVoiceConfiguration(
                settings: configuration.voiceSettings,
                aiMasterEnabled: configuration.aiMasterEnabled,
                provider: configuration.provider,
                revision: configuration.behaviorRevision
            ),
            environment: IOSVoiceEnvironment(foreground: true, secure: false, target: target, targetRevision: 4),
            cloudAllowed: cloudAllowed
        )
    }
}

private struct CloudRefinerTestClock: VoiceClock {
    var nowMilliseconds: UInt64 { 100 }
    func sleep(milliseconds: UInt64) async {}
}

private final class AdvancingCloudRefinerClock: VoiceClock, @unchecked Sendable {
    private let reads = Mutex(0)
    var nowMilliseconds: UInt64 {
        reads.withLock { count in
            count += 1
            return count == 1 ? 100 : 2_101
        }
    }
    func sleep(milliseconds: UInt64) async {}
}

@MainActor
private final class CloudContextBox {
    var context: IOSVoiceRefinementContext?
    var configuration: IOSConfiguration
    init(context: IOSVoiceRefinementContext, configuration: IOSConfiguration) {
        self.context = context
        self.configuration = configuration
    }
}

#if os(iOS) || LINGXI_IOS_NATIVE_FFI_TESTS
@MainActor
private final class CloudHostBox {
    weak var host: IOSMainAppVoiceHost?
}
#endif

private extension IOSVoiceRefinementContext {
    func withPrivacy(_ privacy: VoiceRequestPrivacy) -> Self {
        IOSVoiceRefinementContext(
            request: VoiceProviderRequest(requestID: request.requestID, generation: request.generation,
                                          localeIdentifier: request.localeIdentifier, text: request.text, privacy: privacy),
            take: take, rawFinal: rawFinal, target: target, targetRevision: targetRevision,
            configuration: configuration, environment: environment, cloudAllowed: cloudAllowed
        )
    }

    func withCloudAllowed(_ allowed: Bool) -> Self {
        IOSVoiceRefinementContext(
            request: request, take: take, rawFinal: rawFinal, target: target,
            targetRevision: targetRevision, configuration: configuration, environment: environment,
            cloudAllowed: allowed
        )
    }

    func withEnvironment(secure: Bool? = nil, foreground: Bool? = nil, target: VoiceTargetToken? = nil) -> Self {
        let value = IOSVoiceEnvironment(
            foreground: foreground ?? environment.foreground,
            secure: secure ?? environment.secure,
            target: target ?? environment.target,
            targetRevision: environment.targetRevision
        )
        return IOSVoiceRefinementContext(
            request: request, take: take, rawFinal: rawFinal, target: self.target,
            targetRevision: targetRevision, configuration: configuration, environment: value,
            cloudAllowed: cloudAllowed
        )
    }
}

@MainActor
private final class ControlledVoiceCloudTransport: IOSAICloudTransport {
    let operation: ControlledVoiceCloudOperation
    private(set) var preparations = 0
    private let suspendPreparation: Bool
    private var preparation: CheckedContinuation<Void, Never>?
    init(response: Data, suspended: Bool = false, suspendPreparation: Bool = false) {
        operation = ControlledVoiceCloudOperation(response: response, suspended: suspended)
        self.suspendPreparation = suspendPreparation
    }
    func makeOperation() async throws(IOSAIProviderError) -> any IOSAICloudOperation {
        preparations += 1
        if suspendPreparation { await withCheckedContinuation { preparation = $0 } }
        return operation
    }
    func releasePreparation() {
        preparation?.resume()
        preparation = nil
    }
}

private final class ControlledVoiceCloudOperation: IOSAICloudOperation, @unchecked Sendable {
    private let response: Data
    private let stream: AsyncStream<Data>
    private let continuation: AsyncStream<Data>.Continuation
    private let state = Mutex((request: Optional<URLRequest>.none, starts: 0, cancels: 0))

    init(response: Data, suspended: Bool) {
        self.response = response
        let pair = AsyncStream<Data>.makeStream()
        stream = pair.stream
        continuation = pair.continuation
        if !suspended {
            continuation.yield(response)
            continuation.finish()
        }
    }

    var request: URLRequest? { state.withLock { $0.request } }
    var starts: Int { state.withLock { $0.starts } }
    var cancels: Int { state.withLock { $0.cancels } }
    @MainActor func start(_ request: URLRequest, timeout: TimeInterval) throws(IOSAIProviderError) {
        state.withLock { $0.request = request; $0.starts += 1 }
    }
    func value() async throws(IOSAIProviderError) -> Data {
        var iterator = stream.makeAsyncIterator()
        guard let value = await iterator.next() else { throw .cancelled }
        return value
    }
    func release() {
        continuation.yield(response)
        continuation.finish()
    }
    nonisolated func cancel() { state.withLock { $0.cancels += 1 } }
}
