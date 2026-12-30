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
    @Test(arguments: ["enabled", "off", "missing", "malformed"])
    func resourceWiringAppliesNativeCandidateLayersWithoutLosingChinese(_ mode: String) throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let dictionary = root.appendingPathComponent("lingxi_dictionary.lx")
        try files.copyItem(at: URL(fileURLWithPath: testConfiguration().dictionaryPath), to: dictionary)
        if mode != "missing" {
            let english = "# lingxi-english-resource-v2 key display frequency_milli frequency_source provenance categories\napp\tApp\t9000\tmeasured\ttest\tenglish\n"
            let emoji = "# lingxi-emoji-resource-v1 word emoji\n好\t👌\n"
            try Data((mode == "malformed" ? "invalid" : english).utf8)
                .write(to: root.appendingPathComponent("english-words.tsv"))
            try Data((mode == "malformed" ? "invalid" : emoji).utf8)
                .write(to: root.appendingPathComponent("emoji-annotations.tsv"))
        }
        let store = AppGroupStore(sharedDirectoryURL: nil, localDirectoryURL: root)
        try store.save(IOSConfiguration().withInputPreferences(
            englishCandidates: mode != "off", emojiCandidates: mode != "off"))
        let controller = OfflineKeyboardController()
        let paths = try IOSResourcePaths(dictionaryPath: dictionary.path,
            englishPath: mode == "missing" ? nil : root.appendingPathComponent("english-words.tsv").path,
            emojiPath: mode == "missing" ? nil : root.appendingPathComponent("emoji-annotations.tsv").path)
        controller.resourcePaths = { paths }
        controller.configurationStore = store
        controller.loadViewIfNeeded()
        defer { controller.viewWillDisappear(false) }
        let session = try #require(controller.session)
        for key in "app".utf8 { try session.handle(.char(key, nowMs: 1)) }
        let english = session.frame?.candidates.filter { $0.flags & 1 != 0 } // LX_CAND_FLAG_ENGLISH
        #expect(english?.map(\.text) == (mode == "enabled" ? ["App"] : []))
        try session.handle(.reset(nowMs: 2))
        for key in "hao".utf8 { try session.handle(.char(key, nowMs: 3)) }
        #expect(session.frame?.candidates.contains { $0.text == "好" } == true)
        #expect((session.frame?.candidates.contains { $0.text == "👌" } == true) == (mode == "enabled"))
    }

    @Test func missingSelectedAuxiliaryResourceShowsReasonWhileL1StillCommits() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let dictionary = root.appendingPathComponent("lingxi_dictionary.lx")
        try files.copyItem(at: URL(fileURLWithPath: testConfiguration().dictionaryPath), to: dictionary)
        let store = AppGroupStore(sharedDirectoryURL: nil, localDirectoryURL: root)
        try store.save(IOSConfiguration().withAuxiliaryCode(.init(enabled: true)))
        let controller = OfflineKeyboardController()
        let paths = try IOSResourcePaths(dictionaryPath: dictionary.path)
        controller.resourcePaths = { paths }
        controller.configurationStore = store
        controller.loadViewIfNeeded()
        defer { controller.viewWillDisappear(false) }
        let session = try #require(controller.session)
        #expect(session.isActive)
        let reason = try #require(session.auxiliaryDiagnostic)
        #expect(controller.activationDiagnostic.contains(reason))
        let status = try #require(KeyboardStatusPresentation.make(fallback: nil, noLearning: nil,
            processOnly: nil, noRetry: nil, error: nil, inactive: nil, auxiliary: reason))
        #expect(status.visibleText == "辅助码不可用")
        #expect(status.explanation.contains(reason))
        for (offset, byte) in "hao".utf8.enumerated() { try session.handle(.char(byte, nowMs: UInt64(offset + 1))) }
        #expect(session.frame?.auxiliary.available == false)
        #expect(session.frame?.candidates.first?.text == "好")
        try session.handle(.space(nowMs: 4))
        #expect(controller.host.textView.text == "好")
    }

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
            #expect(controller.inputView?.inputViewStyle == .keyboard,
                    "The keyboard style uses UIKit’s keyboard backdrop without the default-style top extension")
            #expect(controller.inputView?.allowsSelfSizing == false,
                    "UIKit owns the outer keyboard sizing; self-sizing adds a second host inset")
            #expect(!root.constraints.contains {
                $0.isActive && $0.firstItem === root && $0.firstAttribute == .height && $0.secondItem == nil
            }, "The canvas must follow its input view without requesting a second height")
            let fitting = controller.view.systemLayoutSizeFitting(CGSize(width: 402, height: 0),
                withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
            #expect(fitting.width == 402 && fitting.height == 254,
                    "254pt is the measured extension content area, excluding UIKit's footer and backdrop")
            if let previousRoot {
                #expect(previousRoot !== root && previousRoot.superview == nil)
            }
            previousRoot = root
            controller.viewWillDisappear(false)
            controller.viewWillAppear(false)
        }
    }

    @Test(arguments: [false, true], [IOSInputScheme.quanpin, .xiaohe, .nineKey])
    func candidatePinyinVisibilityControlsGeometryAndAccessibilityWithoutChangingMarkedText(_ enabled: Bool, _ scheme: IOSInputScheme) throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }
        let json = enabled
            ? #"{"version":1,"inputScheme":"\#(scheme.protocolKey)","showPinyinInCandidates":true}"#
            : #"{"version":1,"inputScheme":"\#(scheme.protocolKey)"}"#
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
    @Test func schemeReplacementAdvancesLogicalEpochOnSameNativeHandle() throws {
        let host = UIKitProxyHost()
        let engine = try RustFFIEngine(configuration: testConfiguration())
        var creations = 0
        let session = KeyboardSession(proxy: TextDocumentProxyAdapter { host }, makeEngine: { _ in
            creations += 1
            return engine
        })
        try session.activate(configuration: testConfiguration(), nowMs: 0)
        defer { try? session.deactivate() }
        let epoch = session.engineEpoch
        try session.setScheme(.xiaohe, nowMs: 1)
        #expect(session.engineEpoch == epoch + 1)
        #expect(creations == 1)
        try session.handle(.char(104, nowMs: 2))
        try session.handle(.char(99, nowMs: 3))
        #expect(session.frame?.displayPinyin == "hao")
    }

    @Test func languageMenuAndAccessibleSchemeChoiceWorkWithoutSharedSettings() throws {
        let controller = OfflineKeyboardController()
        let paths = try IOSResourcePaths(dictionaryPath: testConfiguration().dictionaryPath)
        controller.resourcePaths = { paths }
        controller.configurationStore = AppGroupStore(sharedDirectoryURL: nil)
        controller.loadViewIfNeeded()
        controller.renderKeyboard(traits: keyboardTraits())
        let root = try #require(controller.rootView)
        let key = try #require(root.keyboardLayout?.rows.flatMap { $0 }.first { $0.action == .switchToLatin })
        #expect(root.showSchemeChoices(at: CGPoint(x: key.hitFrame.x + 2, y: key.hitFrame.y + 2)))
        #expect(controller.presentedViewController == nil)
        let menu = try #require(controller.schemeChoiceMenu)
        #expect(menu.labels == IOSInputScheme.allCases.map(\.displayName) + ["AI 补查", "取消"])
        #expect(menu.superview === root)
        #expect(menu.accessibilityViewIsModal)
        #expect((root.accessibilityElements as? [UIView])?.first === menu)
        menu.layoutSubviews()
        let options = try #require(menu.accessibilityElements as? [UIAccessibilityElement])
        #expect(options.count == IOSInputScheme.allCases.count + 2)
        let lookup = try #require(options.first { $0.accessibilityIdentifier == "keyboard.scheme.lookup" })
        #expect(lookup.accessibilityTraits.contains(.notEnabled))
        #expect(!lookup.accessibilityActivate())
        #expect(controller.schemeChoiceMenu === menu)
        let choice = try #require(options.first { $0.accessibilityIdentifier == "keyboard.scheme.xiaohe" })
        #expect(choice.accessibilityActivate())
        #expect(controller.schemeChoiceMenu == nil)
        #expect(controller.effectiveConfiguration.scheme == .xiaohe)
        controller.renderKeyboard(traits: keyboardTraits())
        let currentKey = try #require(root.keyboardLayout?.keys.first { $0.action == .switchToLatin })
        #expect(root.showSchemeChoices(at: CGPoint(x: currentKey.hitFrame.x + 2, y: currentKey.hitFrame.y + 2)))
        #expect(controller.schemeChoiceMenu?.choose(nil) == true)
        #expect(controller.schemeChoiceMenu == nil)
        let language = try #require((root.accessibilityElements as? [UIAccessibilityElement])?.first { $0.accessibilityIdentifier == currentKey.accessibilityIdentifier })
        #expect(language.accessibilityCustomActions?.map(\.name) == IOSInputScheme.allCases.map(\.displayName))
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

    @Test func narrowPanelNavigationLabelsFitTheirRenderedKeys() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AppGroupStore(sharedDirectoryURL: nil, localDirectoryURL: directory)
        try store.save(IOSConfiguration().withScheme(.quanpin))
        let controller = OfflineKeyboardController()
        controller.configurationStore = store
        let paths = try IOSResourcePaths(dictionaryPath: testConfiguration().dictionaryPath)
        controller.resourcePaths = { paths }
        controller.loadViewIfNeeded()
        controller.interactionRouter?.activate(.key(.numbers))
        controller.renderKeyboard(traits: keyboardTraits(width: 402, height: 288))
        let root = try #require(controller.rootView)
        let keys = try #require(root.keyboardLayout).keys.filter {
            $0.action == .alphabet || $0.action == .symbols
        }
        #expect(keys.contains { $0.action == .alphabet })
        #expect(keys.contains { $0.action == .symbols })
        #expect(keys.count == 2)
        for key in keys {
            let width = (key.label as NSString).size(withAttributes: [.font: KeyboardKeyView.font(for: key, traits: root.traitCollection)]).width
            #expect(width <= key.visualFrame.width - 6)
        }
    }

    @Test func candidatePinyinVisibilityCannotChangeMarkedOrCommitText() {
        let frame = IOSFrame(generation: 1, sessionID: 1,
            preedit: [.init(text: "你", kind: .committed), .init(text: "hao", kind: .pending)],
            candidates: [], displayPinyin: "hao", commit: "你", hasMore: false,
            truncated: false, persistHint: 0, error: nil)
        let hidden = CandidateStripView.presentationFrame(frame, showsPinyin: false)
        #expect(hidden.panelEchoText == "你")
        #expect(hidden.commit == frame.commit)
        #expect(frame.markedText == "hao")
    }

    @Test func hiddenPinyinDoesNotLeakThroughEmptyCandidateFallback() throws {
        let controller = OfflineKeyboardController()
        let engine = ScriptedEngine()
        engine.frames = [testFrame(1, pending: "hao", display: "hao")]
        let paths = try IOSResourcePaths(dictionaryPath: testConfiguration().dictionaryPath)
        controller.resourcePaths = { paths }
        controller.configurationStore = AppGroupStore(sharedDirectoryURL: nil)
        controller.engineFactory = { _ in engine }
        controller.loadViewIfNeeded()
        let session = try #require(controller.session)
        try session.handle(.char(104, nowMs: 1))
        controller.renderKeyboard(traits: keyboardTraits())
        let root = try #require(controller.rootView)
        #expect(root.keyboardLayout?.candidateStrip.cells.isEmpty == true)
        #expect((root.accessibilityElements as? [UIAccessibilityElement])?.contains {
            $0.accessibilityIdentifier == "panel-echo"
        } == false)
        controller.viewWillDisappear(false)
    }

    /// The notice is read-only text: no cell, no candidate, and nothing for an empty code.
    @Test(arguments: [("", true, false), ("zz", true, true), ("zz", false, false)])
    func unmatchedAuxiliaryCodeShowsAReadOnlyNotice(_ code: String, _ active: Bool, _ shown: Bool) throws {
        let controller = OfflineKeyboardController(), engine = ScriptedEngine()
        engine.frames = [testFrame(1, pending: "hao", display: "hao").withAuxiliary(
            .init(enabled: true, available: true, active: active, trigger: ";", code: code), annotations: [])]
        let paths = try IOSResourcePaths(dictionaryPath: testConfiguration().dictionaryPath)
        controller.resourcePaths = { paths }
        controller.configurationStore = AppGroupStore(sharedDirectoryURL: nil)
        controller.engineFactory = { _ in engine }
        controller.loadViewIfNeeded()
        defer { controller.viewWillDisappear(false) }
        try #require(controller.session).handle(.char(104, nowMs: 1))
        controller.renderKeyboard(traits: keyboardTraits())
        let root = try #require(controller.rootView)
        let strip = try #require(root.keyboardLayout?.candidateStrip)
        #expect(strip.cells.isEmpty)
        let elements = try #require(root.accessibilityElements as? [UIAccessibilityElement])
        let notice = elements.first { $0.accessibilityIdentifier == "candidate-notice" }
        #expect(notice?.accessibilityLabel == (shown ? "无匹配候选" : nil))
        #expect(!elements.contains { $0.accessibilityIdentifier == "candidate-0" })
        if let notice {
            #expect(notice.accessibilityTraits == .staticText)
            #expect(notice.accessibilityFrameInContainerSpace.width >= 80)
            if let echo = strip.panelEchoFrame {
                #expect(!notice.accessibilityFrameInContainerSpace.intersects(echo.cgRect))
            }
        }
    }

    @Test func nonXiaoheSchemeUsesItsDisplayNameInActivationDiagnostic() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data(#"{"schemaVersion":2,"inputScheme":"ziranma"}"#.utf8)
            .write(to: directory.appendingPathComponent("config.json"))
        let controller = OfflineKeyboardController()
        controller.configurationStore = AppGroupStore(sharedDirectoryURL: directory)
        let paths = try IOSResourcePaths(dictionaryPath: testConfiguration().dictionaryPath)
        controller.resourcePaths = { paths }
        controller.loadViewIfNeeded()
        #expect(controller.activationDiagnostic.contains(IOSInputScheme.ziranma.displayName))
        controller.viewWillDisappear(false)
    }

    @Test func persistedL1SettingsReachTheNextActivationOnly() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let configurationURL = directory.appendingPathComponent("config.json")
        let first = """
        {"schemaVersion":2,"inputScheme":"ziguang","page_size":3,"jianpinEnabled":false,
        "fuzzy_z_zh":true,"learning_paused":true,"english_candidates_enabled":true,
        "emoji_candidates_enabled":true,"showPinyinInCandidates":true,
        "chinesePunctuationMode":"halfwidth","englishPunctuationMode":"fullwidth",
        "smartPunctuationEnabled":false}
        """
        try Data(first.utf8).write(to: configurationURL)

        let controller = OfflineKeyboardController()
        controller.configurationStore = AppGroupStore(sharedDirectoryURL: directory)
        let paths = try IOSResourcePaths(dictionaryPath: testConfiguration().dictionaryPath)
        controller.resourcePaths = { paths }
        var configurations: [IOSRustHostConfiguration] = []
        controller.engineFactory = { configuration in
            configurations.append(configuration)
            return ScriptedEngine()
        }
        controller.loadViewIfNeeded()
        let initial = try #require(configurations.first)
        #expect(initial.scheme == .ziguang && initial.pageSize == 5)
        #expect(!initial.jianpinEnabled && initial.fuzzyMask == IOSFuzzyRule.zZH.maskBit)
        #expect(!initial.learningEnabled && initial.englishCandidatesEnabled && initial.emojiCandidatesEnabled)
        #expect(initial.englishPath == nil && initial.emojiPath == nil)
        #expect(initial.showPinyinInCandidates && initial.chinesePunctuationMode == .halfwidth)

        try controller.session?.deactivate()
        #expect(configurations.count == 1)
        controller.viewWillAppear(false)
        #expect(configurations.count == 2)
        controller.viewWillDisappear(false)
    }

    @Test func interruptedCloudSaveKeepsPinyinCandidatesAndSchemePersistence() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AppGroupStore(sharedDirectoryURL: directory)
        try store.save(IOSConfiguration().withAI(masterEnabled: true, l2Enabled: true, provider: .cloud,
                                                  responseSpeed: .fast, consent: nil))
        try Data().write(to: directory.appendingPathComponent(".lingxi-cloud-changing"))
        let controller = OfflineKeyboardController()
        controller.configurationStore = store
        let paths = try IOSResourcePaths(dictionaryPath: testConfiguration().dictionaryPath)
        controller.resourcePaths = { paths }
        controller.loadViewIfNeeded()
        defer { controller.viewWillDisappear(false) }
        let session = try #require(controller.session)
        for key in "hao".utf8 { try session.handle(.char(key, nowMs: 1)) }
        #expect(session.frame?.candidates.contains { $0.text == "好" } == true)
        try session.handle(.reset(nowMs: 2))
        #expect(controller.selectScheme(.xiaohe))
        #expect(try store.load().scheme == .xiaohe)
        #expect(store.cloudChangePending)
    }

    @Test func keyboardSchemeMutationPreservesExternalPrivacyAndConsentRevocation() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AppGroupStore(sharedDirectoryURL: directory)
        let consent = IOSL2Consent(
            origin: "https://api.deepseek.com", policyRevision: 1,
            fieldScope: IOSL2Consent.requiredFieldScope, granted: true
        )
        let configuration = IOSConfiguration()
            .withAI(masterEnabled: true, l2Enabled: true, provider: .cloud,
                    responseSpeed: .fast, consent: consent)
        try store.save(configuration)
        let controller = OfflineKeyboardController()
        controller.configurationStore = store
        let paths = try IOSResourcePaths(dictionaryPath: testConfiguration().dictionaryPath)
        controller.resourcePaths = { paths }
        controller.loadViewIfNeeded()
        _ = try store.mutate { current in current.withPrivacyMode(true).withL2Consent(nil) }

        #expect(controller.selectScheme(.xiaohe))
        let final = try store.load()
        #expect(final.scheme == .xiaohe)
        #expect(final.privacyMode)
        #expect(final.l2Consent == nil)
        #expect(!controller.effectiveConfiguration.privacyMode)
        #expect(controller.effectiveConfiguration.l2Consent?.granted == true)
        controller.viewWillDisappear(false)
    }

    @Test func quickSchemeSelectionKeepsRuntimeAndPersistedFamilyLayoutInSync() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AppGroupStore(sharedDirectoryURL: directory)
        let controller = OfflineKeyboardController(), engine = ScriptedEngine()
        let paths = try IOSResourcePaths(dictionaryPath: testConfiguration().dictionaryPath)
        controller.configurationStore = store
        controller.resourcePaths = { paths }
        controller.engineFactory = { _ in engine }
        controller.loadViewIfNeeded()
        defer { controller.viewWillDisappear(false) }
        let router = try #require(controller.interactionRouter)
        router.activate(.toggle)
        router.scroll(by: 120)
        #expect(router.activate(.key(.emoji)))
        #expect(router.inputState.layer == .emoji)

        #expect(controller.selectScheme(.nineKey))
        #expect(router.inputState == KeyboardInputState())
        #expect(router.candidatesExpanded == false && router.candidateScrollOffset == 0)
        #expect(engine.schemes == [.nineKey])
        #expect(controller.effectiveConfiguration.inputMethod == .quanpin)
        #expect(controller.effectiveConfiguration.keyboardLayout == .nineKey)
        #expect(controller.effectiveConfiguration.inputScheme == .nineKey)
        let nineKey = try store.load()
        #expect(nineKey.inputMethod == .quanpin)
        #expect(nineKey.keyboardLayout == .nineKey)
        #expect(nineKey.inputScheme == .nineKey)

        #expect(controller.selectScheme(.xiaohe))
        #expect(engine.schemes == [.nineKey, .xiaohe])
        #expect(controller.effectiveConfiguration.inputMethod == .shuangpin)
        #expect(controller.effectiveConfiguration.keyboardLayout == .nineKey)
        #expect(controller.effectiveConfiguration.inputScheme == .xiaohe)
        let shuangpin = try store.load()
        #expect(shuangpin.inputMethod == .shuangpin)
        #expect(shuangpin.keyboardLayout == .nineKey)
        #expect(shuangpin.inputScheme == .xiaohe)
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
        let writes = controller.host.writes
        let inputState = router.inputState
        #expect(router.activate(.key(.globe)))
        #expect(controller.advances == 1)
        #expect(controller.host.writes == writes)
        #expect(router.inputState == inputState)
        #expect(session.engineEpoch == epoch && session.frame == frame)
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
