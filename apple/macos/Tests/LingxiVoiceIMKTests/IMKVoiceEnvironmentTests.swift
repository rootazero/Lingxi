import Foundation
import LingxiVoiceHost
import Testing
@testable import LingxiVoiceIMK

@Suite
@MainActor
struct IMKVoiceEnvironmentTests {
    @Test func anchorIncludingNilIsSnapshottedOncePerTake() async {
        let target = FakeTarget(target: VoiceTargetToken(), secureInput: false)
        let environment = IMKVoiceEnvironment(permissions: FakePermissions(status: .authorized), target: target)
        let firstTake = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
        #expect(await environment.beginTake(firstTake) != .rejected(.noTarget))
        #expect(target.anchorReadCount == 1)
        let anchor = VoiceOverlayAnchor(cursorRect: CGRect(x: 100, y: 200, width: 2, height: 20))
        target.anchor = anchor
        #expect(environment.currentOverlayAnchor() == nil)
        #expect(environment.currentOverlayAnchor() == nil)
        #expect(target.anchorReadCount == 1)
        environment.cancelTake(firstTake)

        let secondTake = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 2)
        #expect(await environment.beginTake(secondTake) != .rejected(.noTarget))
        #expect(target.anchorReadCount == 2)
        target.anchor = nil
        #expect(environment.currentOverlayAnchor() == anchor)
        #expect(target.anchorReadCount == 2)
        environment.cancelTake(secondTake)
        #expect(environment.currentOverlayAnchor() == nil)
    }

    @Test func testSecureInputRejectsStart() async {
        let target = VoiceTargetToken()
        let permissions = FakePermissions(status: .authorized)
        let environment = IMKVoiceEnvironment(
            permissions: permissions,
            target: FakeTarget(target: target, secureInput: true)
        )
        let take = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)

        #expect(await environment.beginTake(take) == .rejected(.secureInput))
        #expect(permissions.requestCount == 0)
    }

    @Test func testSecureInputCancelsTakeMidCapture() async {
        let target = VoiceTargetToken()
        let targetSource = FakeTarget(target: target, secureInput: false)
        let environment = IMKVoiceEnvironment(
            permissions: FakePermissions(status: .authorized),
            target: targetSource
        )
        let take = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
        #expect(await environment.beginTake(take) == .started(target))

        targetSource.secureInput = true

        #expect(environment.status(for: take) == .secureInput)
        #expect(environment.status(for: take) == .stale)
    }

    @Test func testTargetChangeInvalidatesTakeEvenWhenFocusReturns() async {
        let firstTarget = VoiceTargetToken()
        let secondTarget = VoiceTargetToken()
        let targetSource = FakeTarget(target: firstTarget, secureInput: false)
        let environment = IMKVoiceEnvironment(
            permissions: FakePermissions(status: .authorized),
            target: targetSource
        )
        let take = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
        #expect(await environment.beginTake(take) == .started(firstTarget))

        targetSource.target = secondTarget
        #expect(environment.status(for: take) == .targetChanged)

        targetSource.target = firstTarget
        #expect(environment.status(for: take) == .stale)
    }

    @Test func testTargetChangeInvalidatesTakeEvenWhenFocusReturnsWithoutIntermediateCheck() async {
        let firstTarget = VoiceTargetToken()
        let secondTarget = VoiceTargetToken()
        let targetSource = FakeTarget(target: firstTarget, secureInput: false)
        let environment = IMKVoiceEnvironment(
            permissions: FakePermissions(status: .authorized),
            target: targetSource
        )
        let take = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
        #expect(await environment.beginTake(take) == .started(firstTarget))

        targetSource.target = secondTarget
        targetSource.target = firstTarget

        #expect(environment.status(for: take) == .targetChanged)
    }
    @Test func testNotDeterminedRequestsPermissionBeforeStarting() async {
        let target = VoiceTargetToken()
        let permissions = FakePermissions(status: .notDetermined, requestedStatus: .authorized)
        let environment = IMKVoiceEnvironment(
            permissions: permissions,
            target: FakeTarget(target: target, secureInput: false)
        )
        let take = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)

        #expect(await environment.beginTake(take) == .started(target))
        #expect(permissions.requestCount == 1)
    }


    @Test func testPermissionOutcomesRejectStart() async {
        for status in [VoicePermissionStatus.denied, .restricted] {
            let environment = IMKVoiceEnvironment(
                permissions: FakePermissions(status: status),
                target: FakeTarget(target: VoiceTargetToken(), secureInput: false)
            )
            let take = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)

            #expect(await environment.beginTake(take) == .rejected(.permission(status)))
        }
    }

    @Test func testLateCancelOfOldTakeDoesNotInvalidateNewTake() async {
        let target = VoiceTargetToken()
        let environment = IMKVoiceEnvironment(
            permissions: FakePermissions(status: .authorized),
            target: FakeTarget(target: target, secureInput: false)
        )
        let firstTake = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
        let secondTake = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)

        #expect(await environment.beginTake(firstTake) == .started(target))
        #expect(await environment.beginTake(secondTake) == .started(target))

        environment.cancelTake(firstTake)

        #expect(environment.status(for: secondTake) == .active)
    }
    @Test func testLateAuthorizationCannotReclaimDiscardedAdmission() async {
        let target = VoiceTargetToken()
        let permissions = GatedIMKPermissions()
        let environment = IMKVoiceEnvironment(permissions: permissions, target: FakeTarget(target: target, secureInput: false))
        let oldTake = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
        let newTake = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 2)
        let oldAdmission = Task { await environment.beginTake(oldTake) }
        await permissions.waitForRequestCount(1)
        environment.discardTake(oldTake)
        let newAdmission = Task { await environment.beginTake(newTake) }
        await permissions.waitForRequestCount(2)

        permissions.resumeRequest(at: 1, with: .authorized)
        #expect(await newAdmission.value == .started(target))
        permissions.status = .authorized
        permissions.resumeRequest(at: 0, with: .authorized)
        #expect(await oldAdmission.value != .started(target))
        #expect(environment.status(for: newTake) == .active)
        #expect(environment.currentTarget() == target)
    }

    @Test func testLateDenialCannotInvalidateReplacementAdmission() async {
        let target = VoiceTargetToken()
        let permissions = GatedIMKPermissions()
        let environment = IMKVoiceEnvironment(permissions: permissions, target: FakeTarget(target: target, secureInput: false))
        let oldTake = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
        let newTake = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 2)
        let oldAdmission = Task { await environment.beginTake(oldTake) }
        await permissions.waitForRequestCount(1)
        environment.discardTake(oldTake)
        let newAdmission = Task { await environment.beginTake(newTake) }
        await permissions.waitForRequestCount(2)

        permissions.resumeRequest(at: 1, with: .authorized)
        #expect(await newAdmission.value == .started(target))
        permissions.status = .authorized
        permissions.resumeRequest(at: 0, with: .denied)
        #expect(await oldAdmission.value != .started(target))
        #expect(environment.status(for: newTake) == .active)
    }

    @Test func testPermissionRevocationCancelsActiveTake() async {
        let permissions = FakePermissions(status: .authorized)
        let environment = IMKVoiceEnvironment(
            permissions: permissions,
            target: FakeTarget(target: VoiceTargetToken(), secureInput: false)
        )
        let take = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
        #expect(await environment.beginTake(take) != .rejected(.noTarget))

        permissions.status = .denied

        #expect(environment.status(for: take) == .permissionRevoked)
    }
}

