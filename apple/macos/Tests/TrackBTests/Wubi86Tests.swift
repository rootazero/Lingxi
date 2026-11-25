import HostSupport
@testable import InputController
import RustHostBridge
import XCTest

final class Wubi86Tests: XCTestCase {
    func testOrdinaryPunctuationChoosesRawCommitInWubi() {
        guard case .enter = InputController.punctuationCommitEvent(wubi: true, nowMs: 1) else {
            return XCTFail("Wubi punctuation must not select a candidate")
        }
        guard case .space = InputController.punctuationCommitEvent(wubi: false, nowMs: 1) else {
            return XCTFail("Phonetic punctuation must retain the existing selection path")
        }
    }

    func testRuntimeActivationWaitsForCleanBoundaryButTableLossDoesNot() {
        func target(preferred: Bool = true, active: Bool = false, ready: Bool = true, idle: Bool = true) -> UInt32? {
            InputController.wubiTransitionTarget(preferred: preferred, active: active, ready: ready,
                                                 idle: idle, phonetic: HostConfig.schemeXiaohe)
        }
        XCTAssertNil(target(idle: false))
        XCTAssertNil(target(ready: false))
        XCTAssertEqual(target(), HostConfig.schemeWubi86)
        XCTAssertNil(target(active: true))
        XCTAssertNil(target(preferred: false, active: true, idle: false))
        XCTAssertEqual(target(preferred: false, active: true), HostConfig.schemeXiaohe)
        XCTAssertEqual(target(active: true, ready: false, idle: false), HostConfig.schemeXiaohe)
    }

    @MainActor
    func testWubiBoundaryCancelsPlatformWakeAndRejectsLateProviderResult() throws {
        let timerHarness = try TrackBHarness(test: self, continuation: false)
        try timerHarness.type("ni")
        XCTAssertFalse(timerHarness.timers.pending.isEmpty)
        let staleWake = try XCTUnwrap(timerHarness.timers.pending.first)
        timerHarness.coordinator.inputSchemeBoundary()
        XCTAssertTrue(timerHarness.timers.pending.isEmpty)
        timerHarness.coordinator.inputSchemeBoundary()
        timerHarness.coordinator.activate(session: 1, activation: 4, client: 3,
                                          config: TrackBConfig(localEnabled: true, continuationEnabled: false),
                                          secure: false)
        staleWake()
        timerHarness.timers.fireAll()
        XCTAssertTrue(timerHarness.provider.ranks.isEmpty)

        let providerHarness = try TrackBHarness(test: self, continuation: false)
        try providerHarness.type("ni")
        let request = try providerHarness.wakeRank()
        providerHarness.coordinator.inputSchemeBoundary()
        XCTAssertTrue(providerHarness.provider.cancels.contains(request.stamp))
        providerHarness.coordinator.inputSchemeBoundary()
        providerHarness.coordinator.activate(session: 1, activation: 4, client: 3,
                                             config: TrackBConfig(localEnabled: true, continuationEnabled: false),
                                             secure: false)
        providerHarness.succeed(request, order: [])
        XCTAssertNil(providerHarness.coordinator.ready)
        XCTAssertTrue(providerHarness.publisher.published.isEmpty)
    }

    @MainActor
    func testMissingWubiBootstrapsPrecisePhoneticFallback() {
        var config = LingxiConfiguration()
        config.inputScheme = "wubi"
        config.lastSuccessfulNonWubiScheme = "xiaohe"
        XCTAssertEqual(InputController.initialSchemeCode(for: config), HostConfig.schemeXiaohe)
        XCTAssertEqual(config.inputMethod, .wubi)
    }
}
