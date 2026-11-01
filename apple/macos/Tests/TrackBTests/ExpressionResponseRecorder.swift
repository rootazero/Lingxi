import CryptoKit
import Foundation
import os

/// Records only synthetic response bytes, after the production gate admits a request.
/// Never records request headers, configuration or credentials. The forwarding session
/// has no protocol override, so it uses the normal URLSession network transport.
final class ExpressionResponseRecorder: URLProtocol, @unchecked Sendable {
    private static let state = OSAllocatedUnfairLock(initialState: (completed: false, response: Data?.none,
        parameters: [String: String](), hold: false, delivery: Optional<@Sendable () -> Void>.none))
    private var forwardingTask: URLSessionDataTask?
    private var session: URLSession?

    static func reset(hold: Bool = false) {
        release()
        state.withLock { $0 = (false, nil, [:], hold, nil) }
    }
    static func release() {
        let delivery = state.withLock {
            let delivery = $0.delivery
            $0.delivery = nil
            $0.hold = false
            return delivery
        }
        delivery?()
    }
    static var observation: (completed: Bool, response: Data?, parameters: [String: String]) {
        state.withLock { ($0.completed, $0.response, $0.parameters) }
    }
    static func configuration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ExpressionResponseRecorder.self]
        return config
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var forwarded = request
        if forwarded.httpBody == nil, let stream = forwarded.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var bytes = Data()
            var buffer = [UInt8](repeating: 0, count: 8192)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                bytes.append(buffer, count: count)
            }
            forwarded.httpBodyStream = nil
            forwarded.httpBody = bytes
        }
        if let body = forwarded.httpBody,
           let payload = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
            let messages = payload["messages"] as? [[String: Any]]
            let prompt = messages?.first(where: { $0["role"] as? String == "system" })?["content"] as? String
            let parameters = ["model", "temperature", "max_tokens", "enable_thinking", "reasoning_effort"].reduce(into: [String: String]()) { result, name in
                if let value = payload[name] { result[name] = String(describing: value) }
            }.merging(prompt.map { ["system_prompt_sha256": SHA256.hash(data: Data($0.utf8)).map { String(format: "%02x", $0) }.joined()] } ?? [:]) { value, _ in value }
            Self.state.withLock { $0.parameters = parameters }
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = []
        let session = URLSession(configuration: config)
        self.session = session
        forwardingTask = session.dataTask(with: forwarded) { [weak self] data, response, error in
            let deliver: @Sendable () -> Void = { [weak self] in
                guard let self else { return }
                if let response { self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed) }
                if let data { self.client?.urlProtocol(self, didLoad: data) }
                if let error { self.client?.urlProtocol(self, didFailWithError: error) }
                else { self.client?.urlProtocolDidFinishLoading(self) }
            }
            let immediate = Self.state.withLock {
                $0.completed = true
                $0.response = data
                if $0.hold { $0.delivery = deliver; return false }
                return true
            }
            if immediate { deliver() }
            session.finishTasksAndInvalidate()
        }
        forwardingTask?.resume()
    }
    override func stopLoading() { forwardingTask?.cancel(); session?.invalidateAndCancel() }
}
