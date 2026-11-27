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
    case keyRepeat(keyCode: UInt16)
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
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            remove()
            return false
        }
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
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
            if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 {
                return handler?(.keyRepeat(keyCode: keyCode)) ?? false
            }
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
    private var allowsNewPress = false
    // Preserve the consumed key-up even when the required modifier is released first.
    private var triggerKeyConsumed = false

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
            driver.remove()
            cancelActiveTake()
            setStatus(.permissionRequired)
            return false
        }
        let installed = driver.install { [weak self] event in self?.receive(event) ?? false }
        guard installed else {
            driver.remove()
            cancelActiveTake()
            setStatus(.permissionRequired)
            return false
        }
        setStatus(.running)
        return true
    }

    public func stop() {
        paused = false
        driver.remove()
        cancelActiveTake()
        setStatus(.stopped)
    }

    public func pause() {
        paused = true
        driver.remove()
        cancelActiveTake()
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
        triggerKeyConsumed = false
        if status == .running { return start() }
        return true
    }

    public func setTakeActive(_ active: Bool, allowsNewPress: Bool = false) {
        takeActive = active
        self.allowsNewPress = active && allowsNewPress
        if !active {
            reducer.reset()
            triggerKeyConsumed = false
        }
    }

    @discardableResult
    public func receive(_ event: VoiceHotkeyMonitorEvent) -> Bool {
        guard !paused else { return false }
        switch event {
        case .tapDisabled:
            driver.remove()
            cancelActiveTake()
            setStatus(.tapDisabled)
            return true
        case .escape:
            guard takeActive else { return false }
            cancelActiveTake()
            return true
        case let .keyDown(keyCode, modifiers):
            return handle(.keyDown(keyCode: keyCode, modifiers: modifiers))
        case let .keyRepeat(keyCode):
            return keyCode == hotkey.keyCode && triggerKeyConsumed
        case let .keyUp(keyCode, modifiers):
            return handle(.keyUp(keyCode: keyCode, modifiers: modifiers))
        case let .flagsChanged(modifiers):
            return handle(.flagsChanged(modifiers: modifiers))
        }
    }

    private func handle(_ event: VoiceHotkeyEvent) -> Bool {
        let action = reducer.reduce(event)
        let consumed: Bool
        switch event {
        case let .keyDown(keyCode, _):
            consumed = keyCode == hotkey.keyCode && (reducer.isPressed || triggerKeyConsumed)
            if consumed { triggerKeyConsumed = true }
        case let .keyUp(keyCode, _):
            consumed = keyCode == hotkey.keyCode && triggerKeyConsumed
            if keyCode == hotkey.keyCode { triggerKeyConsumed = false }
        case .flagsChanged:
            consumed = action != nil
            if reducer.isPressed && hotkey != .functionGlobe { triggerKeyConsumed = true }
        }
        guard let action else { return consumed }
        switch action {
        case .start:
            // A released take may still own Esc while draining or refining. The reducer's
            // next press is a separate intent, not a continuation of that take.
            guard !takeActive || allowsNewPress else { return consumed }
            takeActive = true
            allowsNewPress = false
            onStart?()
        case .stop:
            guard takeActive else { return consumed }
            takeActive = false
            onStop?()
        }
        return consumed
    }

    private func cancelActiveTake() {
        reducer.reset()
        triggerKeyConsumed = false
        guard takeActive else { return }
        takeActive = false
        allowsNewPress = false
        onCancel?()
    }

    private func setStatus(_ value: VoiceHotkeyMonitorStatus) {
        guard status != value else { return }
        status = value
        onStatusChange?(value)
    }
}
