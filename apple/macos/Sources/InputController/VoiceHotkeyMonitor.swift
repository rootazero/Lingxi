import AppKit
import CoreGraphics
import Foundation
import LingxiVoiceHost

@MainActor
public enum VoiceHotkeyMonitorStatus: Equatable, Sendable {
    case stopped
    case running
    case paused
    case permissionRequired
    case tapDisabled
}

@MainActor
public enum VoiceHotkeyMonitorEvent: Equatable, Sendable {
    case keyDown(keyCode: UInt16, modifiers: UInt64)
    case keyUp(keyCode: UInt16, modifiers: UInt64)
    case flagsChanged(modifiers: UInt64)
    case escape
    case tapDisabled
}

@MainActor
public protocol VoiceHotkeyEventTapDriver: AnyObject {
    @discardableResult
    func install(handler: @escaping (VoiceHotkeyMonitorEvent) -> Bool) -> Bool
    func remove()
}

@MainActor
public final class SystemVoiceHotkeyEventTapDriver: VoiceHotkeyEventTapDriver {
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var handler: ((VoiceHotkeyMonitorEvent) -> Bool)?

    public init() {}

    @discardableResult
    public func install(handler: @escaping (VoiceHotkeyMonitorEvent) -> Bool) -> Bool {
        remove()
        self.handler = handler
        let mask = (CGEventMask(1) << CGEventType.flagsChanged.rawValue)
            | (CGEventMask(1) << CGEventType.keyDown.rawValue)
            | (CGEventMask(1) << CGEventType.keyUp.rawValue)
            | (CGEventMask(1) << CGEventType.tapDisabledByTimeout.rawValue)
            | (CGEventMask(1) << CGEventType.tapDisabledByUserInput.rawValue)
        let context = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let driver = Unmanaged<SystemVoiceHotkeyEventTapDriver>.fromOpaque(refcon).takeUnretainedValue()
                let consumed = driver.receive(type: type, event: event)
                return consumed ? nil : Unmanaged.passUnretained(event)
            },
            userInfo: context
        ) else {
            self.handler = nil
            return false
        }
        self.tap = tap
        self.source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        if let source {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    public func remove() {
        if let source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        source = nil
        tap = nil
        handler = nil
    }

    private func receive(type: CGEventType, event: CGEvent) -> Bool {
        switch type {
        case .flagsChanged:
            return handler?(.flagsChanged(modifiers: event.flags.rawValue)) ?? false
        case .keyDown:
            let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            if keyCode == 53 { return handler?(.escape) ?? false }
            return handler?(.keyDown(keyCode: keyCode, modifiers: event.flags.rawValue)) ?? false
        case .keyUp:
            return handler?(.keyUp(keyCode: UInt16(event.getIntegerValueField(.keyboardEventKeycode)), modifiers: event.flags.rawValue)) ?? false
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            return handler?(.tapDisabled) ?? false
        default:
            return false
        }
    }

}

@MainActor
public final class VoiceHotkeyMonitor {
    public private(set) var status: VoiceHotkeyMonitorStatus = .stopped
    public private(set) var hotkey: VoiceHotkey
    public var onStart: (() -> Void)?
    public var onStop: (() -> Void)?
    public var onCancel: (() -> Void)?
    public var onStatusChange: ((VoiceHotkeyMonitorStatus) -> Void)?

    private let driver: any VoiceHotkeyEventTapDriver
    private var reducer: VoiceHotkeyReducer
    private var paused = false
    private var takeActive = false

    public init(hotkey: VoiceHotkey, driver: any VoiceHotkeyEventTapDriver = SystemVoiceHotkeyEventTapDriver()) {
        self.hotkey = hotkey
        self.driver = driver
        reducer = VoiceHotkeyReducer(hotkey: hotkey)
    }

    @discardableResult
    public func start() -> Bool {
        guard !paused else {
            setStatus(.paused)
            return false
        }
        guard hotkey.isValid else {
            setStatus(.permissionRequired)
            return false
        }
        let installed = driver.install { [weak self] event in self?.receive(event) ?? false }
        guard installed else {
            setStatus(.permissionRequired)
            return false
        }
        setStatus(.running)
        return true
    }

    public func stop() {
        driver.remove()
        reducer.reset()
        if takeActive {
            takeActive = false
            onCancel?()
        }
        setStatus(.stopped)
    }

    public func pause() {
        paused = true
        driver.remove()
        reducer.reset()
        setStatus(.paused)
    }

    public func resume() {
        paused = false
        _ = start()
    }

    @discardableResult
    public func update(hotkey: VoiceHotkey) -> Bool {
        guard !takeActive else { return false }
        guard hotkey.isValid else { return false }
        self.hotkey = hotkey
        reducer = VoiceHotkeyReducer(hotkey: hotkey)
        if status == .running { return start() }
        return true
    }

    public func setTakeActive(_ active: Bool) {
        takeActive = active
        if !active { reducer.reset() }
    }

    @discardableResult
    public func receive(_ event: VoiceHotkeyMonitorEvent) -> Bool {
        guard !paused else { return false }
        switch event {
        case .tapDisabled:
            driver.remove()
            reducer.reset()
            if takeActive {
                takeActive = false
                onCancel?()
            }
            setStatus(.tapDisabled)
            return true
        case .escape:
            guard takeActive else { return false }
            takeActive = false
            reducer.reset()
            onCancel?()
            return true
        case let .keyDown(keyCode, modifiers):
            return handle(.keyDown(keyCode: keyCode, modifiers: modifiers))
        case let .keyUp(keyCode, modifiers):
            return handle(.keyUp(keyCode: keyCode, modifiers: modifiers))
        case let .flagsChanged(modifiers):
            return handle(.flagsChanged(modifiers: modifiers))
        }
    }

    private func handle(_ event: VoiceHotkeyEvent) -> Bool {
        let relevant: Bool
        switch event {
        case let .keyDown(keyCode, _), let .keyUp(keyCode, _):
            relevant = keyCode == hotkey.keyCode
        case .flagsChanged:
            relevant = hotkey == .functionGlobe || hotkey.modifiers != 0
        }
        guard let action = reducer.reduce(event) else { return relevant }
        switch action {
        case .start:
            guard !takeActive else { return true }
            takeActive = true
            onStart?()
        case .stop:
            guard takeActive else { return true }
            takeActive = false
            onStop?()
        }
        return true
    }

    private func setStatus(_ value: VoiceHotkeyMonitorStatus) {
        guard status != value else { return }
        status = value
        onStatusChange?(value)
    }
}
