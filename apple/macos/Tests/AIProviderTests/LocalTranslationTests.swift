import AIProvider
import Darwin
import Foundation
import TranslationContracts
import XCTest

final class LocalTranslationTests: XCTestCase {
    func testInvalidModelIsRejectedWithoutAlteringIt() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let bytes = Data("not a model".utf8)
        try bytes.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        do { try await TranslationModelStore.verify(file); XCTFail("Invalid model admitted") }
        catch LocalTranslationError.invalidModel {}
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        XCTAssertEqual(HYMTModelCatalog.revision.count, 40)
        XCTAssertEqual(HYMTModelCatalog.sha256.count, 64)
        XCTAssertTrue(HYMTModelCatalog.downloadURL.path.contains(HYMTModelCatalog.revision))
    }

    func testMissingModelDoesNotStartHelperOrFallBackToCloud() async throws {
        let service = LocalTranslationService(helperURL: URL(fileURLWithPath: "/missing-helper"), modelURL: URL(fileURLWithPath: "/missing-model"))
        do { _ = try await service.translate(request(1, "Hello", .zh)) { _ in }; XCTFail("Missing model admitted") }
        catch LocalTranslationError.modelNotInstalled {}
        await service.shutdown()
    }

    func testActualNativeModelTranslatesBothDirections() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let model = environment["LINGXI_TEST_TRANSLATION_MODEL"], let helper = environment["LINGXI_TEST_TRANSLATION_HELPER"] else {
            throw XCTSkip("Set explicit verified model/helper paths for native model acceptance")
        }
        let service = LocalTranslationService(helperURL: URL(fileURLWithPath: helper), modelURL: URL(fileURLWithPath: model))
        let chinese = try await service.translate(request(1, "Hello", .zh)) { _ in }
        XCTAssertTrue(chinese.text.contains("你好"), chinese.text)
        let english = try await service.translate(request(2, "你好", .en)) { _ in }
        XCTAssertTrue(english.text.lowercased().contains("hello"), english.text)
        let signal = NativeReadySignal()
        let cancellationRequest = request(3, String(repeating: "Hello. ", count: 500), .zh)
        let task = Task {
            try await service.translate(cancellationRequest) { phase in
                if phase.phase == .ready { await signal.signal() }
            }
        }
        await signal.wait()
        task.cancel()
        do { _ = try await task.value; XCTFail("Cancellation admitted a result") } catch is CancellationError {}
        let afterCancel = try await service.translate(request(4, "Hello", .zh)) { _ in }
        XCTAssertTrue(afterCancel.text.contains("你好"), afterCancel.text)
        await service.shutdown()
    }

    func testActualHelperCrashFailsRequestAndNextActionRestarts() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let model = environment["LINGXI_TEST_TRANSLATION_MODEL"], let helper = environment["LINGXI_TEST_TRANSLATION_HELPER"] else {
            throw XCTSkip("Explicit verified model/helper paths are required")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let pidFile = directory.appendingPathComponent("pid")
        let wrapper = directory.appendingPathComponent("helper")
        let quotedHelper = "'" + helper.replacingOccurrences(of: "'", with: "'\\''") + "'"
        try "#!/bin/sh\nprintf '%s' \"$$\" > '\(pidFile.path)'\nexec \(quotedHelper)\n"
            .write(to: wrapper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: wrapper.path)
        let service = LocalTranslationService(helperURL: wrapper, modelURL: URL(fileURLWithPath: model))
        let signal = NativeReadySignal()
        let longRequest = request(10, String(repeating: "Hello. ", count: 500), .zh)
        let task = Task {
            try await service.translate(longRequest) { phase in
                if phase.phase == .ready { await signal.signal() }
            }
        }
        await signal.wait()
        let pid = try XCTUnwrap(Int32(String(contentsOf: pidFile, encoding: .utf8)))
        XCTAssertEqual(kill(pid, SIGKILL), 0)
        do { _ = try await task.value; XCTFail("Crashed helper returned a result") }
        catch LocalTranslationError.helperExited {}
        let result = try await service.translate(request(11, "Hello", .zh)) { _ in }
        XCTAssertTrue(result.text.contains("你好"), result.text)
        await service.shutdown()
    }

    func testActualQueuedReplyCannotMatchAnotherControllersReusedIDs() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let model = environment["LINGXI_TEST_TRANSLATION_MODEL"], let helper = environment["LINGXI_TEST_TRANSLATION_HELPER"] else {
            throw XCTSkip("Explicit verified model/helper paths are required")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let replies = directory.appendingPathComponent("replies.jsonl")
        let wrapper = directory.appendingPathComponent("helper")
        let quotedHelper = "'" + helper.replacingOccurrences(of: "'", with: "'\\''") + "'"
        // Observe the real helper's output while deliberately parking its consumer.
        try "#!/bin/sh\n\(quotedHelper) | /usr/bin/tee '\(replies.path)'\n"
            .write(to: wrapper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: wrapper.path)
        let service = LocalTranslationService(helperURL: wrapper, modelURL: URL(fileURLWithPath: model))
        let ready = NativeReadySignal()
        let release = NativeReadySignal()
        let firstRequest = request(1, "Hello", .zh)
        let secondRequest = request(1, "你好", .en)
        let first = Task {
            try await service.translate(firstRequest) { phase in
                if phase.phase == .ready {
                    await ready.signal()
                    await release.wait()
                }
            }
        }
        await ready.wait()
        let deadline = ContinuousClock.now + .seconds(20)
        while !(try String(contentsOf: replies, encoding: .utf8)).contains("\"type\":\"result\"") {
            guard ContinuousClock.now < deadline else {
                await release.signal()
                await service.shutdown()
                XCTFail("Real helper did not produce its first result")
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        // Each Rust controller owns its own ID sequence. Reuse the same ID and
        // generation for a distinct source/language while the old reply is queued.
        let second = Task { try await service.translate(secondRequest) { _ in } }
        do { _ = try await first.value; XCTFail("Replaced request returned a result") }
        catch is CancellationError {}
        await release.signal()
        do {
            let result = try await second.value
            XCTAssertTrue(result.text.lowercased().contains("hello"), result.text)
        } catch {
            await service.shutdown()
            throw error
        }
        await service.shutdown()
    }
    private func request(_ id: UInt64, _ source: String, _ language: TranslationLanguage) -> TranslationRequest {
        .init(requestID: id, generation: id, source: source, sourceRevision: id, targetToken: 1,
              targetLanguage: language, providerRevision: 1, providerKind: .local)
    }
}

private actor NativeReadySignal {
    private var ready = false
    private var continuation: CheckedContinuation<Void, Never>?

    func wait() async {
        if ready { return }
        await withCheckedContinuation { continuation = $0 }
    }

    func signal() {
        ready = true
        continuation?.resume()
        continuation = nil
    }
}
