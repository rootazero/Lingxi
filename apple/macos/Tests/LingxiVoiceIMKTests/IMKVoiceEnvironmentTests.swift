import Foundation
import LingxiVoiceHost
import Testing
@testable import LingxiVoiceIMK

@Suite
@MainActor
struct IMKVoiceEnvironmentTests {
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
final class FakeTarget: IMKVoiceTargetSource {
    var target: VoiceTargetToken? {
        didSet { targetRevision += 1 }
    }
    var secureInput: Bool
    private(set) var targetRevision: UInt64 = 0

    init(target: VoiceTargetToken?, secureInput: Bool) {
        self.target = target
        self.secureInput = secureInput
    }

    func currentTarget() -> VoiceTargetToken? { target }
    func isSecureInputEnabled() -> Bool { secureInput }
}
