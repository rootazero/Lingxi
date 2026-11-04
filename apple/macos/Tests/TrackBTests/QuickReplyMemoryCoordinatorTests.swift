// QuickReplyMemoryCoordinatorTests.swift
//
// L4 联系人记忆 × 协调器接线（全注入，无 UI、无真实网络）：
// - 默认无记忆：不写盘、请求里不带记忆；
// - 未授权：即便本地存有记忆，也不进入请求、也不产生写入；
// - 已授权：组装好的载荷原样进入 user_authorized_memory，系统提示词不变；
// - 取消 / 切焦点：不上传、不插入；
// - store + coordinator 可在完全没有 UI 的情况下测试。

import Foundation
import CloudAI
import HostSupport
import XCTest
@testable import InputController

@MainActor
final class QuickReplyMemoryCoordinatorTests: XCTestCase {
    // XCTest 的 `setUpWithError()` / `tearDown()` 是 nonisolated 的，而本类是 `@MainActor`；
    // 夹具状态显式退出 actor 隔离，才能在 setup/teardown 里安全读写。
    nonisolated(unsafe) private var tempDir: URL!
    nonisolated(unsafe) private var memoryFileURL: URL!
    nonisolated(unsafe) private var store: QuickReplyMemoryStore!
    nonisolated(unsafe) private var settingsStore: CloudAISettingsStore!
    nonisolated(unsafe) private var transport: RecordingQuickReplyTransport!
    nonisolated(unsafe) private var presenter: FakeQuickReplyPresenter!
    private var target: QuickReplyTarget? = QuickReplyTarget(bundleIdentifier: "com.example.host", clientToken: 7)
    private var clipboard = "明天下午三点开会，能来吗？"
    private var inserted: [String] = []

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuickReplyMemoryCoordinatorTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        memoryFileURL = tempDir.appendingPathComponent("quick-reply-memory.json")
        store = QuickReplyMemoryStore(fileURL: memoryFileURL)
        let configStore = LingxiConfigurationStore(fileURL: tempDir.appendingPathComponent("config.json"))
        settingsStore = CloudAISettingsStore(configStore: configStore)
        try settingsStore.save(CloudAISettings(apiKey: "test-quick-reply-key"))
        transport = RecordingQuickReplyTransport()
        presenter = FakeQuickReplyPresenter()
    }

    override func tearDown() {
        transport = nil
        presenter = nil
        settingsStore = nil
        store = nil
        try? FileManager.default.removeItem(at: tempDir)
        super.tearDown()
    }

    private func makeCoordinator() -> QuickReplyCoordinator {
        let service = CloudQuickReplyService(transport: transport, settingsStore: settingsStore!)
        return QuickReplyCoordinator(
            service: service,
            clipboardProvider: { [weak self] in self?.clipboard },
            targetProvider: { [weak self] in self?.target },
            secureProvider: { false },
            privacyAllowed: { true },
            composingProvider: { false },
            readiness: { .ready },
            inserter: { [weak self] text in
                self?.inserted.append(text)
                return true
            },
            presenter: presenter!
        )
    }

    private func userPayload(from call: RecordingQuickReplyTransport.Call) throws -> [String: Any] {
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: call.body) as? [String: Any])
        let messages = try XCTUnwrap(root["messages"] as? [[String: Any]])
        let content = try XCTUnwrap(messages[1]["content"] as? String)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(content.utf8)) as? [String: Any])
    }

    private func savedRecord(style: String = "简短礼貌",
                             background: String = "同组同事",
                             history: String = "") throws -> QuickReplyContactMemory {
        let record = QuickReplyContactMemory(id: UUID().uuidString, alias: "张同事",
                                             style: style, background: background,
                                             importedHistory: history)
        _ = try store.upsert(record)
        return try XCTUnwrap(store.load().record(id: record.id))
    }

    // MARK: - 默认无记忆

    func testDefaultHasNoMemoryAndWritesNothing() async throws {
        let coordinator = makeCoordinator()
        XCTAssertEqual(QuickReplyMemoryPayload.compose(manual: nil, record: nil), .empty)

        coordinator.begin()
        coordinator.generate(memory: "", memoryAuthorized: false)
        try await waitForCalls(1)

        let payload = try userPayload(from: transport.calls[0])
        XCTAssertTrue(payload["user_authorized_memory"] is NSNull)
        XCTAssertFalse(store.fileExists(), "默认状态下不得创建记忆文件")
    }

    // MARK: - 未授权

    func testSavedMemoryWithoutAuthorizationIsNotSentAndNotRewritten() async throws {
        let record = try savedRecord(history: "我：早\n对方：早")
        let bytesBefore = try Data(contentsOf: memoryFileURL)
        // 组装结果存在，但用户没有勾选发送授权。
        let outcome = QuickReplyMemoryPayload.compose(manual: nil, record: record)
        XCTAssertNotNil(outcome.composition)

        let coordinator = makeCoordinator()
        coordinator.begin()
        coordinator.generate(memory: "未授权内容", memoryAuthorized: false)
        try await waitForCalls(1)

        let payload = try userPayload(from: transport.calls[0])
        XCTAssertTrue(payload["user_authorized_memory"] is NSNull, "未授权不得上传记忆")
        XCTAssertEqual(try Data(contentsOf: memoryFileURL), bytesBefore, "发送流程不得改写记忆文件")
    }

    /// 记忆被禁用后，即使界面勾选了发送授权也不该拼出内容。
    func testDisabledMemoryComposesNothing() throws {
        var record = try savedRecord(history: "旧对话")
        record.enabled = false
        XCTAssertEqual(QuickReplyMemoryPayload.compose(manual: nil, record: record), .empty)
    }

    // MARK: - 已授权

    func testAuthorizedMemoryIsSentVerbatimAndSystemPromptUnchanged() async throws {
        let record = try savedRecord(history: "对方：明天见")
        let composed = try XCTUnwrap(
            QuickReplyMemoryPayload.compose(manual: nil, record: record).composition
        )

        let coordinator = makeCoordinator()
        coordinator.begin()
        coordinator.generate(memory: composed.text, memoryAuthorized: true)
        try await waitForCalls(1)

        let call = transport.calls[0]
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: call.body) as? [String: Any])
        let messages = try XCTUnwrap(root["messages"] as? [[String: Any]])
        let system = try XCTUnwrap(messages[0]["content"] as? String)
        XCTAssertEqual(system, CloudQuickReplyPrompt.system, "记忆不得改写系统提示词")
        XCTAssertFalse(system.contains(QuickReplyMemoryPayload.styleLabel))

        let payload = try userPayload(from: call)
        XCTAssertEqual(payload["user_authorized_memory"] as? String, composed.text)
        XCTAssertEqual(payload["clipboard_message"] as? String, clipboard)
    }

    /// 超过 500 字的授权记忆：协调器必须拒绝并提示，零请求、零截断。
    func testOverLimitAuthorizedMemoryIsRejectedWithoutRequest() async throws {
        let coordinator = makeCoordinator()
        coordinator.begin()
        let oversized = String(repeating: "字", count: CloudQuickReplyPolicy.maxMemoryCharacters + 1)
        coordinator.generate(memory: oversized, memoryAuthorized: true)
        try await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertEqual(transport.callCount, 0, "超限记忆不得发出请求")
        XCTAssertEqual(presenter.failures.last,
                       CloudQuickReplyError.memoryTooLong(
                           characters: oversized.count,
                           max: CloudQuickReplyPolicy.maxMemoryCharacters).errorDescription)
    }

    // MARK: - 取消 / 切焦点

    func testCancelAfterAuthorizedMemoryNeitherUploadsResultNorInserts() async throws {
        let blocking = BlockingQuickReplyTransport()
        let service = CloudQuickReplyService(transport: blocking, settingsStore: settingsStore!)
        let coordinator = QuickReplyCoordinator(
            service: service,
            clipboardProvider: { [weak self] in self?.clipboard },
            targetProvider: { [weak self] in self?.target },
            secureProvider: { false },
            privacyAllowed: { true },
            composingProvider: { false },
            readiness: { .ready },
            inserter: { [weak self] text in self?.inserted.append(text); return true },
            presenter: presenter!
        )
        let record = try savedRecord(history: "对方：明天见")
        let composed = try XCTUnwrap(
            QuickReplyMemoryPayload.compose(manual: nil, record: record).composition
        )
        coordinator.begin()
        coordinator.generate(memory: composed.text, memoryAuthorized: true)
        try await waitUntil { blocking.callCount == 1 }
        coordinator.cancel()
        blocking.complete()
        try await Task.sleep(nanoseconds: 200_000_000)

        XCTAssertTrue(presenter.replies.isEmpty, "取消后迟到结果不得展示")
        XCTAssertTrue(inserted.isEmpty)
        XCTAssertEqual(presenter.closeCount, 1)
        XCTAssertTrue(store.fileExists(), "cancel 不得删除已保存的本地记忆")
    }

    func testFocusSwitchAfterAuthorizedGenerationRejectsInsert() async throws {
        let record = try savedRecord(history: "对方：明天见")
        let composed = try XCTUnwrap(
            QuickReplyMemoryPayload.compose(manual: nil, record: record).composition
        )
        let coordinator = makeCoordinator()
        coordinator.begin()
        coordinator.generate(memory: composed.text, memoryAuthorized: true)
        try await waitForCalls(1)
        try await waitUntil { !self.presenter.replies.isEmpty }

        target = QuickReplyTarget(bundleIdentifier: "com.example.other", clientToken: 99)
        XCTAssertFalse(coordinator.confirm("好的。"))
        XCTAssertTrue(inserted.isEmpty, "切焦点后不得插入")
        XCTAssertEqual(transport.callCount, 1, "拒绝插入不重发")
    }

    // MARK: - 无 UI 也能测

    func testStoreAndCoordinatorWorkWithoutUI() throws {
        // 本测试全程不创建 NSWindow / NSApplication；只依赖注入的 store 与协调器。
        let store = try XCTUnwrap(self.store)
        let record = try savedRecord(style: "正式", background: "客户")
        XCTAssertEqual(try store.load().records.count, 1)
        XCTAssertEqual(try store.load().record(id: record.id)?.background, "客户")
        _ = makeCoordinator()
        XCTAssertEqual(transport.callCount, 0, "装配协调器不产生任何请求")
    }

    // MARK: - Helpers

    private func waitForCalls(_ count: Int) async throws {
        try await waitUntil { [transport] in (transport?.callCount ?? 0) >= count }
    }

    private func waitUntil(_ condition: @escaping @MainActor () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTFail("等待条件超时")
    }
}
