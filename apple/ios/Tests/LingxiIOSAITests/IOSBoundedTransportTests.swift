import Foundation
import Synchronization
import Testing
import LingxiIOSShared
@testable import LingxiIOSAI

/// Every URL is intercepted; no test can contact the public host in its URL.
private final class OfflineURLProtocol: URLProtocol, @unchecked Sendable {
    private static let counts = Mutex<[String: (starts: Int, stops: Int)]>([:])
    private let stopped = Mutex(false)
    static let runtimeScenario = Mutex("success")
    static func count(_ id: String) -> (starts: Int, stops: Int) { counts.withLock { $0[id] ?? (0, 0) } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let id = request.value(forHTTPHeaderField: "X-Test-ID") ?? "runtime"
        Self.counts.withLock { $0[id, default: (0, 0)].starts += 1 }
        let path = request.url?.lastPathComponent ?? "success"
        let scenario = path == "completions" ? Self.runtimeScenario.withLock { $0 } : path
        if scenario == "hold" { return }
        let url = request.url!
        if scenario == "redirectDelegate" {
            let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: ["Location": "https://unapproved.invalid/target"])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: "https://unapproved.invalid/target")!), redirectResponse: response)
            return
        }
        let code = scenario == "status" ? 503 : scenario == "redirect" ? 302 : 200
        let headers = scenario == "contentLength" ? ["Content-Length": "65537"] : [:]
        let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if scenario == "stream" {
            for _ in 0..<9 { client?.urlProtocol(self, didLoad: Data(repeating: 65, count: 8192)) }
        } else if scenario == "trickle" {
            for tick in 0..<20 {
                DispatchQueue.global().asyncAfter(deadline: .now() + Double(tick) * 0.01) { [weak self] in
                    guard let self, !self.stopped.withLock({ $0 }) else { return }
                    self.client?.urlProtocol(self, didLoad: Data([32]))
                }
            }
            return
        } else {
            let bytes = scenario == "malformed" ? Data("not JSON".utf8) : try! wrapped()
            client?.urlProtocol(self, didLoad: bytes)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {
        stopped.withLock { $0 = true }
        let id = request.value(forHTTPHeaderField: "X-Test-ID") ?? "runtime"
        Self.counts.withLock { $0[id, default: (0, 0)].stops += 1 }
    }
}

@Suite(.serialized) @MainActor struct IOSBoundedTransportTests {
    private func prepared(_ scenario: String, bodyBytes: Int = 2) async throws -> (any IOSAICloudOperation, URLRequest, String) {
        let operation = try await IOSBoundedURLSessionTransport(protocolClasses: [OfflineURLProtocol.self]).makeOperation()
        let id = UUID().uuidString
        var request = URLRequest(url: URL(string: "https://offline.invalid/" + scenario)!)
        request.httpMethod = "POST"
        request.httpBody = Data(repeating: 32, count: bodyBytes)
        request.setValue(id, forHTTPHeaderField: "X-Test-ID")
        return (operation, request, id)
    }

    @Test func injectedLoadingRunsTheRealRuntimeAndRetainsStamp() async throws {
        let transport = IOSBoundedURLSessionTransport(protocolClasses: [OfflineURLProtocol.self])
        let runtime = IOSAIProviderRuntime(clock: { 100 }, transport: transport, localBackend: OfflineLocal(), liveContext: { context() })
        runtime.update(configuration: try configuration(), context: context())
        let r = request()
        let result = try await runtime.run(r)
        #expect(result.stamp == r.envelope.stamp)
        #expect(result.words.first?.text == "你好")
    }

    @Test(arguments: ["redirect", "redirectDelegate", "status", "stream", "contentLength"])
    func statusesRedirectsAndStreamingCeiling(scenario: String) async throws {
        let (operation, request, id) = try await prepared(scenario)
        try operation.start(request, timeout: 1)
        let expected: IOSAIProviderError = scenario.hasPrefix("redirect") ? .redirectRefused : scenario == "status" ? .httpStatus(503) : .responseTooLarge
        await #expect(throws: expected) { try await operation.value() }
        #expect(OfflineURLProtocol.count(id).starts == 1)
    }

    @Test func oversizedRequestNeverStartsAndCancelledBeforeStartStaysClosed() async throws {
        let (operation, request, id) = try await prepared("success", bodyBytes: 65_537)
        #expect(throws: IOSAIProviderError.requestTooLarge) { try operation.start(request, timeout: 1) }
        #expect(OfflineURLProtocol.count(id).starts == 0)
        let (cancelled, valid, cancelID) = try await prepared("success")
        cancelled.cancel()
        #expect(throws: IOSAIProviderError.cancelled) { try cancelled.start(valid, timeout: 1) }
        #expect(OfflineURLProtocol.count(cancelID).starts == 0)
    }

    @Test func unboundedRequestBodyStreamIsRejected() async throws {
        let (operation, original, id) = try await prepared("success")
        var request = original
        request.httpBody = nil
        request.httpBodyStream = InputStream(data: Data(repeating: 32, count: 65_537))
        #expect(throws: IOSAIProviderError.invalidRequest) { try operation.start(request, timeout: 1) }
        #expect(OfflineURLProtocol.count(id).starts == 0)
    }

