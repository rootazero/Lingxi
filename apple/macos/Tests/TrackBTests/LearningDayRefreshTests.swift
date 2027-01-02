import XCTest
import HostSupport
@testable import InputController
import RustHostBridge
import RustHostBridgeFFI
import CandidatePanelController
import AppKit
import InputMethodKit

// MARK: - Mock Backend for Testing

/// Mock backend that records setLearningDay calls
private final class LearningDayMockBackend: HostBackend {
    var learningDayCalls: [UInt32] = []
    var confirmationFailure: BridgeError?
    var confirmations: [(UInt64, Bool)] = []
    var observations: [Bool] = []
    var persistCount = 0

    func finishSelection(token: UInt64, accepted: Bool) throws -> UInt32 {
        confirmations.append((token, accepted))
        if let confirmationFailure { throw confirmationFailure }
        return accepted && confirmations.count == 10 ? 1 : 0
    }

    func observeExpressionOutput(receiptID: UInt64, generation: UInt64, fieldScope: UInt64,
                                 nowMs: UInt64, verified: Bool) throws {
        observations.append(verified)
    }
    
    func setLearningDay(_ day: UInt32) throws {
        learningDayCalls.append(day)
    }
    
    func setLearningEnabled(_ enabled: Bool) {}
    func destroy() {}
    
    var frame: FrameSnapshot {
        FrameSnapshot(generation: 1, sessionId: 0, preedit: [], candidates: [], commit: nil,
            hasMore: false, truncated: false, persistHint: 0, error: nil)
    }
    func process(_ event: SemanticEvent) throws -> FrameSnapshot { frame }
    func persist() throws { persistCount += 1 }
    func maintain(nowMs: UInt64) throws -> FrameSnapshot { frame }
    func querySlice(expectedGeneration: UInt64, start: UInt32, limit: UInt32) throws -> CandidateSliceSnapshot {
        CandidateSliceSnapshot(generation: 1, sessionId: 0, total: 0, actualStart: 0, items: [], hasMore: false)
    }
    func setView(expectedGeneration: UInt64, start: UInt32, highlight: UInt32) throws -> FrameSnapshot { frame }
}

/// Throwing backend for retry tests
private final class ThrowingLearningBackend: HostBackend {
    var callCount = 0
    var shouldThrow = true
    
    func setLearningDay(_ day: UInt32) throws {
        callCount += 1
        if shouldThrow {
            throw BridgeError(status: 1, stage: 0, detail: "Simulated failure")
        }
    }
    
    func setLearningEnabled(_ enabled: Bool) {}
    func destroy() {}
    
    var frame: FrameSnapshot {
        FrameSnapshot(generation: 1, sessionId: 0, preedit: [], candidates: [], commit: nil,
            hasMore: false, truncated: false, persistHint: 0, error: nil)
    }
    func process(_ event: SemanticEvent) throws -> FrameSnapshot { frame }
    func persist() throws {}
    func maintain(nowMs: UInt64) throws -> FrameSnapshot { frame }
    func querySlice(expectedGeneration: UInt64, start: UInt32, limit: UInt32) throws -> CandidateSliceSnapshot {
        CandidateSliceSnapshot(generation: 1, sessionId: 0, total: 0, actualStart: 0, items: [], hasMore: false)
    }
    func setView(expectedGeneration: UInt64, start: UInt32, highlight: UInt32) throws -> FrameSnapshot { frame }
}

/// Learning day UTC injection tests via real activateServer lifecycle
@MainActor
final class LearningDayRefreshTests: XCTestCase {
    
    func testTenthConfirmedSelectionPersistsBeforeTheNextKey() throws {
        let backend = LearningDayMockBackend()
        let harness = try InputControllerTestHarness(test: self, backend: backend)
        for count: UInt64 in 1...11 {
            let frame = FrameSnapshot(generation: count, sessionId: 0, preedit: [], candidates: [], commit: "你",
                                      selectionToken: count, hasMore: false, truncated: false, persistHint: 0, error: nil)
            _ = harness.controller.apply(frame: frame, client: harness.client)
            XCTAssertEqual(backend.confirmations.count, Int(count))
            XCTAssertEqual(backend.confirmations.last?.1, true)
            XCTAssertEqual(backend.persistCount, count < 10 ? 0 : 1, "commit \(count)")
        }
    }

