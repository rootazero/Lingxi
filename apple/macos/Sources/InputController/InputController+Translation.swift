import AppKit
import AIProvider
import CloudAI
import HostSupport
import InputMethodKit
import RustHostBridge
import TranslationContracts

extension InputController {
    @MainActor
    func setUtilityInputMode(_ mode: InputMode) {
        guard let client = hostContext.sync({ session?.client }), let bridge else { return }
        let previousMode = inputMode
        defer { if previousMode != inputMode { trackB?.reset() } }
        if mode == .translation {
            guard !secureInputProvider() else { return }
            do {
                let update = try bridge.utilities(.translationEnter, context: translationContext(client))
                guard update.utility.mode == .translation else { NSSound.beep(); return }
                inputMode = .translation
                hostContext.sync { utilityFrameSnapshot = update.utility }
                panel.hide(preserveComposition: true)
                client.setMarkedText("", selectionRange: NSRange(location: 0, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
                configureTranslation(client: client)
                runTranslationCommand(.translationLanguage(TranslationLanguage(rawValue: config.translationTargetLanguage) ?? .en), client: client)
                runTranslationCommand(.translationChangeSource(TranslationSourceMode(rawValue: config.translationSourceMode) ?? .chinesePinyin), client: client)
            } catch { NSSound.beep() }
            return
        }
        if inputMode == .translation {
            runTranslationCommand(.translationDismiss, client: client)
            translationExecutor?.cancelAll()
            translationPanel?.close()
        }
        inputMode = mode
    }

    @MainActor
    func refreshTranslationSettings() {
        guard inputMode == .translation, let client = hostContext.sync({ session?.client }) else { return }
        configureTranslation(client: client)
    }

    @MainActor
    func configureTranslation(client: any IMKTextInput) {
        translationExecutor?.cancelAll()
        translationLastEffects = []
        translationProviderRevision &+= 1
        let settings = config
        let approved = try? TranslationEndpointPolicy.validate(endpoint: settings.cloudEndpoint,
                                                              approval: settings.translationEndpointApproval)
        let cloudConfigured = !cloudSettingsFault && settings.provider == .cloud && approved != nil
            && (["127.0.0.1", "::1", "[::1]"].contains(approved?.host ?? "")
                || !(settings.cloudApiKey ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            && !settings.cloudModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let local = localTranslationOverride
        let configured = settings.provider == .cloud ? cloudConfigured
            : local != nil || FileManager.default.fileExists(atPath: HYMTModelCatalog.installedURL.path)
        let secureInputProvider = self.secureInputProvider
        let service = cloudTranslationService
        let store = configStore
        let savedGate: @MainActor @Sendable () -> Bool = {
            guard cloudConfigured, !store.cloudSuspended, !secureInputProvider(),
                  let saved = try? store.load() else { return false }
            return saved.provider == .cloud && saved.aiEnabled && !saved.privacyMode
                && saved.cloudEndpoint == settings.cloudEndpoint && saved.cloudModel == settings.cloudModel
                && saved.cloudApiKey == settings.cloudApiKey && saved.translationEndpointApproval == settings.translationEndpointApproval
        }
        translationExecutor = TranslationExecutor(run: { request, onPhase in
            guard !secureInputProvider() else { throw CloudTranslationError.notConfigured }
            if request.providerKind == .local {
                if let local { return try await local(request, onPhase) }
                return try await LocalTranslationService.shared.translate(request, onPhase: onPhase)
            }
            return try await service.translate(request, endpoint: settings.cloudEndpoint,
                approval: settings.translationEndpointApproval, model: settings.cloudModel, apiKey: settings.cloudApiKey,
                enabled: settings.aiEnabled, secure: secureInputProvider(), savedGate: savedGate)
        }, send: { [weak self] command in
            guard let self, self.inputMode == .translation,
                  let client = self.hostContext.sync({ self.session?.client }),
                  self.translationTarget == self.utilityTargetToken(client), !self.secureInputProvider() else {
                self?.translationExecutor?.cancelAll(); return
            }
            if case .translationResult = command, settings.provider == .cloud, !savedGate() { return }
            self.runTranslationCommand(command, client: client)
        })
        translationTarget = utilityTargetToken(client)
        runTranslationCommand(.translationConfigure(enabled: settings.aiEnabled, configured: configured,
            providerKind: settings.provider == .cloud ? .cloud : .local, providerRevision: translationProviderRevision,
            fullAccess: true), client: client)
    }

    @MainActor
    func runTranslationCommand(_ command: UtilityCommand, client: any IMKTextInput) {
        guard let bridge else { return }
        do {
            let update = try bridge.utilities(command, context: translationContext(client))
            hostContext.sync { utilityFrameSnapshot = update.utility }
            translationNormalFrame = update.frame
            applyUtilityState(client: client)
            if update.utility.mode != .translation {
                inputMode = .chinese
                translationPanel?.close()
                translationExecutor?.cancelAll()
                _ = apply(frame: update.frame, client: client)
            }
        } catch { NSSound.beep() }
    }

    @MainActor
    func presentTranslation(_ snapshot: UtilityFrameSnapshot, client: any IMKTextInput) {
        if let draft = snapshot.translation, snapshot.mode == .translation {
            if translationPanel == nil {
                let controller = TranslationPanelController()
                controller.onCommand = { [weak self] command in
                    guard let self, let client = self.hostContext.sync({ self.session?.client }),
                          self.translationTarget == self.utilityTargetToken(client) else { return }
                    self.runTranslationCommand(command, client: client)
                }
                controller.onSettings = { TranslationSettingsController.shared.show() }
                translationPanel = controller
            }
            translationPanel?.render(draft, frame: translationNormalFrame, anchor: cursorRect(for: client, markedLength: 0))
        }
        let effects = snapshot.translationEffects ?? []
        if effects != translationLastEffects {
            translationLastEffects = effects
            translationExecutor?.consume(effects)
        }
        if snapshot.commitPlan?.origin == "translation" { translationPanel?.close() }
    }

    @MainActor
    func handleTranslationKey(_ event: NSEvent, client: (any IMKTextInput)?) -> Bool? {
        guard inputMode == .translation else { return nil }
        guard let client, translationTarget == utilityTargetToken(client), !secureInputProvider() else {
            translationExecutor?.cancelAll(); translationPanel?.close()
            if let client { runTranslationCommand(.privacyChanged(true), client: client) }
            inputMode = .chinese
            return false
        }
        guard let snapshot = translationPanel?.snapshot else { return true }
        let pending = !snapshot.pendingPinyin.isEmpty
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "v" {
            // This explicit paste gesture reads only plain text into the private draft.
            guard !pending, let text = NSPasteboard.general.string(forType: .string),
                  text.unicodeScalars.count + snapshot.draft.unicodeScalars.count <= 4096 else { NSSound.beep(); return true }
            runTranslationCommand(.translationEdit(revision: snapshot.sourceRevision, start: snapshot.cursorScalar,
                end: snapshot.cursorScalar, replacement: text), client: client)
            return true
        }
        if !event.modifierFlags.isDisjoint(with: [.command, .control]) { return false }
        switch event.keyCode {
        case 53:
            runTranslationCommand(.translationDismiss, client: client)
        case 36, 76:
            runTranslationCommand(pending ? .input(.space) : .translationCommit, client: client)
        case 49 where pending:
            runTranslationCommand(.input(.space), client: client)
        case 125 where pending: runTranslationCommand(.move(1), client: client)
        case 126 where pending: runTranslationCommand(.move(-1), client: client)
        case 51 where pending: runTranslationCommand(.input(.backspace), client: client)
        case 123, 124, 51, 117:
            guard !pending else { NSSound.beep(); return true }
            let scalars = Array(snapshot.draft.unicodeScalars)
            let at = min(snapshot.cursorScalar, scalars.count)
            let before = String(String.UnicodeScalarView(scalars.prefix(at)))
            let after = String(String.UnicodeScalarView(scalars.dropFirst(at)))
            let previous = at - (before.last.map { String($0).unicodeScalars.count } ?? 0)
            let next = at + (after.first.map { String($0).unicodeScalars.count } ?? 0)
            let start = event.keyCode == 51 || event.keyCode == 123 ? previous : at
            let end = event.keyCode == 117 ? next : at
            let cursor = event.keyCode == 124 ? next : start
            runTranslationCommand(.translationEdit(revision: snapshot.sourceRevision,
                start: event.keyCode == 123 || event.keyCode == 124 ? cursor : start,
                end: event.keyCode == 123 || event.keyCode == 124 ? cursor : end, replacement: ""), client: client)
        default:
            guard let text = event.characters, !text.isEmpty,
                  text.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { return true }
            if snapshot.sourceMode == .chinesePinyin, text.utf8.count == 1,
               let value = text.utf8.first, (65...90).contains(value) || (97...122).contains(value) || value == 39 {
                runTranslationCommand(.input(.char(value)), client: client)
            } else if pending, text.count == 1, let number = Int(text), (1...6).contains(number) {
                translationPanel?.choose(number - 1)
            } else if !pending {
                runTranslationCommand(.translationEdit(revision: snapshot.sourceRevision, start: snapshot.cursorScalar,
                    end: snapshot.cursorScalar, replacement: text), client: client)
            }
        }
        return true
    }

    private func translationContext(_ client: any IMKTextInput) -> UtilityContext {
        .init(nowMs: Self.monotonicMilliseconds(), targetToken: utilityTargetToken(client), secure: secureInputProvider())
    }
}
