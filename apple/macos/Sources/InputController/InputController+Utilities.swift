import AppKit
import Foundation
import HostSupport
import InputMethodKit
import RustHostBridge

extension InputController {
    func utilityTargetToken(_ client: any IMKTextInput) -> UInt64 {
        let object = UInt64(UInt(bitPattern: ObjectIdentifier(client as AnyObject).hashValue))
        return (object ^ (currentActivation &* 0x9e3779b97f4a7c15) ^ (utilitySchemeEpoch &* 0x94d049bb133111ea)) | 1
    }

    /// Utility input uses the same Rust transaction as ordinary input; old backends
    /// retain their established path until they implement the additive ABI.
    func processUtilityAware(_ semantic: SemanticEvent, selectionIntent: SelectionIntent,
                             client: (any IMKTextInput)?) -> FrameSnapshot? {
        utilityFrameSnapshot = nil
        guard let bridge, let client else { return bridge?.process(semantic, selectionIntent: selectionIntent) }
        let command: UtilityCommand
        let now: UInt64
        switch semantic {
        case .char(let value, let time): command = .input(.char(value), selectionIntent: selectionIntent); now = time
        case .backspace(let time): command = .input(.backspace, selectionIntent: selectionIntent); now = time
        case .space(let time): command = .input(.space, selectionIntent: selectionIntent); now = time
        case .enter(let time): command = .input(.enter, selectionIntent: selectionIntent); now = time
        case .escape(let time): command = .input(.escape, selectionIntent: selectionIntent); now = time
        case .select(let index, let time): command = .input(.select(index), selectionIntent: selectionIntent); now = time
        case .moveSelection(let delta, let time): command = .move(Int32(delta)); now = time
        case .movePage(let delta, let time): command = .page(Int32(delta)); now = time
        default: return bridge.process(semantic, selectionIntent: selectionIntent)
        }
        let context = UtilityContext(nowMs: now, targetToken: utilityTargetToken(client), secure: secureInputProvider())
        do {
            if !context.secure {
                let settings = (config.dateTimeCandidatesEnabled, config.vShortcutsEnabled)
                if appliedUtilitySettings?.0 != settings.0 || appliedUtilitySettings?.1 != settings.1 {
                    _ = try bridge.utilities(.configure(datesEnabled: settings.0, vShortcutsEnabled: settings.1), context: context)
                    appliedUtilitySettings = settings
                }
                switch semantic {
                case .char, .backspace:
                    if settings.0 { _ = try bridge.utilities(.dateTime(Self.utilityDateTime()), context: context) }
                default: break
                }
            }
            let update = try bridge.utilities(command, context: context)
            utilityFrameSnapshot = update.utility
            return update.frame
        } catch UtilityBridgeError.unsupportedBackend {
            return bridge.process(semantic, selectionIntent: selectionIntent)
        } catch {
            if Self.inputRouteProbeEnabled && !context.secure {
                if let bridgeError = error as? BridgeError {
                    Self.inputRouteProbeLog.error("utilities failed status=\(bridgeError.status, privacy: .public) stage=\(bridgeError.stage, privacy: .public) code=\(bridgeError.code, privacy: .public)")
                } else {
                    Self.inputRouteProbeLog.error("utilities failed type=\(String(describing: type(of: error)), privacy: .public)")
                }
            }
            return nil
        }
    }

    static func utilityDateTime() -> UtilityDateTime {
        let now = Date()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let parts = calendar.dateComponents([.year, .month, .day, .weekday, .hour, .minute, .second], from: now)
        return .init(year: parts.year ?? 2000, month: UInt8(parts.month ?? 1), day: UInt8(parts.day ?? 1),
                     weekday: UInt8(((parts.weekday ?? 1) + 5) % 7 + 1), hour: UInt8(parts.hour ?? 0),
                     minute: UInt8(parts.minute ?? 0), second: UInt8(parts.second ?? 0), timezone: calendar.timeZone.identifier)
    }

    func applyUtilityState(client: (any IMKTextInput)?) {
        guard let snapshot = hostContext.sync({ utilityFrameSnapshot }), let client else { return }
        let wubiActive = isWubiActive
        guard !wubiActive || (inputMode == .translation && snapshot.mode == .translation) else { return }
        nonisolated(unsafe) let controller = self
        nonisolated(unsafe) let panelClient = client
        MainActor.assumeIsolated {
            controller.presentTranslation(snapshot, client: panelClient)
            guard !wubiActive else { return }
            if snapshot.commitPlan == nil {
                controller.presentUtilitySnapshot(snapshot, client: panelClient)
            } else {
                controller.dismissUtilityPanel()
            }
            controller.startUtilityRefreshIfNeeded()
        }
        if let plan = snapshot.commitPlan {
            // Consume locally before physical insertion as well as acknowledging Rust.
            hostContext.sync { utilityFrameSnapshot = nil }
            let secure = secureInputProvider()
            let target = hostContext.sync { utilityTargetToken(client) }
            let inserted = !secure && plan.targetToken == target
                ? insertCommittedText(plan.text, client: client, secure: secure, origin: plan.origin,
                    format: UtilityFormatPolicy(rawValue: plan.format) ?? .preserve)
                : nil
            _ = try? bridge?.utilities(.commitApplied(planID: plan.id, applied: inserted != nil),
                context: .init(nowMs: Self.monotonicMilliseconds(), targetToken: target, secure: secure))
            if let inserted {
                invalidateL3ProducedSpans(reason: 1)
                recordOwnCommittedText(inserted.text)
                refreshPrivacyPolicy(client: client)
                if lastPrivacyDecision?.learningAllowed == true {
                    try? bridge?.recordTextCommit(inserted.text, kind: StatisticsCommitKind.direct.rawValue)
                }
            }
            if plan.origin == "translation" {
                MainActor.assumeIsolated { controller.runTranslationCommand(.translationDismiss, client: panelClient) }
            }
        }
    }
}
