import Foundation
import TranslationContracts

/// One process for all input controllers. Only the helper maps model weights.
public actor LocalTranslationService {
    public static let shared = LocalTranslationService()
    private let helperURL: URL
    private let modelURL: URL
    private var verified = false
    private var process: Process?
    private var input: FileHandle?
    private var reader: Task<Void, Never>?
    private var idle: Task<Void, Never>?
    private var pending: Pending?

    private struct Pending {
        let request: TranslationRequest
        let phase: @Sendable (TranslationProviderPhase) async -> Void
        let continuation: CheckedContinuation<TranslationResult, Error>
    }
    private struct Reply: Decodable {
        let type: String
        let requestID: UInt64
        let generation: UInt64
        let phase: String?
        let text: String?
        enum CodingKeys: String, CodingKey { case type, phase, text; case requestID = "request_id"; case generation }
    }

    public init(helperURL: URL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/LingxiTranslationHelper"),
                modelURL: URL = HYMTModelCatalog.installedURL) {
        self.helperURL = helperURL
        self.modelURL = modelURL
    }

    public func translate(_ request: TranslationRequest,
                          onPhase: @escaping @Sendable (TranslationProviderPhase) async -> Void) async throws -> TranslationResult {
        guard request.providerKind == .local, !request.source.isEmpty, request.source.unicodeScalars.count <= 4096 else {
            throw LocalTranslationError.inferenceFailed
        }
        idle?.cancel()
        idle = nil
        if !verified {
            guard FileManager.default.fileExists(atPath: modelURL.path) else { throw LocalTranslationError.modelNotInstalled }
            try await TranslationModelStore.verify(modelURL)
            verified = true
        }
        try Task.checkCancellation()
        try startIfNeeded()
        if let old = pending {
            pending = nil
            old.continuation.resume(throwing: CancellationError())
            try send(["command": "cancel"])
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending = Pending(request: request, phase: onPhase, continuation: continuation)
                do {
                    let encoded = try JSONEncoder().encode(request)
                    let object = try JSONSerialization.jsonObject(with: encoded)
                    try send(["command": "translate", "request": object, "model_path": modelURL.path])
                } catch {
                    pending = nil
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            Task { await self.cancel(requestID: request.requestID, generation: request.generation) }
        }
    }

    public func cancel(requestID: UInt64, generation: UInt64) {
        guard let current = pending, current.request.requestID == requestID, current.request.generation == generation else { return }
        pending = nil
        try? send(["command": "cancel"])
        current.continuation.resume(throwing: CancellationError())
        scheduleIdle()
    }

    public func shutdown() {
        idle?.cancel()
        idle = nil
        reader?.cancel()
        reader = nil
        try? input?.close()
        input = nil
        process?.terminate()
        process = nil
        if let current = pending { pending = nil; current.continuation.resume(throwing: LocalTranslationError.helperExited) }
    }

    private func startIfNeeded() throws {
        if process?.isRunning == true { return }
        guard FileManager.default.isExecutableFile(atPath: helperURL.path) else { throw LocalTranslationError.helperMissing }
        let child = Process()
        let commands = Pipe()
        let replies = Pipe()
        child.executableURL = helperURL
        child.arguments = []
        child.standardInput = commands
        child.standardOutput = replies
        child.standardError = FileHandle.nullDevice
        try child.run()
        process = child
        input = commands.fileHandleForWriting
        let output = replies.fileHandleForReading
        reader = Task { [weak self] in
            do {
                for try await line in output.bytes.lines {
                    guard !Task.isCancelled else { break }
                    await self?.receive(line)
                }
            } catch {}
            try? output.close()
            await self?.ended(child)
        }
    }

    private func send(_ value: [String: Any]) throws {
        guard let input else { throw LocalTranslationError.helperExited }
        let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
        guard data.count <= 131072 else { throw LocalTranslationError.inferenceFailed }
        try input.write(contentsOf: data + Data([10]))
    }

    private func receive(_ line: String) async {
        guard line.utf8.count <= 131072, let data = line.data(using: .utf8),
              let reply = try? JSONDecoder().decode(Reply.self, from: data), let current = pending,
              current.request.requestID == reply.requestID, current.request.generation == reply.generation else { return }
        if reply.type == "phase", let raw = reply.phase, let phase = TranslationProviderPhase.Phase(rawValue: raw) {
            await current.phase(.init(requestID: reply.requestID, generation: reply.generation, phase: phase))
            return
        }
        pending = nil
        if reply.type == "result", let text = reply.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           text.unicodeScalars.count <= 16384 {
            current.continuation.resume(returning: TranslationResult(request: current.request, text: text))
        } else {
            current.continuation.resume(throwing: LocalTranslationError.inferenceFailed)
        }
        scheduleIdle()
    }

    private func ended(_ child: Process) {
        guard process === child else { return }
        process = nil
        input = nil
        if let current = pending { pending = nil; current.continuation.resume(throwing: LocalTranslationError.helperExited) }
    }

    private func scheduleIdle() {
        idle?.cancel()
        idle = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
            await self?.shutdown()
        }
    }
}
