import LingxiIOSRustBridge
import LingxiIOSShared
import UIKit

/// Later touch/accessibility routing receives these controller actions, never proxy methods.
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
    var engineFactory: KeyboardSession.EngineFactory = { try RustFFIEngine(configuration: $0) }
    private(set) var session: KeyboardSession?
    private(set) var activationDiagnostic = ""
    private(set) var sessionError: KeyboardSessionError?

    var inputModeActions: KeyboardInputModeActions {
        KeyboardInputModeActions(advance: { [weak self] in self?.advanceToNextInputMode() },
            showList: { [weak self] view, event in self?.handleInputModeList(from: view, with: event) })
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        activateSession()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        activateSession()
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
            session = KeyboardSession(proxy: TextDocumentProxyAdapter { [unowned self] in self.textDocumentProxy },
                                      makeEngine: engineFactory)
        }
        let loaded = configurationStore.loadForActivation()
        sessionError = nil
        // Shared store errors describe only failures; this caller owns the actual effective state.
        let scheme = loaded.configuration.scheme == .xiaohe ? "小鹤双拼" : "全拼"
        activationDiagnostic = "本地离线 L1：\(scheme)。"
        if let issue = loaded.issue { activationDiagnostic += issue.localizedDescription }
        do {
            let paths = try resourcePaths()
            if paths.learningStorageUnavailable { activationDiagnostic += "学习存储不可用，本次仅在内存中学习。" }
            let configuration = try IOSRustHostConfiguration(dictionaryPath: paths.dictionaryPath,
                learningDirectoryPath: paths.learningDirectoryPath, scheme: loaded.configuration.scheme)
            try session?.activate(configuration: configuration, nowMs: Self.nowMs)
        } catch {
            if let error = error as? KeyboardSessionError { sessionError = error }
            activationDiagnostic = "本地词库或输入引擎不可用；未启动 L1。"
        }
    }

    private func observeContext() {
        do { try session?.contextDidChange(nowMs: Self.nowMs) }
        catch { sessionError = error }
    }

    private func deactivateSession() {
        do { try session?.deactivate() }
        catch { sessionError = error }
    }

    // Time is supplied by Swift; Rust never reads clocks or owns lifecycle timers.
    private static var nowMs: UInt64 { UInt64(ProcessInfo.processInfo.systemUptime * 1_000) }
}
