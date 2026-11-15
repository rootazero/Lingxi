import LingxiIOSAI
import LingxiIOSLayout
import LingxiIOSRustBridge
import LingxiIOSShared
import UIKit
import os.log

@MainActor
struct KeyboardInputModeActions {
    let advance: () -> Void
    let showList: (UIView, UIEvent) -> Void
}

class LingxiKeyboardViewController: UIInputViewController {
    var configurationStore = AppGroupStore(
        sharedDirectoryURL: AppGroupStore.sharedContainerURL(),
        localDirectoryURL: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("LingxiKeyboard", isDirectory: true))
    var resourcePaths: @MainActor () throws(IOSResourceError) -> IOSResourcePaths = {
        try IOSResourcePaths.forKeyboard(sharedDirectoryURL: AppGroupStore.sharedContainerURL())
    }
    var engineFactory: KeyboardSession.EngineFactory = {
        try RustFFIEngine(configuration: $0, statisticsDayProvider: { IOSStatisticsDay.current() })
    }
    final var monotonicMilliseconds: KeyboardAIContext.Clock = { UInt64(ProcessInfo.processInfo.systemUptime * 1_000) }
    final var aiScheduler: KeyboardAIContext.Scheduler = KeyboardAIContext.scheduleTimer
    final var aiRuntimeFactory: KeyboardAIContext.RuntimeFactory?
    private var isRendering = false
    private(set) var session: KeyboardSession?
    private(set) var activationDiagnostic = ""
    private(set) var sessionError: KeyboardSessionError?
    private(set) var interactionRouter: KeyboardInteractionRouter?
    private(set) var rootView: KeyboardRootView?
    private(set) var effectiveConfiguration = IOSConfiguration()
    private(set) var configurationSaveDiagnostic: String?
    private(set) var schemeChoiceMenu: UIAlertController?
    private var effectiveStore: AppGroupStore?
    private var configurationSignal: IOSConfigurationLiveSignal?
    private var processScheme: IOSInputScheme?
    private var fallbackDiagnostic: String?
    private var noLearningDiagnostic: String?
    private var auxiliaryDiagnostic: String?
    private var maintenanceDiagnostic: String?
    private var idleTask: Task<Void, Never>?
    private var idleTaskEpoch: UInt64?
    private var heightConstraint: NSLayoutConstraint?

    var inputModeActions: KeyboardInputModeActions {
        KeyboardInputModeActions(advance: { [weak self] in self?.advanceToNextInputMode() },
            showList: { [weak self] view, event in self?.handleInputModeList(from: view, with: event) })
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        inputView?.allowsSelfSizing = true
        // Control keyboard height at the view level so the system respects allowsSelfSizing.
        // A constraint on a subview (root) cannot propagate its height up to UIKit's keyboard
        // measurement; the constraint must live on self.view / self.inputView directly.
        let viewHeight = view.heightAnchor.constraint(equalToConstant: preferredKeyboardHeight)
        viewHeight.priority = .required
        viewHeight.isActive = true
        viewHeightConstraint = viewHeight
        activateSession()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        activateSession()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let target = preferredKeyboardHeight
        if viewHeightConstraint?.constant != target { viewHeightConstraint?.constant = target }
        if heightConstraint?.constant != target { heightConstraint?.constant = target }
        refreshKeyboard()
    }

    // View-level height constraint (on self.view / inputView) for allowsSelfSizing keyboard height.
    private var viewHeightConstraint: NSLayoutConstraint?
    private var preferredKeyboardHeight: CGFloat {
        // Total keyboard view heights measured against iOS 27.2 native keyboard on iPhone 18 Pro at 3x.
        // Native: 328pt total (294pt usable after 34pt safe-area bottom).
        // iPad budgets are unchanged.
        traitCollection.userInterfaceIdiom == .pad ? (view.bounds.width >= 950 ? 403 : 340) : 328
    }

    override func viewWillDisappear(_ animated: Bool) {
        deactivateSession()
        super.viewWillDisappear(animated)
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        if viewIfLoaded?.window == nil { deactivateSession() }
    }

    override func textDidChange(_ textInput: (any UITextInput)?) {
        super.textDidChange(textInput)
        observeContext()
    }

    override func selectionDidChange(_ textInput: (any UITextInput)?) {
        super.selectionDidChange(textInput)
        observeContext()
    }

