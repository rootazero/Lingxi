import LearningTestSupport
import XCTest
import LingxiDictionaryStorage
@testable import HostSupport

@MainActor
final class DictionaryUpdateCoordinatorTests: XCTestCase {
    func testOptionalChangesReloadHostsOnlyAtTheSafeBoundary() async throws {
        let harness = try DictionaryChannelHarness()
        defer { harness.remove() }
        try harness.install(releaseID: nil)
        let coordinator = DictionaryUpdateCoordinator()
        var safe = false
        var reloads = 0
        coordinator.canActivate = { safe }
        coordinator.didActivate = { reloads += 1 }
        harness.start(coordinator, channel: nil)
        func phase() -> String {
            String(describing: coordinator.snapshot?.optionalResources.first { $0.id == "moqi" }?.phase)
        }

        coordinator.downloadOptional("moqi")
        try await waitUntil("moqi installed") { await coordinator.poll(); return phase().contains("installed") }
        XCTAssertEqual(reloads, 0, "a composing host must not reload")

        safe = true
        try await waitUntil("deferred reload") { await coordinator.poll(); return reloads == 1 }

        // Neither a repeated download nor an unknown ID changes anything.
        coordinator.downloadOptional("moqi")
        coordinator.downloadOptional("no-such-table")
        try await waitUntil("unknown ID reported") {
            await coordinator.poll()
            return coordinator.snapshot?.message?.contains("no-such-table") == true
        }
        coordinator.removeOptional("moqi", activeIDs: ["moqi"])
        try await waitUntil("removal refused") { coordinator.errorMessage != nil }
        await coordinator.poll()
        XCTAssertEqual(reloads, 1)

        coordinator.removeOptional("moqi", activeIDs: [])
        try await waitUntil("removal reload") { reloads == 2 }
        XCTAssertNil(coordinator.errorMessage)
    }

    func testActivationAndRollbackWaitForAnOptionalDownload() async throws {
        let harness = try DictionaryChannelHarness()
        defer { harness.remove() }
        let oldID = "2026.11.12.1"
        try harness.install(releaseID: oldID)
        let coordinator = DictionaryUpdateCoordinator()
        var safe = false
        coordinator.canActivate = { safe }
        harness.start(coordinator, channel: harness.channel)
        try await waitUntil("update offered") {
            await coordinator.poll()
            return coordinator.snapshot?.availableReleaseID == harness.publishedID
        }
        coordinator.install(dropping: [])
        try await waitUntil("update prepared") {
            await coordinator.poll()
            return coordinator.snapshot?.phase == .readyToActivate
        }

        try harness.hold("moqi.tsv")
        coordinator.downloadOptional("moqi")
        try await harness.waitForRequest("moqi.tsv")
        safe = true
        for _ in 0..<3 { await coordinator.poll() }
        XCTAssertEqual(try harness.activeReleaseID(), oldID)
        XCTAssertNil(coordinator.errorMessage)

        harness.unhold("moqi.tsv")
        try await waitUntil("prepared release activated") {
            await coordinator.poll()
            return try harness.activeReleaseID() == harness.publishedID
        }

        try harness.hold("wanxiang.tsv")
        coordinator.downloadOptional("wanxiang")
        try await harness.waitForRequest("wanxiang.tsv")
        coordinator.rollback()
        for _ in 0..<3 { await coordinator.poll() }
        XCTAssertEqual(try harness.activeReleaseID(), harness.publishedID)
        XCTAssertNil(coordinator.errorMessage)

        harness.unhold("wanxiang.tsv")
        try await waitUntil("requested rollback") {
            await coordinator.poll()
            return try harness.activeReleaseID() == oldID
        }
        XCTAssertNil(coordinator.errorMessage)
    }

    func testARefusalFromADownloadStartedAfterTheSnapshotIsSilentAndRetried() async throws {
        let harness = try DictionaryChannelHarness()
        defer { harness.remove() }
        let oldID = "2026.11.12.1"
        try harness.install(releaseID: oldID)
        let coordinator = DictionaryUpdateCoordinator()
        var safe = false
        coordinator.canActivate = { safe }
        harness.start(coordinator, channel: harness.channel)
        try await waitUntil("update offered") {
            await coordinator.poll()
            return coordinator.snapshot?.availableReleaseID == harness.publishedID
        }
        coordinator.install(dropping: [])
        try await waitUntil("update prepared") {
            await coordinator.poll()
            return coordinator.snapshot?.phase == .readyToActivate
        }
        /// The next state change finds a download that started after its snapshot.
        func downloadBeforeNextStateChange(_ id: String) throws {
            try harness.hold("\(id).tsv")
            var started = false
            coordinator.willChangeState = {
                guard !started else { return }
                started = true
                coordinator.downloadOptional(id)
                try? await harness.waitForRequest("\(id).tsv")
            }
        }
        /// Runs until the refused poll has finished.
        func refused(_ id: String) async throws {
            try await waitUntil("refusal of \(id)") {
                await coordinator.poll()
                return harness.requested("\(id).tsv") && !coordinator.polling
            }
        }

        try downloadBeforeNextStateChange("moqi")
        safe = true
        try await refused("moqi")
        XCTAssertEqual(try harness.activeReleaseID(), oldID)
        XCTAssertNil(coordinator.errorMessage)
        harness.unhold("moqi.tsv")
        try await waitUntil("prepared release activated") {
            await coordinator.poll()
            return try harness.activeReleaseID() == harness.publishedID
        }

        try await waitUntil("idle") { !coordinator.polling }
        try downloadBeforeNextStateChange("wanxiang")
        coordinator.rollback()
        try await refused("wanxiang")
        XCTAssertEqual(try harness.activeReleaseID(), harness.publishedID)
        XCTAssertNil(coordinator.errorMessage)
        harness.unhold("wanxiang.tsv")
        try await waitUntil("requested rollback") {
            await coordinator.poll()
            return try harness.activeReleaseID() == oldID
        }
        XCTAssertNil(coordinator.errorMessage)
    }

    func testOtherRollbackFailuresAreShownOnceAndNotRetried() async throws {
        let harness = try DictionaryChannelHarness()
        defer { harness.remove() }
        try harness.install(releaseID: nil)
        let coordinator = DictionaryUpdateCoordinator()
        harness.start(coordinator, channel: nil)

        coordinator.rollback()
        try await waitUntil("rollback failure shown") {
            await coordinator.poll()
            return coordinator.errorMessage != nil
        }

        try await waitUntil("idle") { !coordinator.polling }
        coordinator.check()
        for _ in 0..<3 {
            try await waitUntil("idle") { !coordinator.polling }
            await coordinator.poll()
        }
        XCTAssertNil(coordinator.errorMessage)
    }

    private func waitUntil(_ what: String, _ condition: () async throws -> Bool) async throws {
        for _ in 0..<1_000 {
            if try await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for \(what)")
        throw CancellationError()
    }
}