@MainActor
final class FakePermissions: IMKVoicePermissionSource {
    var status: VoicePermissionStatus
    var requestedStatus: VoicePermissionStatus?
    private(set) var requestCount = 0

    init(status: VoicePermissionStatus, requestedStatus: VoicePermissionStatus? = nil) {
        self.status = status
        self.requestedStatus = requestedStatus
    }

    func permissionStatus() -> VoicePermissionStatus { status }

    func requestPermissions() async -> VoicePermissionStatus {
        requestCount += 1
        let result = requestedStatus ?? status
        status = result
        return result
    }
}

@MainActor
final class GatedIMKPermissions: IMKVoicePermissionSource {
    var status: VoicePermissionStatus = .notDetermined
    private var requests: [CheckedContinuation<VoicePermissionStatus, Never>] = []
    private var requestWaiters: [CheckedContinuation<Void, Never>] = []

    func permissionStatus() -> VoicePermissionStatus { status }

    func requestPermissions() async -> VoicePermissionStatus {
        requestWaiters.forEach { $0.resume() }
        requestWaiters.removeAll()
        return await withCheckedContinuation { requests.append($0) }
    }

    func waitForRequestCount(_ count: Int) async {
        while requests.count < count {
            await withCheckedContinuation { requestWaiters.append($0) }
        }
    }

    func resumeRequest(at index: Int, with status: VoicePermissionStatus) {
        requests[index].resume(returning: status)
    }
}

@MainActor
final class FakeTarget: IMKVoiceTargetSource {
    var target: VoiceTargetToken? {
        didSet { targetRevision += 1 }
    }
    var secureInput: Bool
    var anchor: VoiceOverlayAnchor?
    private(set) var anchorReadCount = 0
    private(set) var targetRevision: UInt64 = 0

    init(target: VoiceTargetToken?, secureInput: Bool) {
        self.target = target
        self.secureInput = secureInput
    }

    func currentOverlayAnchor() -> VoiceOverlayAnchor? {
        anchorReadCount += 1
        return anchor
    }

    func currentTarget() -> VoiceTargetToken? { target }
    func isSecureInputEnabled() -> Bool { secureInput }
}