    private func activateSession() {
        guard session?.isActive != true else { return }
        if session == nil {
            session = KeyboardSession(
                proxy: TextDocumentProxyAdapter { [unowned self] in self.textDocumentProxy },
                makeEngine: engineFactory,
                configurationRevisionReader: { [weak self] in self?.configurationSignal?.currentRevision() }
            )
            session?.onPresentationChange = { [weak self] in self?.refreshKeyboard() }
        }
        let loaded = configurationStore.loadForActivation()
        effectiveStore = loaded.store
        configurationSignal = loaded.liveSignal
        effectiveConfiguration = processScheme.map { loaded.configuration.withScheme($0) } ?? loaded.configuration
        sessionError = nil
        maintenanceDiagnostic = nil
        noLearningDiagnostic = nil
        auxiliaryDiagnostic = nil
        fallbackDiagnostic = loaded.issue?.localizedDescription
        let scheme = effectiveConfiguration.scheme.displayName
        activationDiagnostic = "本地离线 L1：\(scheme)。键盘扩展不录音；语音请使用系统听写或主 App。"
        if let issue = loaded.issue { activationDiagnostic += issue.localizedDescription }
        do {
            let paths = try resourcePaths()
            NSLog("[LingxiKeyboard] Resource paths: dict=%@, domain=%@, learning=%@",
                  paths.dictionaryPath, paths.domainPath ?? "nil", paths.learningDirectoryPath ?? "nil")
            if paths.learningStorageUnavailable {
                let message = "学习存储不可用，本次未启用学习。"
                activationDiagnostic += message
                noLearningDiagnostic = message
            }
            let configuration = try IOSRustHostConfiguration(resources: paths, configuration: effectiveConfiguration)
            NSLog("[LingxiKeyboard] Configuration created, calling session.activate")
            try session?.activate(configuration: configuration, nowMs: monotonicMilliseconds())
            if let diagnostic = session?.learningDiagnostic {
                activationDiagnostic += diagnostic
                noLearningDiagnostic = diagnostic
            }
            auxiliaryDiagnostic = session?.auxiliaryDiagnostic
            if let diagnostic = auxiliaryDiagnostic { activationDiagnostic += diagnostic }
            session?.connectAI(configuration: effectiveConfiguration, clock: monotonicMilliseconds,
                platform: { [weak self] in
                    guard let self else { return (true, false) }
                    return (self.aiContextIsSensitive, self.hasFullAccess)
                }, schedule: aiScheduler, runtime: aiRuntimeFactory)
            NSLog("[LingxiKeyboard] Session activated successfully, isActive=%@", session?.isActive == true ? "true" : "false")
        } catch {
            NSLog("[LingxiKeyboard] Activation failed: %@", String(describing: error))
            if let error = error as? KeyboardSessionError { sessionError = error }
            activationDiagnostic = "本地词库或输入引擎不可用；未启动 L1。"
        }
        installCanvas()
        refreshKeyboard()
    }

    @discardableResult
    func selectScheme(_ scheme: IOSInputScheme) -> Bool {
        guard let session, session.isActive else { return false }
        do { try session.setScheme(scheme, nowMs: monotonicMilliseconds()) }
        catch { sessionError = error; refreshKeyboard(); return false }
        effectiveConfiguration = effectiveConfiguration.withScheme(scheme)
        do {
            guard let effectiveStore else { throw IOSConfigurationStoreError.sharedContainerUnavailable }
            _ = try effectiveStore.mutate { $0.withScheme(scheme) }
            processScheme = nil
            configurationSaveDiagnostic = nil
        } catch {
            processScheme = scheme
            configurationSaveDiagnostic = "方案仅用于本次进程，未保存：\(error.localizedDescription)"
        }
        rootView?.cancelTouches()
        refreshKeyboard()
        UIAccessibility.post(notification: .announcement,
            argument: configurationSaveDiagnostic ?? "已切换\(scheme.displayName)")
        return true
    }

    private func showSchemeChoices(in rect: CGRect) {
        let menu = UIAlertController(title: "拼音方案", message: nil, preferredStyle: .actionSheet)
        for scheme in IOSInputScheme.allCases {
            menu.addAction(UIAlertAction(title: scheme.displayName, style: .default) { [weak self] _ in
                self?.selectScheme(scheme)
            })
        }
        menu.addAction(UIAlertAction(title: "取消", style: .cancel))
        menu.popoverPresentationController?.sourceView = rootView
        menu.popoverPresentationController?.sourceRect = rect
        schemeChoiceMenu = menu
        present(menu, animated: true)
    }

