import Foundation
import LingxiIOSLayout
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
    @Test(arguments: [UIKeyboardType.default, .asciiCapable, .webSearch, .URL])
    func textAndSearchFieldsKeepTheTypingCanvas(_ type: UIKeyboardType) {
        #expect(LingxiKeyboardViewController.inputContext(for: type) == .text)
    }

    @Test(arguments: [UIKeyboardType.numberPad, .decimalPad, .phonePad, .asciiCapableNumberPad,
                      .numbersAndPunctuation, .emailAddress])
    func specializedFieldsRemainOutsideTheTextCanvas(_ type: UIKeyboardType) {
        #expect(LingxiKeyboardViewController.inputContext(for: type) != .text)
    }

    @Test func canvasHeightParticipatesInHostedAutoLayoutAfterReactivation() throws {
        let controller = OfflineKeyboardController(), engine = ScriptedEngine()
        let paths = try IOSResourcePaths(dictionaryPath: testConfiguration().dictionaryPath)
        controller.resourcePaths = { paths }
        controller.configurationStore = AppGroupStore(sharedDirectoryURL: nil)
        controller.engineFactory = { _ in engine }
        controller.loadViewIfNeeded()
        defer { controller.viewWillDisappear(false) }

        var previousRoot: KeyboardRootView?
        var previousHeight: NSLayoutConstraint?
        for _ in 0..<2 {
            let root = try #require(controller.rootView)
            #expect(root.superview === controller.view)
            #expect(!root.translatesAutoresizingMaskIntoConstraints,
                    "A frame-only canvas does not register fitting-size changes with the keyboard host")
            for attribute in [NSLayoutConstraint.Attribute.leading, .trailing, .top, .bottom] {
                #expect(controller.view.constraints.contains {
                    $0.isActive && $0.firstItem === root && $0.secondItem === controller.view &&
                    $0.firstAttribute == attribute && $0.secondAttribute == attribute &&
                    $0.relation == .equal && $0.constant == 0
                })
            }
            let height = try #require(root.constraints.first {
                $0.isActive && $0.firstItem === root && $0.firstAttribute == .height && $0.secondItem == nil
            })
            #expect(height.constant == 348)
            #expect(height.priority == UILayoutPriority(999))
            let fitting = controller.view.systemLayoutSizeFitting(CGSize(width: 402, height: 0),
                withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
            #expect(fitting.width == 402 && fitting.height == 348)
            if let previousRoot {
                #expect(previousRoot !== root && previousRoot.superview == nil)
                #expect(previousHeight?.isActive == false)
            }
            previousRoot = root
            previousHeight = height
            controller.viewWillDisappear(false)
            controller.viewWillAppear(false)
        }
    }

    @Test(arguments: [false, true])
    func candidatePinyinVisibilityControlsGeometryAndAccessibilityWithoutChangingMarkedText(_ enabled: Bool) throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }
        let json = enabled ? #"{"version":1,"showPinyinInCandidates":true}"# : #"{"version":1}"#
        try Data(json.utf8).write(to: directory.appendingPathComponent("config.json"))
        let controller = OfflineKeyboardController(), engine = ScriptedEngine()
        engine.frames = [testFrame(1, pending: "hc", display: "hao", indices: [0])]
        let paths = try IOSResourcePaths(dictionaryPath: testConfiguration().dictionaryPath)
        controller.resourcePaths = { paths }
        controller.configurationStore = AppGroupStore(sharedDirectoryURL: directory)
        controller.engineFactory = { _ in engine }
        controller.loadViewIfNeeded()
        defer { controller.viewWillDisappear(false) }
        let session = try #require(controller.session)
        try session.handle(.char(104, nowMs: 1))
        controller.renderKeyboard(traits: keyboardTraits())
        let root = try #require(controller.rootView)
        let strip = try #require(root.keyboardLayout?.candidateStrip)
        #expect((strip.panelEchoFrame != nil) == enabled)
        let elements = try #require(root.accessibilityElements as? [UIAccessibilityElement])
        let echo = elements.first { $0.accessibilityIdentifier == "panel-echo" }
        #expect((echo != nil) == enabled)
        if enabled { #expect(echo?.accessibilityLabel == "hao") }
        let mark = try #require(controller.host.textView.markedTextRange)
        #expect(controller.host.textView.text(in: mark) == "hao")
        #expect(session.frame?.displayPinyin == "hao")
        #expect(strip.cells.count == 1)
    }

    @Test func actualDiagnosticClassesAndCombinedStatesFitVisibleGeometry() async throws {
        let controller = OfflineKeyboardController(), engine = ScriptedEngine()
        let paths = try IOSResourcePaths(dictionaryPath: testConfiguration().dictionaryPath)
        controller.resourcePaths = { paths }
        controller.configurationStore = AppGroupStore(sharedDirectoryURL: nil)
        controller.engineFactory = { _ in engine }
        controller.loadViewIfNeeded()
        let root = try #require(controller.rootView), router = try #require(controller.interactionRouter)
        let session = try #require(controller.session)
        defer { engine.failure = nil; controller.viewWillDisappear(false) }
        try expectDiagnosticFits(controller)
        #expect(root.statusMessage?.contains("未启用学习") == true)
        #expect(controller.selectScheme(.xiaohe))
        try expectDiagnosticFits(controller)
        #expect(root.statusMessage?.contains("本次进程") == true)
        #expect(root.statusMessage?.contains("未启用学习") == true)
        engine.frames = [testFrame(1, pending: "ni", indices: [0], hint: 1), testFrame(2, commit: "你", hint: 1)]
        router.activate(.key(.input("n"))); router.activate(.key(.space))
        engine.failure = .destroyed
        try await Task.sleep(for: .milliseconds(180))
        engine.failure = nil
        engine.frames = [testFrame(3, pending: "ni", indices: [0]), testFrame(4, pending: "ni", indices: [0])]
        router.activate(.key(.input("n")))
        let old = try #require(session.candidateTokens.first)
        try session.handle(.char(105, nowMs: 2))
        #expect(!router.activate(.candidate(old)))
        try expectDiagnosticFits(controller)
        let full = try #require(root.statusMessage)
        #expect(full.contains("不再自动重试") && full.contains("未启用学习") && full.contains("本次进程") && full.contains("候选已更新"))
        let count = engine.maintainCount
        try await Task.sleep(for: .milliseconds(180))
        #expect(engine.maintainCount == count)
    }

    @Test(arguments: [nil, .compositionNotSettled, .staleCandidate, .staleContact, .noCandidates,
                      .inactive, .candidateTokenRequired, .engine(.destroyed)] as [KeyboardSessionError?], [false, true])
    func boundedStatusCopyFitsEveryRouterErrorAndCombinedMaterialState(_ error: KeyboardSessionError?, _ combined: Bool) throws {
        let status = try #require(KeyboardStatusPresentation.make(
            fallback: IOSConfigurationStoreError.sharedContainerUnavailable.localizedDescription,
            noLearning: combined ? "学习存储不可用，本次未启用学习。" : nil,
            processOnly: combined ? "方案仅用于本次进程，未保存。" : nil,
            noRetry: combined ? "学习保存失败；重新启用键盘前不再自动重试。" : nil,
            error: error, inactive: error == .inactive ? "本地词库或输入引擎不可用；未启动 L1。" : nil))
        if let message = KeyboardInteractionRouter.diagnostic(for: error) { #expect(status.explanation.contains(message)) }
        if combined {
            #expect(status.visibleText.contains("学习关闭") && status.visibleText.contains("方案未存") && status.visibleText.contains("暂停重试"))
        }
        for width in [320.0, 440, 756, 834, 1032] {
            let frame = testFrame(1, pending: "ni", committedPreedit: "你", display: "ni", indices: [0, 1, 2])
            let traits = keyboardTraits(width: width, height: width <= 440 ? 348 : (width == 1032 ? 403 : 340), idiom: width <= 440 ? .phone : .pad)
            for expanded in [false, true] {
                let layout = KeyboardLayout.make(traits: traits, frame: frame, candidatesExpanded: expanded,
                    showsDiagnostic: true, showsPanelEcho: true, wideDiagnostic: status.wide)
                let box = try #require(layout.candidateStrip.diagnosticFrame)
                for category in [UIContentSizeCategory.large, .extraExtraExtraLarge, .accessibilityExtraExtraExtraLarge] {
                    let font = CandidateStripView.statusFont(for: UITraitCollection(preferredContentSizeCategory: category))
                    let size = (status.visibleText as NSString).boundingRect(with: CGSize(width: box.width - 12, height: .greatestFiniteMagnitude),
                        options: .usesLineFragmentOrigin, attributes: [.font: font], context: nil).size
                    #expect(size.width <= box.width - 12 + 0.01 && size.height <= box.height)
                    if width == 320 && !expanded && category == .accessibilityExtraExtraExtraLarge {
                        print("SCOPED_STATUS \(status.visibleText.debugDescription) font=\(font.pointSize) measured=\(size) available=\(box.width - 12)x\(box.height)")
                    }
                }
                #expect(layout.candidateStrip.cells.count == frame.candidates.count)
                #expect(layout.candidateStrip.contentFrame.width >= 64)
            }
        }
    }

    private func expectDiagnosticFits(_ controller: OfflineKeyboardController) throws {
        let root = try #require(controller.rootView)
        for category in [UIContentSizeCategory.large, .extraExtraExtraLarge, .accessibilityExtraExtraExtraLarge] {
            root.traitOverrides.preferredContentSizeCategory = category
            for width in [320.0, 440, 756, 834, 1032] {
                let traits = keyboardTraits(width: width, height: width <= 440 ? 348 : (width == 1032 ? 403 : 340), idiom: width <= 440 ? .phone : .pad)
                controller.renderKeyboard(traits: traits)
                let strip = try #require(root.keyboardLayout?.candidateStrip)
                let frame = try #require(strip.diagnosticFrame)
                let text = try #require(root.visibleStatusText)
                let font = CandidateStripView.statusFont(for: root.traitCollection)
                let size = (text as NSString).boundingRect(with: CGSize(width: frame.width - 12, height: .greatestFiniteMagnitude),
                    options: .usesLineFragmentOrigin, attributes: [.font: font], context: nil).size
                #expect((15...18).contains(font.pointSize))
                #expect(size.width <= frame.width - 12 + 0.01 && size.height <= frame.height, "Visible diagnostic does not fit: \(text), \(size), \(frame)")
                #expect((root.accessibilityElements as? [UIAccessibilityElement])?.contains { $0.accessibilityIdentifier == "keyboard-status" && $0.accessibilityLabel == root.statusMessage } == true)
                if let echo = strip.panelEchoFrame { #expect(!frame.cgRect.intersects(echo.cgRect)) }
                #expect(strip.cells.map { $0.candidate.identity } == controller.session?.frame?.candidates.map(\.identity))
                #expect(strip.cells.allSatisfy { !frame.cgRect.intersects($0.hitFrame.cgRect) })
            }
        }
    }
    @Test func languageMenuAndAccessibleSchemeChoiceWorkWithoutSharedSettings() throws {
        let controller = OfflineKeyboardController()
        let paths = try IOSResourcePaths(dictionaryPath: testConfiguration().dictionaryPath)
        controller.resourcePaths = { paths }
        controller.configurationStore = AppGroupStore(sharedDirectoryURL: nil)
        controller.loadViewIfNeeded()
        controller.renderKeyboard(traits: keyboardTraits())
        let root = try #require(controller.rootView)
        let key = try #require(root.keyboardLayout?.rows.flatMap { $0 }.first { $0.action == .space })
        #expect(root.showSchemeChoices(at: CGPoint(x: key.hitFrame.x + 2, y: key.hitFrame.y + 2)))
        #expect(controller.schemeChoiceMenu?.actions.map(\.title) == ["全拼", "小鹤双拼", "取消"])
        let language = try #require((root.accessibilityElements as? [UIAccessibilityElement])?.first { $0.accessibilityIdentifier == key.accessibilityIdentifier })
        let xiaohe = try #require(language.accessibilityCustomActions?.first { $0.name == "小鹤双拼" })
        #expect(xiaohe.actionHandler?(xiaohe) == true)
        #expect(controller.effectiveConfiguration.scheme == .xiaohe)
        controller.renderKeyboard(traits: keyboardTraits())
        #expect(root.keyboardLayout?.rows.flatMap { $0 }.first { $0.action == .space }?.label == "双")
        #expect(controller.configurationSaveDiagnostic?.contains("本次进程") == true)
        for byte in "hcde".utf8 { try controller.session?.handle(.char(byte, nowMs: 1)) }
        #expect(controller.session?.frame?.displayPinyin == "haode")
        let quanpin = try #require(language.accessibilityCustomActions?.first { $0.name == "全拼" })
        #expect(quanpin.actionHandler?(quanpin) == true)
        #expect(controller.host.textView.text == "hcde") // exactly one raw settlement
        #expect(controller.session?.hasComposition == false)
        controller.viewWillDisappear(false)
        controller.viewWillAppear(false)
        #expect(controller.effectiveConfiguration.scheme == .quanpin)
        controller.viewWillDisappear(false)
    }

    @Test(arguments: [false, true])
    func schemeSaveUsesEffectiveFallbackAndDoesNotOverwriteCorruptSharedFile(_ corrupt: Bool) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let shared = directory.appendingPathComponent("shared")
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        let bytes = Data((corrupt ? "not json" : "blocked").utf8)
        let failure = corrupt ? shared.appendingPathComponent("config.json") : shared
        if !corrupt { try FileManager.default.removeItem(at: shared) }
        try bytes.write(to: failure)
        let local = directory.appendingPathComponent("local")
        let controller = OfflineKeyboardController()
        controller.configurationStore = AppGroupStore(sharedDirectoryURL: shared, localDirectoryURL: local)
        let paths = try IOSResourcePaths(dictionaryPath: testConfiguration().dictionaryPath)
        controller.resourcePaths = { paths }
        controller.loadViewIfNeeded()
        #expect(controller.selectScheme(.xiaohe))
        #expect(controller.effectiveConfiguration.scheme == .xiaohe)
        #expect(controller.configurationSaveDiagnostic == nil)
        #expect(try AppGroupStore(sharedDirectoryURL: nil, localDirectoryURL: local).load().scheme == .xiaohe)
        #expect(try Data(contentsOf: failure) == bytes)
        controller.viewWillDisappear(false)
    }

    @Test func allSupportedCanvasStatusesUseReservedGeometryAndStayTruthful() throws {
        let controller = OfflineKeyboardController()
        let paths = try IOSResourcePaths(dictionaryPath: testConfiguration().dictionaryPath)
        controller.resourcePaths = { paths }
        controller.configurationStore = AppGroupStore(sharedDirectoryURL: nil)
        controller.loadViewIfNeeded()
        let router = controller.interactionRouter!, session = controller.session!
        for byte in "nihao".utf8 { try session.handle(.char(byte, nowMs: 1)) }
        let prefix = try #require(session.frame?.candidates.first { $0.text == "你" && $0.keySpan < 5 })
        try session.handle(.moveSelection(delta: Int16(prefix.absoluteIndex) - Int16(session.frame!.highlight), nowMs: 2))
        #expect(!router.activate(.key(.literal("，", raw: false))))
        controller.renderKeyboard(traits: keyboardTraits())
        #expect(controller.rootView?.keyboardLayout?.candidateStrip.diagnosticFrame != nil)
        let partialMessage = controller.rootView?.statusMessage
        #expect(partialMessage?.contains("标点未插入") == true)
        controller.renderKeyboard(traits: keyboardTraits(context: .number))
        #expect(controller.rootView?.statusMessage?.contains("形态暂不支持") == true)
        #expect(controller.rootView?.keyboardLayout?.candidateStrip.diagnosticFrame == nil)
        router.activate(.key(.delete))
        controller.renderKeyboard(traits: keyboardTraits())
        #expect(controller.rootView?.keyboardLayout?.candidateStrip.diagnosticFrame != nil)
        #expect(controller.rootView?.statusMessage?.contains("标点未插入") == false)
        controller.viewWillDisappear(false)
        let unavailable = OfflineKeyboardController()
        unavailable.resourcePaths = { () throws(IOSResourceError) in throw .dictionaryUnavailable }
        unavailable.loadViewIfNeeded()
        unavailable.renderKeyboard(traits: keyboardTraits())
        #expect(unavailable.rootView?.statusMessage?.contains("未启动 L1") == true)
        #expect(unavailable.rootView?.keyboardLayout?.candidateStrip.diagnosticFrame != nil)
    }

    @Test func canvasLifecycleUsesControllerActionsAndTraitChangesNeverResetComposition() throws {
        let controller = OfflineKeyboardController()
        let paths = try IOSResourcePaths(dictionaryPath: testConfiguration().dictionaryPath)
        controller.resourcePaths = { paths }
        controller.configurationStore = AppGroupStore(sharedDirectoryURL: nil)
        controller.loadViewIfNeeded()
        controller.renderKeyboard(traits: keyboardTraits())
        let root = try #require(controller.rootView)
        let router = try #require(controller.interactionRouter)
        let session = try #require(controller.session)
        #expect(router.activate(.key(.input("n"))))
        let epoch = session.engineEpoch
        let frame = session.frame
        controller.renderKeyboard(traits: keyboardTraits(width: 1032, height: 403, idiom: .pad))
        #expect(session.engineEpoch == epoch && session.frame == frame)
        #expect(root.keyboardLayout?.mode == .iPadFullPortrait)
        router.activate(.key(.globe))
        #expect(controller.advances == 1)
        controller.viewWillDisappear(false)
        controller.viewWillAppear(false)
        #expect(!router.activate(.key(.delete)))
        #expect(controller.session?.isActive == true)
        controller.viewWillDisappear(false)
    }

    @Test func fallbackAndAsynchronousFailureRemainVisibleWithCandidatesWithoutRetryLoop() async throws {
        let controller = OfflineKeyboardController(), engine = ScriptedEngine()
        let paths = try IOSResourcePaths(dictionaryPath: testConfiguration().dictionaryPath)
        controller.resourcePaths = { paths }
        controller.configurationStore = AppGroupStore(sharedDirectoryURL: nil)
        controller.engineFactory = { _ in engine }
        engine.frames = [testFrame(1, pending: "ni", indices: [0], hint: 1), testFrame(2, commit: "你", hint: 1)]
        controller.loadViewIfNeeded()
        let router = try #require(controller.interactionRouter)
        router.activate(.key(.input("n")))
        controller.renderKeyboard(traits: keyboardTraits())
        let root = try #require(controller.rootView)
        #expect(root.statusMessage?.contains("未启用学习") == true)
        #expect(root.keyboardLayout?.candidateStrip.diagnosticFrame != nil)
        #expect((root.accessibilityElements as? [UIAccessibilityElement])?.contains { $0.accessibilityLabel == root.statusMessage } == true)
        router.activate(.key(.space))
        engine.failure = .destroyed
        try await Task.sleep(for: .milliseconds(180))
        controller.renderKeyboard(traits: keyboardTraits())
        #expect(root.statusMessage?.contains("保存失败") == true)
        let count = engine.maintainCount
        controller.renderKeyboard(traits: keyboardTraits())
        try await Task.sleep(for: .milliseconds(180))
        #expect(engine.maintainCount == count)
        engine.failure = nil
        controller.viewWillDisappear(false)
    }

    @Test func idleMaintenanceCoalescesOffKeyPathAndCancelsDuringDeactivation() async throws {
        let controller = OfflineKeyboardController(), engine = ScriptedEngine()
        let paths = try IOSResourcePaths(dictionaryPath: testConfiguration().dictionaryPath)
        controller.resourcePaths = { paths }
        controller.configurationStore = AppGroupStore(sharedDirectoryURL: nil)
        controller.engineFactory = { _ in engine }
        engine.frames = [testFrame(1, pending: "ni", hint: 1), testFrame(2, commit: "你", hint: 1)]
        controller.loadViewIfNeeded()
        let router = try #require(controller.interactionRouter)
        router.activate(.key(.input("n")))
        #expect(engine.persistCount == 0 && engine.maintainCount == 0)
        router.activate(.key(.space))
        controller.textDidChange(nil)
        controller.selectionDidChange(nil)
        #expect(engine.persistCount == 0)
        try await Task.sleep(for: .milliseconds(180))
        #expect(engine.persistCount == 1 && engine.maintainCount == 1)
        engine.frames = [testFrame(3, pending: "ni", hint: 1), testFrame(4, commit: "你", hint: 1)]
        router.activate(.key(.input("n"))); router.activate(.key(.space))
        controller.viewWillDisappear(false)
        let saved = engine.persistCount
        try await Task.sleep(for: .milliseconds(180))
        #expect(engine.persistCount == saved && engine.maintainCount == 1)
    }

    @Test func contextEpochChangeCannotStrandCoalescedPersistence() async throws {
        let controller = OfflineKeyboardController(), engine = ScriptedEngine()
        let paths = try IOSResourcePaths(dictionaryPath: testConfiguration().dictionaryPath)
        controller.resourcePaths = { paths }
        controller.configurationStore = AppGroupStore(sharedDirectoryURL: nil)
        controller.engineFactory = { _ in engine }
        engine.frames = [testFrame(1, pending: "ni", hint: 1), testFrame(2, commit: "你", hint: 1)]
        controller.loadViewIfNeeded()
        let router = try #require(controller.interactionRouter)
        router.activate(.key(.input("n"))); router.activate(.key(.space))
        controller.host.replaceDocument("新焦点")
        controller.textDidChange(nil)
        try await Task.sleep(for: .milliseconds(180))
        #expect(engine.persistCount == 1 && engine.maintainCount == 1)
        #expect(controller.host.textView.text == "新焦点")
        controller.viewWillDisappear(false)
    }

    @Test func inactiveCanvasDisablesTextButKeepsSystemExit() {
        let controller = OfflineKeyboardController()
        controller.resourcePaths = { () throws(IOSResourceError) in throw .dictionaryUnavailable }
        controller.loadViewIfNeeded()
        controller.renderKeyboard(traits: keyboardTraits())
        let keys = controller.rootView!.keyboardLayout!.rows.flatMap { $0 }
        #expect(keys.filter { $0.action != .globe && $0.action != .hideKeyboard }.allSatisfy { !$0.isEnabled })
        controller.interactionRouter!.activate(.key(.globe))
        #expect(controller.advances == 1)
        #expect(controller.host.writes.isEmpty)
    }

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
