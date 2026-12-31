import Foundation
import LingxiAIShared
import Synchronization

@MainActor public struct IOSBoundedURLSessionTransport: IOSAICloudTransport {
    private let protocolClasses: [AnyClass]

    /// URLProtocol injection replaces loading, not admission or TLS policy.
    public init(protocolClasses: [AnyClass] = []) { self.protocolClasses = protocolClasses }

    public func makeOperation() async throws(IOSAIProviderError) -> any IOSAICloudOperation {
        IOSURLSessionOperation(protocolClasses: protocolClasses, responseLimit: IOSL2Codec.maximumResponseBytes)
    }

    public func makeOperation(for check: CloudServiceCheck) -> any IOSAICloudOperation {
        IOSURLSessionOperation(protocolClasses: protocolClasses, responseLimit: check.maximumBytes)
    }
}

/// Delegate buffers under a lock, not in actor-hop callbacks: queued chunks
/// cannot accumulate an unbounded response before the byte limit is enforced.
private final class IOSURLSessionOperation: NSObject, IOSAICloudOperation, URLSessionDataDelegate, @unchecked Sendable {
    private struct State {
        var bytes = Data()
        var result: Result<Data, IOSAIProviderError>?
        var continuation: CheckedContinuation<Data, any Error>?
        var session: URLSession?
        var task: URLSessionDataTask?
        var timeout: DispatchWorkItem?
    }
    private let state = Mutex(State())
    private let protocolClasses: [AnyClass]
    private let responseLimit: Int

    @MainActor init(protocolClasses: [AnyClass], responseLimit: Int) {
        self.protocolClasses = protocolClasses
        self.responseLimit = responseLimit
    }

    @MainActor func start(_ request: URLRequest, timeout: TimeInterval) throws(IOSAIProviderError) {
        guard request.httpBodyStream == nil else { throw .invalidRequest }
        guard (request.httpBody?.count ?? 0) <= IOSL2Codec.maximumBodyBytes else { throw .requestTooLarge }
        guard timeout.isFinite, timeout > 0 else { throw .deadlineExceeded }
        let budget = min(timeout, 10)
        let error: IOSAIProviderError? = state.withLock { s in
            if case .failure(let error) = s.result { return error }
            guard s.task == nil, s.result == nil else { return .busy }
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpCookieAcceptPolicy = .never
            configuration.httpShouldSetCookies = false
            configuration.httpCookieStorage = nil
            configuration.urlCache = nil
            configuration.urlCredentialStorage = nil
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            configuration.timeoutIntervalForRequest = budget
            configuration.timeoutIntervalForResource = budget
            if !protocolClasses.isEmpty { configuration.protocolClasses = protocolClasses }
            // No proxy override, trust delegate, alternate host or retry path.
            let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
            var bounded = request
            bounded.timeoutInterval = budget
            bounded.cachePolicy = .reloadIgnoringLocalCacheData
            let task = session.dataTask(with: bounded)
            let timer = DispatchWorkItem { @Sendable [weak self] in self?.finish(.failure(.deadlineExceeded)) }
            s.session = session
            s.task = task
            s.timeout = timer
            DispatchQueue.global().asyncAfter(deadline: .now() + budget, execute: timer)
            task.resume()
            return nil
        }
        if let error { throw error }
    }

    func value() async throws(IOSAIProviderError) -> Data {
        do {
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    let cached: Result<Data, IOSAIProviderError>? = state.withLock { s in
                        if let result = s.result { return result }
                        guard s.continuation == nil else { return .failure(.busy) }
                        s.continuation = continuation
                        return nil
                    }
                    if let cached { continuation.resume(with: cached.mapError { $0 as any Error }) }
                }
            } onCancel: { self.cancel() }
        } catch let error as IOSAIProviderError { throw error }
        catch { throw .transportFailure }
    }

    func cancel() { finish(.failure(.cancelled)) }

    private func finish(_ result: Result<Data, IOSAIProviderError>) {
        let cleanup = state.withLock { s -> (CheckedContinuation<Data, any Error>?, URLSession?, DispatchWorkItem?)? in
            guard s.result == nil else { return nil }
            s.result = result
            let cleanup = (s.continuation, s.session, s.timeout)
            s.continuation = nil
            s.session = nil
            s.task = nil
            s.timeout = nil
            s.bytes = Data()
            return cleanup
        }
        guard let (continuation, session, timer) = cleanup else { return }
        timer?.cancel()
        session?.invalidateAndCancel()
        continuation?.resume(with: result.mapError { $0 as any Error })
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            finish(.failure(.invalidResponse))
            return
        }
        let error: IOSAIProviderError?
        if (300..<400).contains(http.statusCode) { error = .redirectRefused }
        else if !(200..<300).contains(http.statusCode) { error = .httpStatus(http.statusCode) }
        else if response.expectedContentLength > Int64(responseLimit) { error = .responseTooLarge }
        else { error = nil }
        if let error {
            completionHandler(.cancel)
            finish(.failure(error))
        } else { completionHandler(.allow) }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let oversized = state.withLock { s in
            guard s.result == nil else { return false }
            guard data.count <= responseLimit - s.bytes.count else { return true }
            s.bytes.append(data)
            return false
        }
        if oversized { finish(.failure(.responseTooLarge)) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        if let error {
            let code = (error as? URLError)?.code
            finish(.failure(code == .cancelled ? .cancelled : code == .timedOut ? .deadlineExceeded : .transportFailure))
        } else {
            let bytes = state.withLock { $0.bytes }
            finish(.success(bytes))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
        finish(.failure(.redirectRefused))
    }
}