    private func installCanvas() {
        guard let session else { return }
        interactionRouter?.deactivate()
        rootView?.cancelTouches()
        heightConstraint?.isActive = false
        rootView?.removeFromSuperview()
        let router = KeyboardInteractionRouter(session: session, inputModeActions: inputModeActions,
            hide: { [weak self] in self?.dismissKeyboard() }, nowMs: { [weak self] in self?.monotonicMilliseconds() ?? 0 })
        router.onSchemeChoices = { [weak self] in self?.showSchemeChoices(in: $0) }
        router.onSelectScheme = { [weak self] in self?.selectScheme($0) ?? false }
        let root = KeyboardRootView(router: router)
        root.translatesAutoresizingMaskIntoConstraints = false
        rootView = root
        interactionRouter = router
        view.addSubview(root)
        // Drive keyboard height through the hosted canvas, not the system-owned input view.
        // root fills the view exactly (required top+bottom+leading+trailing) so root.bounds
        // always matches view.bounds and key drawing lands in the correct screen position.
        // Height is controlled via the view-level viewHeightConstraint set in viewDidLoad.
        let height = root.heightAnchor.constraint(equalToConstant: preferredKeyboardHeight)
        height.priority = .init(999)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            root.topAnchor.constraint(equalTo: view.topAnchor),
            root.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            height
        ])
        heightConstraint = height
        router.onChange = { [weak self, weak router] in
            guard let self, let router, self.interactionRouter === router else { return }
            self.sessionError = router.lastError
            self.refreshKeyboard()
            if let diagnostic = router.diagnostic {
                UIAccessibility.post(notification: .announcement, argument: diagnostic)
            }
        }
        root.onTraitsChange = { [weak self, weak root] in
            guard let self, self.rootView === root else { return }
            self.refreshKeyboard()
        }
    }

    private func refreshKeyboard() {
        guard let root = rootView else { return }
        // An extension's hosted window need not belong to UIApplication.connectedScenes.
        // Use this view's screen, never a process-global screen or an invented viewport.
        let size = view.window?.windowScene?.effectiveGeometry.coordinateSpace.bounds.size
            ?? view.window?.screen.bounds.size ?? .zero
        let insets = view.safeAreaInsets
        os_log(.info, log: OSLog(subsystem: "com.lingxi.app.keyboard", category: "layout"),
               "refreshKeyboard viewport=(%g,%g), canvas=(%g,%g), view=(%g,%g)",
               size.width, size.height, root.bounds.width, root.bounds.height, view.bounds.width, view.bounds.height)
        let idiom: KeyboardTraits.Idiom = switch traitCollection.userInterfaceIdiom {
        case .phone: .phone; case .pad: .pad; default: .other
        }
        let category = traitCollection.preferredContentSizeCategory
        let contentSize: KeyboardTraits.ContentSize = category.isAccessibilityCategory ? .accessibility :
            ([UIContentSizeCategory.extraSmall, .small, .medium].contains(category) ? .small : .large)
        // Fall back to preferredKeyboardHeight on the first render before AutoLayout resolves root.bounds.
        let availableHeight = root.bounds.height > 0 ? root.bounds.height : preferredKeyboardHeight
        let canvasWidth = root.bounds.width > 0 ? root.bounds.width : view.bounds.width
        let traits = KeyboardTraits(idiom: idiom,
            hostViewport: .init(width: size.width, height: size.height),
            canvasWidth: canvasWidth, availableHeight: availableHeight,
            safeArea: .init(top: insets.top, left: insets.left, bottom: insets.bottom, right: insets.right),
            appearance: traitCollection.userInterfaceStyle == .dark ? .dark : .light,
            contrast: traitCollection.accessibilityContrast == .high ? .high : .normal,
            contentSize: contentSize, inputContext: inputContext,
            returnAction: session?.returnAction ?? .unsupported)
        renderKeyboard(traits: traits)
    }

    private var inputContext: KeyboardTraits.InputContext {
        Self.inputContext(for: textDocumentProxy.keyboardType ?? .default)
    }

    static func inputContext(for keyboardType: UIKeyboardType) -> KeyboardTraits.InputContext {
        switch keyboardType {
        case .default, .asciiCapable, .webSearch, .URL: .text
        case .numberPad, .decimalPad, .phonePad, .asciiCapableNumberPad, .numbersAndPunctuation: .number
        case .emailAddress: .email
        default: .other
        }
    }

    private var aiContextIsSensitive: Bool {
        let proxy = textDocumentProxy
        guard proxy.isSecureTextEntry == false, let type = proxy.keyboardType,
              [.default, .asciiCapable, .webSearch].contains(type) else { return true }
        let sensitiveTypes: [UITextContentType] = [.password, .newPassword, .oneTimeCode, .creditCardNumber,
            .creditCardSecurityCode, .creditCardExpiration, .creditCardExpirationMonth, .creditCardExpirationYear]
        return proxy.textContentType.map { sensitiveTypes.contains($0) } ?? false
    }

    /// UIKit supplies traits; Session supplies the only current frame and rendered token snapshot.
    func renderKeyboard(traits: KeyboardTraits) {
        guard !isRendering, let root = rootView, let router = interactionRouter, let session else { return }
        isRendering = true
        defer { isRendering = false }
        session.ai?.refreshPlatformContext()
        let frame = session.aiCoordinator?.promotionFrame ?? session.frame ?? IOSFrame(generation: 0, sessionID: 0, preedit: [], candidates: [],
            windowStart: 0, commit: nil, hasMore: false, truncated: false, persistHint: 0, error: nil)
        let presentationFrame = CandidateStripView.presentationFrame(frame,
            showsPinyin: effectiveConfiguration.showPinyinInCandidates)
        let widths = CandidateStripView.measuredWidths(frame: presentationFrame, traits: root.traitCollection)
        let status = KeyboardStatusPresentation.make(fallback: fallbackDiagnostic, noLearning: noLearningDiagnostic,
            processOnly: configurationSaveDiagnostic, noRetry: maintenanceDiagnostic,
            error: sessionError ?? router.lastError, inactive: session.isActive ? nil : activationDiagnostic,
            auxiliary: auxiliaryDiagnostic)
        root.statusMessage = status?.explanation
        root.statusSummary = status?.visibleText
        // Measure canonical L1 at rest, never the scrolled/expanded/AI-modified row.
        let baselineFrame = CandidateStripView.presentationFrame(session.ai?.baselineFrame ?? frame,
            showsPinyin: effectiveConfiguration.showPinyinInCandidates)
        let baseline = KeyboardLayout.make(traits: traits, frame: baselineFrame,
            candidateTextWidths: CandidateStripView.measuredWidths(frame: baselineFrame, traits: root.traitCollection),
            showsDiagnostic: root.statusMessage != nil, showsPanelEcho: !baselineFrame.panelEchoText.isEmpty,
            wideDiagnostic: status?.wide == true, scheme: effectiveConfiguration.scheme)
        if baseline.mode != .unsupported {
            session.ai?.measure(UInt32(baseline.candidateStrip.cells.filter { $0.hitFrame.width > 0 && $0.hitFrame.height > 0 }.count))
        }
        let items = session.ai?.items ?? frame.candidates.map(IOSCandidatePresentation.init)
        let layout = KeyboardLayout.make(traits: traits, frame: presentationFrame,
            candidateScrollOffset: router.candidateScrollOffset, candidateTextWidths: widths,
            candidatesExpanded: router.candidatesExpanded, inputState: router.inputState,
            literalPolicy: session.literalPolicy.withConfiguration(effectiveConfiguration), textEnabled: session.isActive,
            revealHighlight: router.revealHighlight, showsDiagnostic: root.statusMessage != nil,
            showsPanelEcho: !presentationFrame.panelEchoText.isEmpty, wideDiagnostic: status?.wide == true,
            candidateItems: items, candidateItemWidths: CandidateStripView.measuredWidths(items: items, traits: root.traitCollection),
            spaceLabel: effectiveConfiguration.scheme == .quanpin ? "拼" : "双", scheme: effectiveConfiguration.scheme)
        if layout.mode == .unsupported && session.isActive {
            root.statusMessage = "当前键盘形态暂不支持，请切换或收起键盘。"
            root.statusSummary = "请切换键盘"
        }
        root.render(layout: layout, frame: presentationFrame, tokens: session.candidateTokens)
        scheduleIdleMaintenance()
    }

    private func scheduleIdleMaintenance() {
        guard maintenanceDiagnostic == nil, let session, session.isActive, !session.hasComposition, session.hasPendingPersistence else {
            idleTask?.cancel(); idleTask = nil; idleTaskEpoch = nil; return
        }
        guard idleTask == nil || idleTaskEpoch != session.engineEpoch else { return }
        idleTask?.cancel()
        let epoch = session.engineEpoch
        idleTaskEpoch = epoch
        idleTask = Task { @MainActor [weak self, weak session] in
            do { try await Task.sleep(for: .milliseconds(100)) }
            catch { return } // Cancellation is the expected deactivation path.
            guard let self, let session, self.session === session, session.engineEpoch == epoch,
                  session.isActive, !session.hasComposition, !Task.isCancelled else { return }
            self.idleTask = nil
            self.idleTaskEpoch = nil
            do throws(KeyboardSessionError) { try session.performIdleMaintenance(nowMs: monotonicMilliseconds()) }
            catch {
                // Keep L1 available, expose failure immediately, and don't rearm from this refresh.
                self.sessionError = error
                self.maintenanceDiagnostic = "学习保存失败；重新启用键盘前不再自动重试。"
                self.refreshKeyboard()
                UIAccessibility.post(notification: .announcement, argument: self.maintenanceDiagnostic)
            }
        }
    }

    private func observeContext() {
        do { try session?.contextDidChange(nowMs: monotonicMilliseconds()) }
        catch { sessionError = error }
        refreshKeyboard()
    }

    private func deactivateSession() {
        idleTask?.cancel(); idleTask = nil; idleTaskEpoch = nil
        interactionRouter?.deactivate()
        rootView?.cancelTouches()
        do { try session?.deactivate() }
        catch { sessionError = error }
    }

}