    @Test(arguments: ["hold", "trickle"]) func totalBudgetCancelsEvenBeforeHeadersOrDuringData(scenario: String) async throws {
        let (operation, request, id) = try await prepared(scenario)
        let start = ContinuousClock.now
        try operation.start(request, timeout: 0.05)
        await #expect(throws: IOSAIProviderError.deadlineExceeded) { try await operation.value() }
        await settle { OfflineURLProtocol.count(id).stops > 0 }
        #expect(OfflineURLProtocol.count(id).stops == 1)
        #expect(start.duration(to: .now) < .seconds(1))
    }

    @Test(arguments: [false, true]) func physicalCancellationBeforeHeaders(taskCancellation: Bool) async throws {
        let (operation, request, id) = try await prepared("hold")
        try operation.start(request, timeout: 1)
        let task = Task { try await operation.value() }
        await settle { OfflineURLProtocol.count(id).starts == 1 }
        if taskCancellation { task.cancel() } else { operation.cancel() }
        await #expect(throws: IOSAIProviderError.cancelled) { try await task.value }
        await settle { OfflineURLProtocol.count(id).stops > 0 }
        #expect(OfflineURLProtocol.count(id).stops == 1)
    }

    @Test(arguments: ["invalidate", "context", "config", "cancel", "cancelAll", "task", "replacement"])
    func runtimeChangesPhysicallyStopURLLoading(change: String) async throws {
        OfflineURLProtocol.runtimeScenario.withLock { $0 = "hold" }
        defer { OfflineURLProtocol.runtimeScenario.withLock { $0 = "success" } }
        let before = OfflineURLProtocol.count("runtime")
        let runtime = IOSAIProviderRuntime(clock: { 100 }, transport: IOSBoundedURLSessionTransport(protocolClasses: [OfflineURLProtocol.self]), localBackend: OfflineLocal(), liveContext: { context() })
        let config = try configuration()
        runtime.update(configuration: config, context: context())
        let task = Task { try await runtime.run(request()) }
        await settle { OfflineURLProtocol.count("runtime").starts > before.starts }
        #expect(OfflineURLProtocol.count("runtime").starts == before.starts + 1)
        switch change {
        case "invalidate": runtime.invalidate()
        case "context": runtime.update(configuration: config, context: context(generation: 8))
        case "config": runtime.update(configuration: config.withPrivacyMode(true), context: context())
        case "cancel": runtime.cancel(requestID: 5)
        case "cancelAll": runtime.cancelAll()
        case "task": task.cancel()
        case "replacement":
            OfflineURLProtocol.runtimeScenario.withLock { $0 = "success" }
            #expect(try await runtime.run(request(id: 6)).stamp.request_id == 6)
        default: break
        }
        await #expect(throws: IOSAIProviderError.self) { try await task.value }
        await settle { OfflineURLProtocol.count("runtime").stops > before.stops }
        #expect(OfflineURLProtocol.count("runtime").stops >= before.stops + 1)
    }

    @Test func runtimeUsesEarlierRustDeadlineAndRejectsMalformedResponse() async throws {
        let before = OfflineURLProtocol.count("runtime").stops
        OfflineURLProtocol.runtimeScenario.withLock { $0 = "hold" }
        defer { OfflineURLProtocol.runtimeScenario.withLock { $0 = "success" } }
        let runtime = IOSAIProviderRuntime(clock: { 100 }, transport: IOSBoundedURLSessionTransport(protocolClasses: [OfflineURLProtocol.self]), localBackend: OfflineLocal(), liveContext: { context() })
        runtime.update(configuration: try configuration(), context: context())
        await #expect(throws: IOSAIProviderError.deadlineExceeded) { try await runtime.run(request(deadline: 150)) }
        await settle { OfflineURLProtocol.count("runtime").stops > before }
        #expect(OfflineURLProtocol.count("runtime").stops == before + 1)
        OfflineURLProtocol.runtimeScenario.withLock { $0 = "malformed" }
        await #expect(throws: IOSAIProviderError.invalidResponse) { try await runtime.run(request()) }
    }

    @Test func gateRejectionWithRealLoaderHasNoCredentialOrURLProtocolStart() async throws {
        let before = OfflineURLProtocol.count("runtime").starts
        var reads = 0
        let runtime = IOSAIProviderRuntime(clock: { 100 }, transport: IOSBoundedURLSessionTransport(protocolClasses: [OfflineURLProtocol.self]),
            localBackend: OfflineLocal(), liveContext: { context() }, credential: { _ in reads += 1; return "dummy-not-secret" })
        runtime.update(configuration: try configuration(), context: context(fullAccess: false))
        await #expect(throws: IOSAIProviderError.admissionDenied) { try await runtime.run(request()) }
        #expect(reads == 0)
        #expect(OfflineURLProtocol.count("runtime").starts == before)
    }
}
