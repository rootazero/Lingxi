import Foundation
import LingxiIOSRustBridge
import LingxiIOSShared
import Testing
import UIKit

@MainActor
private final class OfflineKeyboardController: LingxiKeyboardViewController {
    let host = UIKitProxyHost()
    override var textDocumentProxy: any UITextDocumentProxy { host }
    override var hasFullAccess: Bool { false }
    private(set) var advances = 0
    private(set) var lists = 0
    override func advanceToNextInputMode() { advances += 1 }
    override func handleInputModeList(from view: UIView, with event: UIEvent) { lists += 1 }
}

@MainActor
struct KeyboardLifecycleTests {
    @Test func controllerActivatesRealOfflineL1AndReconstructsOnlyAfterDeactivation() throws {
        let controller = OfflineKeyboardController()
        controller.configurationStore = AppGroupStore(sharedDirectoryURL: nil)
        let configuration = try testConfiguration()
        let paths = try IOSResourcePaths(dictionaryPath: configuration.dictionaryPath)
        var resourceLoads = 0
        controller.resourcePaths = { resourceLoads += 1; return paths }
        controller.loadViewIfNeeded()
        let session = try #require(controller.session)
        #expect(!controller.hasFullAccess)
        #expect(session.isActive)
        #expect(controller.activationDiagnostic.contains("离线"))
        controller.viewWillAppear(false)
        #expect(resourceLoads == 1)
        try session.handle(.char(110, nowMs: 1))
        controller.textDidChange(nil)
        #expect(session.hasComposition)
        controller.viewWillDisappear(false)
        #expect(!session.isActive)
        #expect(controller.host.textView.text == "")
        controller.viewWillAppear(false)
        #expect(resourceLoads == 2)
        #expect(session.isActive)
        controller.viewWillDisappear(false)
    }

    @Test func globeActionsStayOnControllerAndNeverEditProxy() {
        let controller = OfflineKeyboardController()
        let actions = controller.inputModeActions
        actions.advance()
        actions.showList(UIView(), UIEvent())
        #expect(controller.advances == 1)
        #expect(controller.lists == 1)
        #expect(controller.host.writes.isEmpty)
    }

    @Test func contextFailureIsReportedAndMemoryPressureDestroysInactiveViewSession() throws {
        let controller = OfflineKeyboardController()
        let engine = ScriptedEngine()
        let configuration = try testConfiguration()
        let paths = try IOSResourcePaths(dictionaryPath: configuration.dictionaryPath)
        controller.configurationStore = AppGroupStore(sharedDirectoryURL: nil)
        controller.resourcePaths = { paths }
        let successor = ScriptedEngine()
        controller.engineFactory = { _ in engine.destroyCount == 0 ? engine : successor }
        controller.loadViewIfNeeded()
        controller.host.replaceDocument("另一文档")
        engine.failure = .destroyed
        controller.selectionDidChange(nil)
        #expect(controller.sessionError == .engine(.destroyed))
        #expect(controller.session?.isActive == false)
        #expect(engine.destroyCount == 1)
        controller.viewWillAppear(false)
        #expect(controller.session?.isActive == true)
        controller.didReceiveMemoryWarning()
        #expect(controller.session?.isActive == false)
        #expect(engine.destroyCount == 1)
        #expect(successor.destroyCount == 1)
    }

    @Test func unavailableDictionaryLeavesExplicitDiagnosticAndNoActiveEngine() {
        let controller = OfflineKeyboardController()
        controller.configurationStore = AppGroupStore(sharedDirectoryURL: nil)
        controller.resourcePaths = { () throws(IOSResourceError) in throw .dictionaryUnavailable }
        controller.loadViewIfNeeded()
        #expect(controller.session?.isActive == false)
        #expect(!controller.activationDiagnostic.isEmpty)
    }

    @Test func engineConstructionFailureAndMemoryCleanupAreLocal() throws {
        let controller = OfflineKeyboardController()
        let configuration = try testConfiguration()
        let paths = try IOSResourcePaths(dictionaryPath: configuration.dictionaryPath)
        controller.resourcePaths = { paths }
        controller.engineFactory = { _ throws(IOSHostError) in throw .invalidConfiguration("test") }
        controller.loadViewIfNeeded()
        #expect(controller.session?.isActive == false)
        #expect(!controller.activationDiagnostic.isEmpty)
        controller.didReceiveMemoryWarning()
        #expect(controller.session?.isActive == false)
    }
}
