import Foundation
import LingxiVoiceHost
import Testing
@testable import InputController

@MainActor
final class FakeVoiceHotkeyEventTapDriver: VoiceHotkeyEventTapDriver {
    private(set) var installCount = 0
    private(set) var removeCount = 0
    var canInstall = true
    private var handler: ((VoiceHotkeyMonitorEvent) -> Bool)?

    func install(handler: @escaping (VoiceHotkeyMonitorEvent) -> Bool) -> Bool {
        installCount += 1
        self.handler = nil
        guard canInstall else { return false }
        self.handler = handler
        return true
    }

    func remove() {
        removeCount += 1
        handler = nil
    }

    @discardableResult
    func send(_ event: VoiceHotkeyMonitorEvent) -> Bool { handler?(event) ?? false }
}

@MainActor
struct VoiceHotkeyMonitorTests {
    @Test
    func customHotkeyStartsAndStopsAndConsumesOnlyMatchingEvents() {
        let driver = FakeVoiceHotkeyEventTapDriver()
        let monitor = VoiceHotkeyMonitor(hotkey: VoiceHotkey(keyCode: 40, modifiers: 1 << 20), driver: driver)
        var actions = [String]()
        monitor.onStart = { actions.append("start") }
        monitor.onStop = { actions.append("stop") }
        #expect(monitor.start())
        #expect(!driver.send(.keyDown(keyCode: 0, modifiers: 1 << 20)))
        #expect(!driver.send(.keyDown(keyCode: 40, modifiers: 0)))
        #expect(!driver.send(.keyUp(keyCode: 40, modifiers: 0)))
        #expect(!driver.send(.flagsChanged(modifiers: 1 << 17)))
        #expect(!driver.send(.flagsChanged(modifiers: 0)))
        #expect(!driver.send(.flagsChanged(modifiers: 1 << 20)))
        #expect(actions.isEmpty)
        #expect(driver.send(.keyDown(keyCode: 40, modifiers: 1 << 20)))
        #expect(!driver.send(.flagsChanged(modifiers: (1 << 20) | (1 << 17))))
        #expect(!driver.send(.keyDown(keyCode: 0, modifiers: 1 << 20)))
        #expect(driver.send(.keyUp(keyCode: 40, modifiers: 1 << 20)))
        #expect(actions == ["start", "stop"])
    }

    @Test
    func escapeCancelsActiveTakeAndDisabledTapRecovers() {
        let driver = FakeVoiceHotkeyEventTapDriver()
        let monitor = VoiceHotkeyMonitor(hotkey: .functionGlobe, driver: driver)
        var cancellations = 0
        monitor.onCancel = { cancellations += 1 }
        #expect(monitor.start())
        driver.send(.flagsChanged(modifiers: VoiceHotkey.functionModifier))
        driver.send(.escape)
        #expect(cancellations == 1)
        driver.send(.tapDisabled)
        #expect(monitor.status == .tapDisabled)
        #expect(driver.removeCount == 1)
        #expect(monitor.start())
        #expect(driver.installCount == 2)
    }

    @Test
    func pauseResumeAndActiveTakeBlockHotkeyReplacement() {
        let driver = FakeVoiceHotkeyEventTapDriver()
        let first = VoiceHotkey(keyCode: 40, modifiers: 1 << 20)
        let second = VoiceHotkey(keyCode: 37, modifiers: 1 << 20)
        let monitor = VoiceHotkeyMonitor(hotkey: first, driver: driver)
        var actions = [String]()
        monitor.onStart = { actions.append("start") }
        monitor.onCancel = { actions.append("cancel") }
        #expect(monitor.start())
        #expect(driver.send(.keyDown(keyCode: 40, modifiers: 1 << 20)))
        #expect(!monitor.update(hotkey: second))
        monitor.pause()
        #expect(monitor.status == .paused)
        #expect(actions == ["start", "cancel"])
        monitor.pause()
        #expect(actions == ["start", "cancel"])
        #expect(!driver.send(.escape))
        monitor.resume()
        #expect(monitor.status == .running)
        #expect(!driver.send(.escape))
        #expect(driver.send(.keyDown(keyCode: 40, modifiers: 1 << 20)))
        #expect(actions == ["start", "cancel", "start"])
        #expect(driver.send(.escape))
        #expect(actions == ["start", "cancel", "start", "cancel"])
        #expect(monitor.update(hotkey: second))
        #expect(monitor.hotkey == second)
    }

