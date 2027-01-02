import Darwin
import Foundation
import Synchronization

/// One helper, one take. The host assigns VoiceTake only after preparation, so
/// reserve the wire UUID at handshake and keep it for every subsequent frame.
actor VoiceHelperChannel {
    enum Kind: UInt8 { case prepare = 1, audio, end, cancel, ready, preview, final, error }
    static let limit = 65_536
    private let wireID = withUnsafeBytes(of: UUID().uuid) { Data($0) }
    // Distinct input controllers can prepare concurrently. Reserve the slot only
    // across spawn, never hold a lock during model loading or pipe I/O.
    private static let active = Mutex<Process?>(nil)
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var closed = false
    private let failure = SpeechFailure.recognition(reason: "local_helper_failed")

    init(executable: URL) throws {
        process.executableURL = executable
        process.environment = [:]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        for fd in [input.fileHandleForWriting.fileDescriptor, output.fileHandleForReading.fileDescriptor] {
            guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1, fcntl(fd, F_SETNOSIGPIPE, 1) != -1 else { throw failure }
        }
        try Self.active.withLock { active in
            guard active?.isRunning != true else { throw SpeechFailure.modelUnavailable }
            try process.run()
            active = process
        }
    }

    deinit {
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }

    private func frame(_ kind: Kind, _ payload: Data) -> Data {
        var data = withUnsafeBytes(of: UInt32(payload.count).bigEndian) { Data($0) }
        data.append(1)
        data.append(kind.rawValue)
        data.append(wireID)
        data.append(payload)
        return data
    }

    func exchange(_ kind: Kind, _ payload: Data = Data(), expecting response: Kind) async throws -> String {
        guard !closed, payload.count <= Self.limit else { throw failure }
        let deadline = ContinuousClock.now.advanced(by: kind == .prepare ? .seconds(8) : .seconds(2))
        var request = frame(kind, payload)
        try await transfer(&request, writing: true, deadline: deadline)
        var header = Data(count: 22)
        try await transfer(&header, writing: false, deadline: deadline)
        let length = Int(header.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) })
        guard length <= Self.limit, header[4] == 1, header[5] == response.rawValue,
              header.suffix(16) == wireID, response != .ready || length == 0 else { throw failure }
        var body = Data(count: length)
        try await transfer(&body, writing: false, deadline: deadline)
        guard let text = String(data: body, encoding: .utf8), !text.contains("\0") else { throw failure }
        return text
    }

    private func transfer(_ data: inout Data, writing: Bool, deadline: ContinuousClock.Instant) async throws {
        let fd = writing ? input.fileHandleForWriting.fileDescriptor : output.fileHandleForReading.fileDescriptor
        var offset = 0
        while offset < data.count {
            try Task.checkCancellation()
            guard !closed, ContinuousClock.now < deadline else { throw failure }
            let count = data.withUnsafeMutableBytes { bytes in
                let address = bytes.baseAddress!.advanced(by: offset)
                return writing ? Darwin.write(fd, address, bytes.count - offset) : Darwin.read(fd, address, bytes.count - offset)
            }
            if count > 0 {
                offset += count
            } else if count == -1, errno == EAGAIN || errno == EINTR {
                try await Task.sleep(for: .milliseconds(2))
            } else {
                throw failure
            }
        }
    }

    func close(cancel: Bool) async {
        guard !closed else { return }
        closed = true
        if cancel && process.isRunning {
            let fd = input.fileHandleForWriting.fileDescriptor
            _ = frame(.cancel, Data()).withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        }
        try? input.fileHandleForWriting.close()
        try? output.fileHandleForReading.close()
        for _ in 0..<10 where process.isRunning && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(5))
        }
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
            for _ in 0..<20 where process.isRunning && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        Self.active.withLock { active in
            if active === process, !process.isRunning { active = nil }
        }
    }
}
