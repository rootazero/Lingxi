import Foundation
import HostSupport
import Synchronization
import Testing
@testable import CloudAI

private final class ASRProtocol: URLProtocol {
    struct Response: Sendable {
        var status = 200
        var data = Data(#"{"text":" 测试终稿 "}"#.utf8)
        var hold = false
        var requests: [URLRequest] = []
        var body = Data()
        var stopped = false
    }
    static let state = Mutex(Response())
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                data.append(contentsOf: buffer.prefix(count))
            }
        }
        let reply = Self.state.withLock {
            $0.requests.append(request)
            $0.body = data
            return $0
        }
        guard !reply.hold else { return }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: nil,
                                       headerFields: ["Location": "https://other.example/"])!
        if reply.status == 307 {
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: "https://other.example/")!),
                                redirectResponse: response)
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { Self.state.withLock { $0.stopped = true } }
}

@Suite(.serialized) @MainActor
struct VoiceASRTransportTests {
    let endpoint = "https://audio.example/v1/audio/transcriptions/?team=a%2Fb"
    private func send(language: String? = "zh", granted: Bool = true,
                      budget: @escaping @MainActor @Sendable () throws -> UInt64 = { 20_000 }) async throws -> String {
        var config = LingxiConfiguration.default
        try config.updateVoiceASR(endpoint: endpoint, model: "test-model", key: .set("audio-key"))
        try config.voiceASR?.setConsent(granted: granted)
        let session = URLSessionConfiguration.ephemeral
        session.protocolClasses = [ASRProtocol.self]
        return try await VoiceASRTransport(configuration: session, remainingMilliseconds: budget)
            .transcribe(wav: Data("RIFF-fixture".utf8), language: language, configuration: #require(config.voiceASR))
    }

    @Test func exactMultipartAndDestination() async throws {
        for language in ["zh", nil] {
            ASRProtocol.state.withLock { $0 = .init() }
            let text = try await send(language: language)
            #expect(text == "测试终稿")
            let reply = ASRProtocol.state.withLock { $0 }
            #expect(reply.requests.count == 1)
            let request = try #require(reply.requests.first)
            #expect(request.url?.absoluteString == endpoint)
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer audio-key")
            let contentType = try #require(request.value(forHTTPHeaderField: "Content-Type"))
            let prefix = "multipart/form-data; boundary="
            try #require(contentType.hasPrefix(prefix))
            let boundary = "--" + contentType.dropFirst(prefix.count)
            let body = String(decoding: reply.body, as: UTF8.self)
            let parts = body.components(separatedBy: String(boundary))
            #expect(parts.first == "" && parts.last == "--\r\n")
            #expect(parts.count == (language == nil ? 4 : 5))
            #expect(parts.contains("\r\nContent-Disposition: form-data; name=\"file\"; filename=\"voice.wav\"\r\nContent-Type: audio/wav\r\n\r\nRIFF-fixture\r\n"))
            #expect(parts.contains("\r\nContent-Disposition: form-data; name=\"model\"\r\n\r\ntest-model\r\n"))
            if language != nil { #expect(parts.contains("\r\nContent-Disposition: form-data; name=\"language\"\r\n\r\nzh\r\n")) }
        }
    }

    @Test func redirectAndLateResponseAreRejected() async throws {
        for status in [307, 401, 429, 503] {
            ASRProtocol.state.withLock { $0 = .init(status: status) }
            await #expect(throws: (any Error).self) { try await send() }
            #expect(ASRProtocol.state.withLock { $0.requests.count } == 1)
        }
        ASRProtocol.state.withLock { $0 = .init() }
        var calls = 0
        await #expect(throws: (any Error).self) {
            try await send { calls += 1; return calls == 1 ? 5_000 : 0 }
        }
        #expect(ASRProtocol.state.withLock { $0.requests.count } == 1)
    }

    @Test func invalidAndOversizedPayloadsFailClosed() async throws {
        for invalid in ["", "garbage", #"{"text":"  "}"#, #"{"text":123}"#,
                        #"{"text":"final"}"# + String(repeating: " ", count: 1_048_576)] {
            ASRProtocol.state.withLock { $0 = .init(data: Data(invalid.utf8)) }
            await #expect(throws: (any Error).self) { try await send() }
            #expect(ASRProtocol.state.withLock { $0.requests.count } == 1)
        }
    }

    @Test func vetoAndCancellation() async throws {
        ASRProtocol.state.withLock { $0 = .init(hold: true) }
        await #expect(throws: (any Error).self) { try await send(granted: false) }
        await #expect(throws: (any Error).self) { try await send { 0 } }
        await #expect(throws: (any Error).self) { try await send(language: "en\r\nother") }
        let cancelled = Task { try await send() }
        cancelled.cancel()
        await #expect(throws: (any Error).self) { try await cancelled.value }
        #expect(ASRProtocol.state.withLock { $0.requests.isEmpty })
        let pending = Task { try await send() }
        defer { pending.cancel() }
        for _ in 0..<500 where ASRProtocol.state.withLock({ $0.requests.isEmpty }) { try await Task.sleep(for: .milliseconds(2)) }
        pending.cancel()
        await #expect(throws: (any Error).self) { try await pending.value }
        for _ in 0..<500 where !ASRProtocol.state.withLock({ $0.stopped }) { try await Task.sleep(for: .milliseconds(2)) }
        #expect(ASRProtocol.state.withLock { $0.requests.count == 1 && $0.stopped })
    }
}