    func testFailedSelectionConfirmationDoesNotObserveOrPersistTheWrite() throws {
        for status in [BridgeStatus.staleResult, BridgeStatus.internalError] {
            let backend = LearningDayMockBackend()
            backend.confirmationFailure = BridgeError(status: status, stage: BridgeStage.event, detail: "failed")
            let harness = try InputControllerTestHarness(test: self, backend: backend)
            let frame = FrameSnapshot(generation: 2, sessionId: 0, preedit: [], candidates: [], commit: "你",
                                      selectionToken: 7, hasMore: false, truncated: false, persistHint: 1, error: nil)
            let receipt = harness.controller.apply(frame: frame, client: harness.client)
            XCTAssertEqual(harness.client.document, "你")
            XCTAssertEqual(backend.confirmations.map(\.0), [7])
            XCTAssertEqual(backend.confirmations.map(\.1), [true])
            XCTAssertNil(receipt)
            XCTAssertTrue(backend.observations.isEmpty)
            XCTAssertEqual(backend.persistCount, 0)
        }
    }

    /// Test that activateServer injects learning day via production path
    func testActivateServerInjectsLearningDay() throws {
        let backend = LearningDayMockBackend()
        let harness = try InputControllerTestHarness(test: self, backend: backend)
        
        // Call activateServer (production path)
        harness.controller.activateServer(harness.client)
        
        // Verify backend received a call
        XCTAssertEqual(backend.learningDayCalls.count, 1, "activateServer should inject learning day")
        XCTAssertNotNil(harness.controller.learningDayCache, "Cache should be initialized")
        
        let day = backend.learningDayCalls.first!
        // Current UTC day should be > 20000 (year 2024+)
        XCTAssertGreaterThan(day, 20000, "Current day should be reasonable")
    }
    
    /// Test that learning day refreshes after UTC midnight via manual date injection
    func testLearningDayRefreshesAfterMidnight() throws {
        let backend = LearningDayMockBackend()
        let harness = try InputControllerTestHarness(test: self, backend: backend)
        
        // First call at day 100
        let day100 = Date(timeIntervalSince1970: 100 * 86400)
        harness.controller.updateLearningDayIfNeeded(now: day100)
        
        XCTAssertEqual(backend.learningDayCalls.last, 100)
        XCTAssertEqual(backend.learningDayCalls.count, 1, "Should have one call")
        
        // Second call at same day (before nextRefresh) — no new call
        harness.controller.updateLearningDayIfNeeded(now: day100.addingTimeInterval(1000))
        XCTAssertEqual(backend.learningDayCalls.count, 1, "Cache should prevent redundant call")
        
        // Third call after midnight at day 101
        let day101 = Date(timeIntervalSince1970: 101 * 86400 + 1)
        harness.controller.updateLearningDayIfNeeded(now: day101)
        
        XCTAssertEqual(backend.learningDayCalls.last, 101, "Should refresh to day 101")
        XCTAssertEqual(backend.learningDayCalls.count, 2, "Should have two calls total")
    }
    
    /// Test that cache respects expiration without redundant bridge calls
    func testCacheRespectsExpiration() throws {
        let backend = LearningDayMockBackend()
        let harness = try InputControllerTestHarness(test: self, backend: backend)
        
        let day50 = Date(timeIntervalSince1970: 50 * 86400)
        harness.controller.updateLearningDayIfNeeded(now: day50)
        
        XCTAssertEqual(backend.learningDayCalls.count, 1)
        XCTAssertEqual(backend.learningDayCalls.last, 50)
        
        // Same day, cache still valid — no new call
        harness.controller.updateLearningDayIfNeeded(now: day50.addingTimeInterval(3600))
        XCTAssertEqual(backend.learningDayCalls.count, 1, "Cache should prevent redundant calls")
        
        // Jump to day 75, cache expired — new call
        let day75 = Date(timeIntervalSince1970: 75 * 86400)
        harness.controller.updateLearningDayIfNeeded(now: day75)
        XCTAssertEqual(backend.learningDayCalls.count, 2, "Should call after cache expires")
        XCTAssertEqual(backend.learningDayCalls.last, 75)
    }
    
    /// Test that UTC day calculation is correct (seconds / 86400)
    func testUTCDayCalculation() throws {
        let backend = LearningDayMockBackend()
        let harness = try InputControllerTestHarness(test: self, backend: backend)
        
        // Day 1: 86400 seconds
        let day1 = Date(timeIntervalSince1970: 86400)
        harness.controller.updateLearningDayIfNeeded(now: day1)
        XCTAssertEqual(backend.learningDayCalls.last, 1)
        
        // Day 20000: 20000 * 86400 seconds
        let day20000 = Date(timeIntervalSince1970: 20000 * 86400)
        harness.controller.updateLearningDayIfNeeded(now: day20000)
        XCTAssertEqual(backend.learningDayCalls.last, 20000)
    }
    
