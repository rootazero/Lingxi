import AppKit
import Foundation
import LingxiVoiceHost
import os

@MainActor
public protocol IMKVoicePermissionSource {
    func permissionStatus() -> VoicePermissionStatus
    func requestPermissions() async -> VoicePermissionStatus
}

@MainActor
public protocol IMKVoiceTargetSource {
    var targetRevision: UInt64 { get }
    func currentTarget() -> VoiceTargetToken?
    func isSecureInputEnabled() -> Bool
    /// Platform adapter supplies this once at take admission; the host only sees value types.
    func currentOverlayAnchor() -> VoiceOverlayAnchor?
}

public extension IMKVoiceTargetSource {
    func currentOverlayAnchor() -> VoiceOverlayAnchor? { nil }
}

public enum IMKVoiceStartRejection: Equatable, Sendable {
    case secureInput
    case permission(VoicePermissionStatus)
    case noTarget
    case superseded
}

public enum IMKVoiceStartResult: Equatable, Sendable {
    case started(VoiceTargetToken)
    case rejected(IMKVoiceStartRejection)
}

public enum IMKVoiceTakeStatus: Equatable, Sendable {
    case active
    case secureInput
    case targetChanged
    case permissionRevoked
    case permissionDenied
    case permissionRestricted
    case missingTarget
    case stale
}

@MainActor
public final class IMKVoiceEnvironment: VoiceEnvironment, VoiceTakeLifecycle {
    private let permissions: any IMKVoicePermissionSource
    private let target: any IMKVoiceTargetSource
    private var activeTake: VoiceTake?
    private var admissionTake: VoiceTake?
    private var admissionGeneration: UInt64 = 0
    private var boundTarget: VoiceTargetToken?
    private var boundTargetRevision: UInt64 = 0
    private var authorizedTake = false
    private var takeInvalidated = false
    private var boundOverlayAnchor: VoiceOverlayAnchor?

    public init(
        permissions: any IMKVoicePermissionSource,
        target: any IMKVoiceTargetSource
    ) {
        self.permissions = permissions
        self.target = target
    }

    public func permissionStatus() -> VoicePermissionStatus {
        permissions.permissionStatus()
    }

    public func requestPermissions() async -> VoicePermissionStatus {
        await permissions.requestPermissions()
    }

    public func isSecureInputEnabled() -> Bool {
        target.isSecureInputEnabled()
    }

    public func currentTarget() -> VoiceTargetToken? {
        target.currentTarget()
    }

    public func currentOverlayAnchor() -> VoiceOverlayAnchor? {
        // A missing cursor at admission is also a snapshot: never move the
        // capsule to a cursor that becomes available partway through a take.
        activeTake != nil ? boundOverlayAnchor : target.currentOverlayAnchor()
    }

    public func beginTake(_ take: VoiceTake) async -> IMKVoiceStartResult {
        guard !Task.isCancelled else { return .rejected(.superseded) }
        admissionGeneration &+= 1
        let generation = admissionGeneration
        admissionTake = take
        defer {
            if admissionGeneration == generation { admissionTake = nil }
        }
        guard !target.isSecureInputEnabled() else {
            return .rejected(.secureInput)
        }

        let initialStatus = permissions.permissionStatus()
        guard admissionGeneration == generation, admissionTake == take, !Task.isCancelled else {
            return .rejected(.superseded)
        }
        let permission = initialStatus == .notDetermined
            ? await permissions.requestPermissions()
            : initialStatus
        guard admissionGeneration == generation, admissionTake == take, !Task.isCancelled else {
            return .rejected(.superseded)
        }
        guard permission == .authorized else {
            return .rejected(.permission(permission))
        }
        guard !target.isSecureInputEnabled() else {
            return .rejected(.secureInput)
        }
        guard let currentTarget = target.currentTarget() else {
            return .rejected(.noTarget)
        }

        let revision = target.targetRevision
        let anchor = target.currentOverlayAnchor()
        guard admissionGeneration == generation, admissionTake == take, !Task.isCancelled else {
            return .rejected(.superseded)
        }
        self.activeTake = take
        boundTarget = currentTarget
        boundTargetRevision = revision
        boundOverlayAnchor = anchor
        authorizedTake = true
        takeInvalidated = false
        return .started(currentTarget)
    }

    public func status(for take: VoiceTake) -> IMKVoiceTakeStatus {
        guard activeTake == take, !takeInvalidated else {
            return .stale
        }
        guard !target.isSecureInputEnabled() else {
            takeInvalidated = true
            return .secureInput
        }
        switch permissions.permissionStatus() {
        case .authorized:
            break
        case .denied:
            takeInvalidated = true
            return authorizedTake ? .permissionRevoked : .permissionDenied
        case .restricted:
            takeInvalidated = true
            return .permissionRestricted
        case .notDetermined:
            takeInvalidated = true
            return .permissionRevoked
        }
        guard let currentTarget = target.currentTarget() else {
            takeInvalidated = true
            return .missingTarget
        }
        guard currentTarget == boundTarget, target.targetRevision == boundTargetRevision else {
            takeInvalidated = true
            return .targetChanged
        }
        return .active
    }

    public func admitTake(_ take: VoiceTake) async -> Bool {
        let result = await beginTake(take)
        Logger(subsystem: "com.lingxi.inputmethod", category: "VoiceStartup")
            .notice("admit result=\(String(describing: result), privacy: .public)")
        if case .started = result { return true }
        return false
    }

    public func discardTake(_ take: VoiceTake) {
        cancelTake(take)
    }

    public func cancelTake(_ take: VoiceTake) {
        if admissionTake == take {
            admissionGeneration &+= 1
            admissionTake = nil
        }
        guard activeTake == take else {
            return
        }
        takeInvalidated = true
        activeTake = nil
        boundTarget = nil
        boundTargetRevision = 0
        boundOverlayAnchor = nil
        authorizedTake = false
    }
}
