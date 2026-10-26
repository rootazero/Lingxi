import CloudAI
import Foundation
import HostSupport
@testable import InputController
import XCTest

/// Opt-in network acceptance: real HTTPS provider, dispatcher, Rust FFI, Swift
/// overlay decoding, production panel layout and token-based selection.
/// Supply a private config snapshot containing only cloudEndpoint/cloudModel/cloudApiKey.
/// Run under the outer sandbox that denies access to the user's Lingxi directory.
@MainActor
final class LiveCloudCandidateTests: XCTestCase {
    func testLiveCloudCallbackPublishesVisibleSelectableCandidate() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["LINGXI_LIVE_CLOUD_CONFIG"] else {
            throw XCTSkip("Live cloud acceptance requires explicit opt-in")
        }
        struct Settings: Decodable {
            let cloudEndpoint: String
            let cloudModel: String
            let cloudApiKey: String
        }
        let config = try JSONDecoder().decode(Settings.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        let exactFixture = (rawKeys: "tafadexinxi", normalizedPinyin: "ta fa de xin xi",
                            committedContext: "昨晚她把", candidate: "她发的信息")
        let input = env["LINGXI_LIVE_CLOUD_INPUT"] ?? "ni"
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.cloud,
            consent: CloudL2Fixtures.consent, seed: false,
            liveSettings: .init(endpoint: config.cloudEndpoint, model: config.cloudModel, apiKey: config.cloudApiKey),
            dictionaryPath: env["LINGXI_LIVE_CLOUD_DICT"])
        defer { h.coordinator.deactivate() }
        h.type(input)
        XCTAssertFalse(h.panel.currentFrame?.candidates.isEmpty ?? true, "L1 must work before cloud response")
        h.wake()
        print("LIVE_CLOUD_DIAGNOSTIC ready=\(String(describing: h.coordinator.currentL2Config?.cloudReady)) requests=\(h.bridge.batches.flatMap(\.effects).filter { if case .l2Request = $0 { return true }; return false }.count)")
        let start = ContinuousClock.now
        while h.panel.l2Supplements.isEmpty && start.duration(to: .now) < .seconds(12) {
            try await Task.sleep(for: .milliseconds(10))
            h.clock.now += 10
        }
        XCTAssertEqual(cloudHostStubProtocol.recorded.count, 0, "Must not use URLProtocol stub")
        XCTAssertEqual(h.localL2.requests.count, 0, "Must not fall back to a local provider")
        print("LIVE_CLOUD_DIAGNOSTIC deliveries=\(h.bridge.l2Deliveries) errors=\(h.bridge.l2DeliveryErrors)")
        let candidate = try XCTUnwrap(h.panel.l2Supplements.first, "Actual cloud callback must reach production panel")
        XCTAssertFalse(candidate.isEnglish)
        XCTAssertGreaterThan(candidate.tokenID, 0, "Rust must authorize the candidate")
        if input == exactFixture.rawKeys {
            XCTAssertEqual(candidate.text, exactFixture.candidate,
                           "Exact fixture context=\(exactFixture.committedContext) pinyin=\(exactFixture.normalizedPinyin)")
        }
        let payload = try XCTUnwrap(h.panel.l2SelectionPayload(at: 0), "Candidate must actually occupy a visible layout cell")
        let before = h.client.insertions.count
        XCTAssertTrue(h.controller.selectCandidate(payload: payload))
        XCTAssertEqual(h.client.insertions.count, before + 1)
        XCTAssertEqual(h.client.insertions.last, candidate.text, "The same visible cloud candidate must commit")
        XCTAssertTrue(h.controller.selectCandidate(payload: payload))
        XCTAssertEqual(h.client.insertions.count, before + 1, "Replayed selection must not commit twice")
        print("LIVE_CLOUD_ACCEPTANCE input=\(input) candidate=\(candidate.text) token=\(candidate.tokenID) visible=true committed=true replayRejected=true")
    }
}