    /// Test that learning day is independent of statistics day (local timezone)
    func testLearningDayIndependentOfStatisticsDay() throws {
        let backend = LearningDayMockBackend()
        let harness = try InputControllerTestHarness(test: self, backend: backend)
        
        // UTC noon on day 1000
        let utcNoon = Date(timeIntervalSince1970: 1000 * 86400 + 43200)
        harness.controller.updateLearningDayIfNeeded(now: utcNoon)
        
        XCTAssertEqual(backend.learningDayCalls.last, 1000, "Learning day must be UTC ordinal")
    }
    
    /// Test that bridge failure prevents caching and allows retry
    func testBridgeFailureRetriesOnNextEvent() throws {
        let backend = ThrowingLearningBackend()
        let harness = try InputControllerTestHarness(test: self, backend: backend)
        
        let day100 = Date(timeIntervalSince1970: 100 * 86400)
        
        // First attempt fails
        harness.controller.updateLearningDayIfNeeded(now: day100)
        XCTAssertEqual(backend.callCount, 1, "Should attempt call")
        XCTAssertNil(harness.controller.learningDayCache, "Should not cache on failure")
        
        // Second attempt fails
        harness.controller.updateLearningDayIfNeeded(now: day100.addingTimeInterval(1000))
        XCTAssertEqual(backend.callCount, 2, "Should retry")
        XCTAssertNil(harness.controller.learningDayCache, "Should not cache on failure")
        
        // Third attempt succeeds
        backend.shouldThrow = false
        harness.controller.updateLearningDayIfNeeded(now: day100.addingTimeInterval(2000))
        XCTAssertEqual(backend.callCount, 3, "Should attempt again")
        XCTAssertEqual(harness.controller.learningDayCache?.day, 100, "Should cache on success")
        
        // Fourth attempt uses cache
        harness.controller.updateLearningDayIfNeeded(now: day100.addingTimeInterval(3000))
        XCTAssertEqual(backend.callCount, 3, "Should not retry after success")
    }
}

// MARK: - Configuration decoder tests

/// Config decoder tests for selection threshold default and validation
final class LearningConfigDecoderTests: XCTestCase {
    
    /// Test that absent selection_threshold key defaults to 2
    func testSelectionThresholdAbsentDefaultsTo2() throws {
        let json = """
        {
            "page_size": 9
        }
        """
        let decoder = JSONDecoder()
        let config = try decoder.decode(LingxiConfiguration.self, from: json.data(using: .utf8)!)
        
        XCTAssertEqual(LingxiConfiguration.default.selectionThreshold, 2)
        XCTAssertEqual(config.selectionThreshold, 2, "Absent selection_threshold should default to 2")
    }
    
    /// Test that explicit selection_threshold values 0 (off) through 4 are preserved
    func testSelectionThresholdExplicitValuesPreserved() throws {
        for value in [0, 1, 2, 3, 4] {
            let json = """
            {
                "page_size": 9,
                "selection_threshold": \(value)
            }
            """
            let decoder = JSONDecoder()
            let config = try decoder.decode(LingxiConfiguration.self, from: json.data(using: .utf8)!)
            
            XCTAssertEqual(config.selectionThreshold, value, "Value \(value) should be preserved")
            
            let encoder = JSONEncoder()
            let encoded = try encoder.encode(config)
            let decoded = try decoder.decode(LingxiConfiguration.self, from: encoded)
            
            XCTAssertEqual(decoded.selectionThreshold, value, "Value \(value) should survive round-trip")
        }
    }
    
    /// Test that invalid selection_threshold values fall back to default 2
    func testSelectionThresholdInvalidValuesFallBackTo2() throws {
        for invalidValue in [5, 10, -1, 999] {
            let json = """
            {
                "page_size": 9,
                "selection_threshold": \(invalidValue)
            }
            """
            let decoder = JSONDecoder()
            let config = try decoder.decode(LingxiConfiguration.self, from: json.data(using: .utf8)!)
            
            XCTAssertEqual(config.selectionThreshold, 2, "Invalid value \(invalidValue) should fall back to 2")
        }
    }
    
