import Foundation
import Testing
import CloudAI

private final class TestClock: @unchecked Sendable {
    var value: TimeInterval = 0
}

@Suite("CloudTransportFailure")
struct CloudTransportFailureTests {
    @Test("classifies path errors and keeps local cancellation separate")
    func classifiesErrors() {
        #expect(CloudFailureClassifier.classify(error: CancellationError(), taskCancelled: false).isCancellation)
        #expect(CloudFailureClassifier.classify(error: URLError(.cancelled), taskCancelled: false).isPathFault)
        #expect(CloudFailureClassifier.classify(error: URLError(.cancelled), taskCancelled: true).isCancellation)
        #expect(CloudFailureClassifier.classify(error: URLError(.timedOut), taskCancelled: false) ==
                .pathUnreachable(reason: .timeout, underlying: .timedOut))
        #expect(CloudFailureClassifier.classify(error: URLError(.cannotFindHost), taskCancelled: false) ==
                .pathUnreachable(reason: .dns, underlying: .cannotFindHost))
        #expect(CloudFailureClassifier.classify(error: URLError(.cannotConnectToHost), taskCancelled: false) ==
                .pathUnreachable(reason: .connect, underlying: .cannotConnectToHost))
        #expect(CloudFailureClassifier.classify(error: URLError(.networkConnectionLost), taskCancelled: false) ==
                .pathUnreachable(reason: .reset, underlying: .networkConnectionLost))
        #expect(CloudFailureClassifier.classify(error: URLError(.secureConnectionFailed), taskCancelled: false) ==
                .pathUnreachable(reason: .tls, underlying: .secureConnectionFailed))
    }

    @Test("HTTP failures do not open the path circuit")
    func classifiesHTTPFailures() {
        #expect(!CloudFailureClassifier.classify(statusCode: 429).isPathFault)
        #expect(!CloudFailureClassifier.classify(statusCode: 408).isPathFault)
        #expect(!CloudFailureClassifier.classify(statusCode: 500).isPathFault)
        #expect(!CloudFailureClassifier.classify(statusCode: 503).isPathFault)
        #expect(!CloudFailureClassifier.classify(statusCode: 401).isPathFault)
        #expect(CloudFailureClassifier.classify(statusCode: 429, retryAfter: 3) ==
                .rateLimited(retryAfter: 3))
    }


}

@Suite("CloudNetworkHealth")
struct CloudNetworkHealthTests {
    @Test("uses bounded ladder and half-open recovery")
    func ladderAndRecovery() async {
        let clock = TestClock()
        let health = CloudNetworkHealth(now: { clock.value })

        #expect(await health.recordPathFailure() == 0)
        #expect(await health.recordPathFailure() == 5)
        #expect(await health.cooldownRemaining() == 5)

        clock.value = 5
        #expect(await health.cooldownRemaining() == nil)
        #expect(await health.recordPathFailure() == 15)
        clock.value = 20
        #expect(await health.cooldownRemaining() == nil)
        #expect(await health.recordPathFailure() == 45)
        clock.value = 65
        #expect(await health.cooldownRemaining() == nil)
        #expect(await health.recordPathFailure() == 120)
        clock.value = 185
        #expect(await health.cooldownRemaining() == nil)
        #expect(await health.recordPathFailure() == 120)

        await health.recordSuccess()
        let snapshot = await health.snapshot()
        #expect(snapshot.consecutivePathFailures == 0)
        #expect(snapshot.coolingDownUntil == nil)
    }

    @Test("non-path failures do not change health")
    func nonPathFailuresDoNotCount() async {
        let clock = TestClock()
        let health = CloudNetworkHealth(now: { clock.value })
        await health.recordNonPathFailure()
        #expect(await health.failureCount == 0)
        #expect(await health.cooldownRemaining() == nil)
    }

    @Test("transport returns coolingDown before creating a network task")
    func transportShortCircuitsDuringCooldown() async throws {
        let clock = TestClock()
        let health = CloudNetworkHealth(now: { clock.value })
        _ = await health.recordPathFailure()
        _ = await health.recordPathFailure()
        let transport = CloudL2Transport(health: health)
        let url = try #require(URL(string: "https://example.invalid/v1/chat/completions"))
        do {
            _ = try await transport.send(url: url, body: Data(), apiKey: "test")
            Issue.record("expected coolingDown")
        } catch let failure as CloudTransportFailure {
            if case .coolingDown = failure {} else { Issue.record("wrong failure: \(failure)") }
        }
    }
}

@Suite("CloudTransportPolicySourceGuard")
struct CloudTransportPolicySourceGuardTests {
    @Test("does not inspect or override proxy configuration")
    func noProxyBypass() throws {
        let candidates = [
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("Sources/CloudAI/CloudTransport.swift"),
            URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("apple/macos/Sources/CloudAI/CloudTransport.swift")
        ]
        let sourceURL = try #require(candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }))
        let source = try String(contentsOf: sourceURL, encoding: .utf8)
        let executableSource = source.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
        #expect(source.contains("waitsForConnectivity = false"))
        for forbidden in ["connectionProxyDictionary", "proxyConfigurations", "CFNetworkCopySystemProxies"] {
            #expect(!executableSource.contains(forbidden), "transport must preserve system proxy/PAC/TUN behavior")
        }
    }
}
