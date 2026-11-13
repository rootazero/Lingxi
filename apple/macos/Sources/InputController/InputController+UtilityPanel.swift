import AppKit
import HostSupport
import InputMethodKit
import RustHostBridge

extension InputController {
    @MainActor
    func handleUtilityKey(_ event: NSEvent, client: (any IMKTextInput)?) -> Bool? {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if modifiers == .command, event.charactersIgnoringModifiers == "." {
            guard let client, bridge != nil, !SecureInputState.isSecure() else { return false }
            guard !hostContext.sync({ session?.hasComposition ?? false }) else { NSSound.beep(); return true }
            openUtilityPanel(.emoji, client: client)
            return true
        }
        guard utilityPanelController?.snapshot != nil else { return nil }
        guard let client, utilityPanelTarget == utilityTargetToken(client), !SecureInputState.isSecure() else {
            dismissUtilityPanel()
            return nil
        }
        if !modifiers.isDisjoint(with: [.command, .control]) {
            runUtilityCommand(.close, client: client)
            return false
        }
        switch event.keyCode {
        case 53: runUtilityCommand(.close, client: client)
        case 125: runUtilityCommand(.move(1), client: client)
        case 126: runUtilityCommand(.move(-1), client: client)
        case 121: runUtilityCommand(.page(1), client: client)
        case 116: runUtilityCommand(.page(-1), client: client)
        case 36, 76, 49:
            if let snapshot = utilityPanelController?.snapshot, let index = snapshot.selectedIndex,
               snapshot.items.indices.contains(index) { utilityPanelController?.choose(token: snapshot.items[index].token) }
        case 51:
            var query = utilityPanelController?.snapshot?.query ?? ""
            if !query.isEmpty { query.removeLast() }
            searchUtilityCatalog(query, client: client)
        default:
            if let text = event.characters, !text.isEmpty,
               text.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) {
                let query = (utilityPanelController?.snapshot?.query ?? "") + text
                if query.unicodeScalars.count <= 256 { searchUtilityCatalog(query, client: client) }
            }
        }
        return true
    }

    @MainActor
    func openUtilityPanel(_ kind: UtilityKind, client: any IMKTextInput) {
        guard !SecureInputState.isSecure() else { return }
        if utilityPanelController == nil {
            let panel = UtilityPanelController()
            panel.onCommand = { [weak self] command in
                guard let self, let client = self.hostContext.sync({ self.session?.client }),
                      self.utilityPanelTarget == self.utilityTargetToken(client) else { return }
                if case .open(let kind) = command { self.openUtilityPanel(kind, client: client); return }
                self.runUtilityCommand(command, client: client)
                if case .page = command { self.supplyRequestedCatalogBodies(client: client) }
            }
            panel.onEditPhrases = { [weak self] in
                if let self, let client = self.hostContext.sync({ self.session?.client }) {
                    self.runUtilityCommand(.close, client: client)
                }
                InputUtilityServices.showPhraseManager()
            }
            utilityPanelController = panel
        }
        utilityPanelTarget = utilityTargetToken(client)
        if kind == .emoji || kind == .symbol {
            if let url = HostConfig.defaultEmojiSearchURL(configurationDirectory: configStore.directoryURL),
               let data = try? Data(contentsOf: url), data.count <= 8 * 1024 * 1024,
               let resource = String(data: data, encoding: .utf8) {
                runUtilityCommand(.loadEmojiSearch(resource), client: client)
            }
        }
        runUtilityCommand(.open(kind), client: client)
        utilityPanelController?.openState(kind)
        if kind == .clipboard || kind == .phrase { searchUtilityCatalog("", client: client) }
    }

    @MainActor
    func runUtilityCommand(_ command: UtilityCommand, client: any IMKTextInput) {
        guard let bridge else { return }
        let secure = SecureInputState.isSecure()
        do {
            let update = try bridge.utilities(command, context: .init(nowMs: Self.monotonicMilliseconds(),
                targetToken: utilityTargetToken(client), secure: secure))
            hostContext.sync { utilityFrameSnapshot = update.utility }
            applyUtilityState(client: client)
        } catch {
            dismissUtilityPanel()
        }
    }

    @MainActor
    func presentUtilitySnapshot(_ snapshot: UtilityFrameSnapshot, client: any IMKTextInput) {
        guard snapshot.mode == .tool else { dismissUtilityPanel(); return }
        if utilityPanelController == nil { openUtilityPanel(.emoji, client: client); return }
        utilityPanelTarget = utilityTargetToken(client)
        panel.hide(preserveComposition: true)
        utilityPanelController?.render(snapshot, anchor: cursorRect(for: client, markedLength: 0))
    }

    @MainActor
    func startUtilityRefreshIfNeeded() {
        guard utilityRefreshTimer == nil, config.dateTimeCandidatesEnabled,
              panel.visibleSnapshot != nil else { return }
        utilityRefreshTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            nonisolated(unsafe) let controller = self
            MainActor.assumeIsolated {
                guard let self = controller else { return }
                guard self.config.dateTimeCandidatesEnabled, self.panel.visibleSnapshot != nil,
                      let client = self.hostContext.sync({ self.session?.isActive == true ? self.session?.client : nil }),
                      !SecureInputState.isSecure() else {
                    self.utilityRefreshTimer?.invalidate()
                    self.utilityRefreshTimer = nil
                    return
                }
                if let update = try? self.bridge?.utilities(.dateTime(Self.utilityDateTime()),
                    context: .init(nowMs: Self.monotonicMilliseconds(), targetToken: self.utilityTargetToken(client), secure: false)) {
                    _ = self.apply(frame: update.frame, client: client)
                }
            }
        }
    }

    @MainActor
    func dismissUtilityPanel() {
        utilityPanelController?.close()
        utilityPanelTarget = nil
        utilityPanelItems = []
        utilityCatalogIdentity = nil
    }

    @MainActor
    func searchUtilityCatalog(_ query: String, client: any IMKTextInput) {
        guard let kind = utilityPanelController?.kind else { return }
        if kind == .emoji || kind == .symbol { runUtilityCommand(.search(query), client: client); return }
        guard !SecureInputState.isSecure() else { dismissUtilityPanel(); return }
        do {
            if kind == .clipboard {
                utilityPanelItems = InputUtilityServices.clipboardHistory.items.map {
                    UtilityCatalogItem(id: $0.id.uuidString, label: String($0.text.prefix(80)), text: $0.text, kind: .clipboard)
                }
            } else {
                utilityPanelItems = try InputUtilityServices.customPhrases.load().map {
                    UtilityCatalogItem(id: $0.id.uuidString, label: $0.abbreviation + " " + $0.name, text: $0.text, kind: .phrase,
                        abbreviation: $0.abbreviation, name: $0.name)
                }
            }
            utilitySearchID &+= 1
            let id = utilitySearchID
            utilityCatalogIdentity = (id, id)
            runUtilityCommand(.beginCatalogSearch(searchID: id, catalogRevision: id, query: query), client: client)
            if utilityPanelItems.isEmpty { runUtilityCommand(.searchCatalogBatch(searchID: id, items: [], complete: true), client: client) }
            for start in stride(from: 0, to: utilityPanelItems.count, by: 50) {
                let end = min(start + 50, utilityPanelItems.count)
                runUtilityCommand(.searchCatalogBatch(searchID: id, items: Array(utilityPanelItems[start..<end]),
                    complete: end == utilityPanelItems.count), client: client)
            }
            supplyRequestedCatalogBodies(client: client)
        } catch { NSSound.beep() }
    }

    @MainActor
    func supplyRequestedCatalogBodies(client: any IMKTextInput) {
        guard let identity = utilityCatalogIdentity,
              let requested = utilityPanelController?.snapshot?.requestedItemIDs, !requested.isEmpty else { return }
        let ids = Set(requested)
        runUtilityCommand(.replaceCatalogItems(utilityPanelItems.filter { ids.contains($0.id) },
            searchID: identity.searchID, catalogRevision: identity.revision), client: client)
    }
}