    /// Test that no persistent runtime clock or correction fields exist
    func testNoPersistedRuntimeClockOrCorrectionFields() throws {
        let json = """
        {
            "page_size": 9,
            "selection_threshold": 2
        }
        """
        let decoder = JSONDecoder()
        let config = try decoder.decode(LingxiConfiguration.self, from: json.data(using: .utf8)!)
        
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        let encoded = try encoder.encode(config)
        let encodedString = String(data: encoded, encoding: .utf8)!
        
        XCTAssertFalse(encodedString.contains("learning_day"), "No persisted learning_day field")
        XCTAssertFalse(encodedString.contains("learningDay"), "No persisted learningDay field")
    }
}

// MARK: - Test Helpers

/// Test harness for InputController with isolated config store
@MainActor
final class InputControllerTestHarness {
    let controller: InputController
    let panel: CandidatePanelController
    fileprivate let client: TestIMKTextInput
    private let configStore: LingxiConfigurationStore
    
    init(test: XCTestCase, backend: HostBackend? = nil) throws {
        // Create isolated temporary config store
        let tempConfigDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lingxi-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempConfigDir, withIntermediateDirectories: true)
        test.addTeardownBlock { try? FileManager.default.removeItem(at: tempConfigDir) }
        
        let configPath = tempConfigDir.appendingPathComponent("config.json")
        self.configStore = LingxiConfigurationStore(fileURL: configPath)
        
        // Create panel
        self.panel = CandidatePanelController()
        
        // Create client
        self.client = TestIMKTextInput()
        
        // Create temporary learn directory
        let learn = tempConfigDir.appendingPathComponent("learn")
        try FileManager.default.createDirectory(at: learn, withIntermediateDirectories: true)
        
        let config = HostConfig(
            dictPath: "/unused",
            learnDir: learn.path,
            pageSize: 45,
            scheme: HostConfig.schemeQuanpin
        )
        
        // Create bridge with backend
        let backendInstance = backend ?? LearningDayMockBackend()
        let bridge = RustHostBridge(
            config: config,
            queue: HostExecutionContext.shared.queue,
            backend: backendInstance
        )
        
        // Create controller with test-only init
        self.controller = InputController(bridge: bridge, panel: panel, client: client, configStore: configStore)
    }
}

/// Minimal IMKTextInput for testing
private class TestIMKTextInput: NSObject, IMKTextInput {
    private(set) var document = ""
    private(set) var caret = 0
    
    func insertText(_ string: Any!, replacementRange: NSRange) {
        let text = string as? String ?? ""
        let ns = NSMutableString(string: document)
        ns.insert(text, at: caret)
        document = ns as String
        caret += (text as NSString).length
    }
    func setMarkedText(_ string: Any!, selectionRange: NSRange, replacementRange: NSRange) {}
    func selectedRange() -> NSRange { NSRange(location: caret, length: 0) }
    func markedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }
    func attributedSubstring(from range: NSRange) -> NSAttributedString! {
        let ns = document as NSString
        guard range.location != NSNotFound, NSMaxRange(range) <= ns.length else { return nil }
        return NSAttributedString(string: ns.substring(with: range))
    }
    func length() -> Int { (document as NSString).length }
    func characterIndex(for point: NSPoint, tracking mappingMode: IMKLocationToOffsetMappingMode,
                        inMarkedRange: UnsafeMutablePointer<ObjCBool>!) -> Int { NSNotFound }
    func attributes(forCharacterIndex index: Int, lineHeightRectangle lineRect: NSRectPointer!) -> [AnyHashable: Any]! {
        lineRect?.pointee = NSRect(x: 100, y: 100, width: 1, height: 20); return [:]
    }
    func validAttributesForMarkedText() -> [Any]! { [] }
    func overrideKeyboard(withKeyboardNamed keyboardUniqueName: String!) {}
    func selectMode(_ modeIdentifier: String!) {}
    func supportsUnicode() -> Bool { true }
    func bundleIdentifier() -> String! { "com.lingxi.test.learningday" }
    func windowLevel() -> CGWindowLevel { 0 }
    func supportsProperty(_ property: TSMDocumentPropertyTag) -> Bool { false }
    func uniqueClientIdentifierString() -> String! { "learningday-test" }
    func string(from range: NSRange, actualRange: NSRangePointer!) -> String! { "" }
    func firstRect(forCharacterRange aRange: NSRange, actualRange: NSRangePointer!) -> NSRect { .zero }
}