    @Test
    func reinstallFailureCancelsActiveTakeAndAllowsFreshStart() {
        let driver = FakeVoiceHotkeyEventTapDriver()
        let monitor = VoiceHotkeyMonitor(hotkey: .functionGlobe, driver: driver)
        var actions = [String]()
        monitor.onStart = { actions.append("start") }
        monitor.onCancel = { actions.append("cancel") }
        #expect(monitor.start())
        #expect(driver.send(.flagsChanged(modifiers: VoiceHotkey.functionModifier)))
        driver.canInstall = false
        #expect(!monitor.start())
        #expect(monitor.status == .permissionRequired)
        #expect(actions == ["start", "cancel"])
        #expect(!monitor.start())
        monitor.stop()
        #expect(actions == ["start", "cancel"])
        driver.canInstall = true
        #expect(monitor.start())
        #expect(!driver.send(.escape))
        #expect(driver.send(.flagsChanged(modifiers: VoiceHotkey.functionModifier)))
        #expect(actions == ["start", "cancel", "start"])
    }

    @Test
    func initialInstallFailureCancelsExternallyActiveTake() {
        let driver = FakeVoiceHotkeyEventTapDriver()
        driver.canInstall = false
        let monitor = VoiceHotkeyMonitor(hotkey: .functionGlobe, driver: driver)
        var cancellations = 0
        monitor.onCancel = { cancellations += 1 }
        monitor.setTakeActive(true)
        #expect(!monitor.start())
        #expect(cancellations == 1)
        #expect(!monitor.start())
        monitor.stop()
        #expect(cancellations == 1)
    }

    @Test
    func modifierReleaseStopsComboButTriggerReleaseRemainsConsumed() {
        let driver = FakeVoiceHotkeyEventTapDriver()
        let monitor = VoiceHotkeyMonitor(hotkey: VoiceHotkey(keyCode: 40, modifiers: 1 << 20), driver: driver)
        var stops = 0
        monitor.onStop = { stops += 1 }
        #expect(monitor.start())
        #expect(!driver.send(.escape))
        #expect(driver.send(.keyDown(keyCode: 40, modifiers: 1 << 20)))
        #expect(driver.send(.flagsChanged(modifiers: 0)))
        #expect(stops == 1)
        #expect(!driver.send(.flagsChanged(modifiers: 1 << 17)))
        #expect(driver.send(.keyUp(keyCode: 40, modifiers: 0)))
        #expect(!driver.send(.keyUp(keyCode: 40, modifiers: 0)))
    }

    @Test
    func functionHotkeyLeavesUnrelatedModifierEventsUnconsumed() {
        let driver = FakeVoiceHotkeyEventTapDriver()
        let monitor = VoiceHotkeyMonitor(hotkey: .functionGlobe, driver: driver)
        #expect(monitor.start())
        #expect(!driver.send(.flagsChanged(modifiers: 1 << 17)))
        #expect(driver.send(.flagsChanged(modifiers: VoiceHotkey.functionModifier)))
        #expect(!driver.send(.flagsChanged(modifiers: VoiceHotkey.functionModifier | (1 << 17))))
        #expect(driver.send(.flagsChanged(modifiers: 0)))
        #expect(!driver.send(.flagsChanged(modifiers: 1 << 20)))
    }

    @Test
    func externalDeactivationClearsConsumedTriggerState() {
        let driver = FakeVoiceHotkeyEventTapDriver()
        let monitor = VoiceHotkeyMonitor(hotkey: VoiceHotkey(keyCode: 40, modifiers: 1 << 20), driver: driver)
        #expect(monitor.start())
        #expect(driver.send(.keyDown(keyCode: 40, modifiers: 1 << 20)))
        monitor.setTakeActive(false)
        #expect(!driver.send(.keyDown(keyCode: 40, modifiers: 0)))
    }

    @Test
    func hotkeyReplacementClearsConsumedTriggerState() {
        let driver = FakeVoiceHotkeyEventTapDriver()
        let first = VoiceHotkey(keyCode: 40, modifiers: 1 << 20)
        let second = VoiceHotkey(keyCode: 37, modifiers: 1 << 20)
        let monitor = VoiceHotkeyMonitor(hotkey: first, driver: driver)
        #expect(monitor.start())
        #expect(driver.send(.keyDown(keyCode: 40, modifiers: 1 << 20)))
        #expect(driver.send(.flagsChanged(modifiers: 0)))
        #expect(monitor.update(hotkey: second))
        #expect(!driver.send(.keyDown(keyCode: 37, modifiers: 0)))
    }

    @Test
    func permissionFailureIsActionableAndLeavesMenuPathAvailable() {
        let driver = FakeVoiceHotkeyEventTapDriver()
        driver.canInstall = false
        let monitor = VoiceHotkeyMonitor(hotkey: .functionGlobe, driver: driver)
        var statuses = [VoiceHotkeyMonitorStatus]()
        monitor.onStatusChange = { statuses.append($0) }
        #expect(!monitor.start())
        #expect(monitor.status == .permissionRequired)
        #expect(statuses == [.permissionRequired])
    }
}
