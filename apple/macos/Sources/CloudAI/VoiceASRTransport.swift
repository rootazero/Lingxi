import Foundation
import HostSupport

public struct VoiceASRTransport: Sendable {
    private let sessionConfiguration: URLSessionConfiguration
    private let remainingMilliseconds: @MainActor @Sendable () throws -> UInt64

    public init(configuration: URLSessionConfiguration = .ephemeral,
                remainingMilliseconds: @escaping @MainActor @Sendable () throws -> UInt64) {
        let session = URLSessionConfiguration.ephemeral
        session.protocolClasses = configuration.protocolClasses
        session.urlCache = nil
        session.httpCookieStorage = nil
        session.urlCredentialStorage = nil
        session.waitsForConnectivity = false
        sessionConfiguration = session
        self.remainingMilliseconds = remainingMilliseconds
    }

    public func transcribe(wav: Data, language: String?, configuration: VoiceASRConfiguration) async throws -> String {
        try Task.checkCancellation()
        guard configuration.canTranscribe, let key = configuration.apiKey,
              let target = configuration.validatedTarget, let url = URL(string: target),
              !wav.isEmpty, wav.count <= 1_920_000 + 44,
              language?.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) != true
        else { throw CloudTransportFailure.invalidResponse }
        let boundary = UUID().uuidString
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append(contentsOf: "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8)
        }
        field("model", configuration.model)
        if let language, !language.isEmpty { field("language", language) }
        body.append(contentsOf: "--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"voice.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8)
        body.append(wav)
        body.append(contentsOf: "\r\n--\(boundary)--\r\n".utf8)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        let data = try await send(request)
        struct Response: Decodable { let text: String }
        guard let result = try? JSONDecoder().decode(Response.self, from: data) else {
            throw CloudTransportFailure.invalidResponse
        }
        let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw CloudTransportFailure.invalidResponse }
        try Task.checkCancellation()
        guard try await remainingMilliseconds() > 0 else { throw CloudTransportFailure.cancelled }
        return text
    }

    // Keep the final saved-state check and resume in one main-actor turn.
    @MainActor private func send(_ request: URLRequest) async throws -> Data {
        let receiver = VoiceASRResponse()
        let session = URLSession(configuration: sessionConfiguration, delegate: receiver, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = request
        let remaining = try remainingMilliseconds()
        guard remaining > 0 else { throw CloudTransportFailure.cancelled }
        request.timeoutInterval = TimeInterval(remaining) / 1_000
        let task = session.dataTask(with: request)
        try Task.checkCancellation()
        task.resume()
        for try await data in receiver.result { return data }
        throw CloudTransportFailure.cancelled
    }
}

// URLSession serializes these callbacks on its per-request delegate queue.
private final class VoiceASRResponse: CloudNoRedirects, URLSessionDataDelegate, @unchecked Sendable {
    let result: AsyncThrowingStream<Data, Error>
    private let continuation: AsyncThrowingStream<Data, Error>.Continuation
    private let maximumBytes = 1_048_576
    private var received = Data()

    override init() {
        (result, continuation) = AsyncThrowingStream.makeStream()
        super.init()
    }

    override func urlSession(_ session: URLSession, task: URLSessionTask,
                             willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                             completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        super.urlSession(session, task: task, willPerformHTTPRedirection: response,
                         newRequest: request, completionHandler: completionHandler)
        continuation.finish(throwing: CloudTransportFailure.invalidResponse)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              response.expectedContentLength <= maximumBytes else {
            completionHandler(.cancel)
            continuation.finish(throwing: CloudTransportFailure.invalidResponse)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard data.count <= maximumBytes - received.count else {
            dataTask.cancel()
            continuation.finish(throwing: CloudTransportFailure.invalidResponse)
            return
        }
        received.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if error == nil { continuation.yield(received) }
        continuation.finish(throwing: error)
    }
}
