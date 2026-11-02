import AppKit
import Foundation

public enum VoiceOverlayPhase: Equatable, Sendable {
    case idle, preparing, listening, stopping, refining, completed, cancelled, failed
}

public struct VoiceOverlayDisplayState: Equatable, Sendable {
    public var phase: VoiceOverlayPhase
    // Kept for source compatibility and fallback diagnostics; the capsule never renders these.
    public var previewText: String?
    public var rawText: String?
    public var finalText: String?
    public var failureReason: String?
    public var modelStatus: SpeechModelStatus
    public var durationMilliseconds: UInt64
    public var audioLevel: Double

    public init(phase: VoiceOverlayPhase = .idle, previewText: String? = nil, rawText: String? = nil,
                finalText: String? = nil, failureReason: String? = nil,
                modelStatus: SpeechModelStatus = .ready, durationMilliseconds: UInt64 = 0,
                audioLevel: Double = 0) {
        self.phase = phase; self.previewText = previewText; self.rawText = rawText; self.finalText = finalText
        self.failureReason = failureReason; self.modelStatus = modelStatus
        self.durationMilliseconds = durationMilliseconds; self.audioLevel = audioLevel
    }
}

public enum VoiceOverlayPresentation: Equatable, Sendable { case normal, offscreen, headless }

public enum VoiceOverlayLayout {
    public static let capsuleSize = CGSize(width: 140, height: 32)

    public static func frame(size: CGSize = capsuleSize, anchor: VoiceOverlayAnchor?, placement: VoiceOverlayPlacement) -> CGRect {
        let visible = anchor?.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        return clamped(CGRect(x: visible.midX - size.width / 2, y: visible.minY + 18, width: size.width, height: size.height), in: visible)
    }

    private static func clamped(_ rect: CGRect, in visible: CGRect) -> CGRect {
        CGRect(x: min(max(rect.minX, visible.minX), visible.maxX - rect.width),
               y: min(max(rect.minY, visible.minY), visible.maxY - rect.height), width: rect.width, height: rect.height)
    }
}

public enum VoiceWaveform {
    public static func samples(level: Double, count: Int = 12) -> [Double] {
        guard count > 0 else { return [] }
        let bounded = min(max(level, 0), 1)
        return (0..<count).map { index in
            let pulse = 0.55 + 0.45 * sin(Double(index) * 1.7)
            return min(1, max(0.08, bounded * pulse))
        }
    }
}

@MainActor
public final class VoiceOverlayController: NSObject, NSWindowDelegate {
    public let panel: NSPanel
    public private(set) var displayState = VoiceOverlayDisplayState() { didSet { updateView() } }
    public var placement: VoiceOverlayPlacement = .bottomCenter
    private let host: VoiceHost
    private let presentation: VoiceOverlayPresentation
    private let phaseLabel = NSTextField(labelWithString: "")
    private let waveform = VoiceWaveformView(frame: .zero)
    private let closeButton = NSButton(title: "", target: nil, action: nil)
    private var dismissTimer: Timer?
    private var anchor: VoiceOverlayAnchor?
    private var hasPendingAnchor = false

    public init(host: VoiceHost, openSystemSettings: @escaping () -> Void = {}, presentation: VoiceOverlayPresentation = .normal) {
        // Accepted for legacy callers; the capsule has no settings action.
        self.host = host; self.presentation = presentation
        panel = NSPanel(contentRect: CGRect(origin: .zero, size: VoiceOverlayLayout.capsuleSize), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        super.init()
        panel.isFloatingPanel = true; panel.hidesOnDeactivate = false; panel.level = .floating; panel.becomesKeyOnlyIfNeeded = true; panel.delegate = self
        panel.hasShadow = true; panel.isOpaque = false; panel.backgroundColor = .clear
        phaseLabel.font = .systemFont(ofSize: 11, weight: .medium)
        phaseLabel.textColor = .labelColor
        waveform.setAccessibilityLabel("Audio level")
        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close")
        closeButton.setAccessibilityLabel("Close")
        closeButton.isBordered = false
        closeButton.imageScaling = .scaleProportionallyDown
        if let cell = closeButton.cell as? NSButtonCell {
            cell.imageScaling = .scaleProportionallyDown
        }
        NSLayoutConstraint.activate([
            closeButton.widthAnchor.constraint(equalToConstant: 18),
            closeButton.heightAnchor.constraint(equalToConstant: 18)
        ])
        closeButton.target = self
        closeButton.action = #selector(close(_:))
        let stack = NSStackView(views: [closeButton, phaseLabel, waveform])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        let effect = NSVisualEffectView()
        effect.material = .hudWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 16
        effect.layer?.masksToBounds = true
        effect.translatesAutoresizingMaskIntoConstraints = false
        panel.contentView = NSView()
        if let content = panel.contentView {
            content.addSubview(effect)
            effect.addSubview(stack)
            NSLayoutConstraint.activate([
                effect.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                effect.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                effect.topAnchor.constraint(equalTo: content.topAnchor),
                effect.bottomAnchor.constraint(equalTo: content.bottomAnchor),
                stack.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: 14),
                stack.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -14),
                stack.centerYAnchor.constraint(equalTo: effect.centerYAnchor),
                closeButton.widthAnchor.constraint(equalToConstant: 24),
                closeButton.heightAnchor.constraint(equalToConstant: 24),
                waveform.widthAnchor.constraint(greaterThanOrEqualToConstant: 56),
                waveform.heightAnchor.constraint(equalToConstant: 24),
            ])
        }
        host.onStateChange = { [weak self] state in self?.apply(state) }; updateView()
    }

    isolated deinit {
        dismissTimer?.invalidate()
    }

    /// Supplying an anchor (including nil) replaces the last supplied value.
    public func show(anchor: VoiceOverlayAnchor?) {
        self.anchor = anchor
        hasPendingAnchor = host.currentTake == nil
        show()
    }

    public private(set) var isShown = false

    public func show() {
        isShown = true
        panel.setFrame(VoiceOverlayLayout.frame(anchor: anchor, placement: placement), display: false)
        if presentation == .offscreen { panel.setFrameOrigin(NSPoint(x: -10_000, y: -10_000)) }
        if presentation != .headless { panel.orderFront(nil) }
    }
    public func hide() {
        dismissTimer?.invalidate()
        dismissTimer = nil
        isShown = false
        panel.orderOut(nil)
    }
    public func start() {
        dismissTimer?.invalidate()
        dismissTimer = nil
        guard host.currentTake == nil else { show(); return }
        // Keep this take's latest anchor through terminal display, but never reuse it
        // for a new take unless the caller supplies a fresh snapshot before starting.
        if !hasPendingAnchor { anchor = nil }
        hasPendingAnchor = false
        displayState = VoiceOverlayDisplayState(modelStatus: displayState.modelStatus)
        show()
        host.start()
    }
    public func stop() { host.stop() }
    public func cancel() { host.cancel(); hide() }
    public func close() {
        switch displayState.phase {
        case .preparing, .listening, .stopping, .refining: cancel()
        case .idle, .completed, .cancelled, .failed: hide()
        }
    }
    /// Compatibility no-op; settings are opened outside the capsule.
    public func openSystemSettings() {}
    public func windowShouldClose(_ sender: NSWindow) -> Bool { close(); return true }
    public func updateModelStatus(_ status: SpeechModelStatus) { displayState.modelStatus = status }
    public func updateAudioLevel(_ level: Double) { displayState.audioLevel = min(max(level, 0), 1) }
    public func setPlacement(_ placement: VoiceOverlayPlacement) {}
    @objc private func close(_ sender: Any?) { close() }

    private func apply(_ state: VoiceHostState) {
        var next = displayState
        switch state {
        case .idle: next.phase = .idle; next.failureReason = nil
        case .preparing: next.phase = .preparing; next.failureReason = nil
        case let .capturing(preview): next.phase = .listening; next.previewText = preview; next.failureReason = nil
        case let .finalizing(preview): next.phase = .stopping; next.previewText = preview; next.failureReason = nil
        case .awaitingRefinement: next.phase = .refining; next.failureReason = nil
        case .publishing: next.phase = .stopping
        case let .completed(text): next.phase = .completed; next.previewText = nil; next.finalText = text; next.failureReason = nil
        case .cancelled: next.phase = .cancelled
        case let .failed(reason, text): next.phase = .failed; next.failureReason = reason; next.rawText = text ?? next.rawText
        }
        if next.phase != displayState.phase {
            dismissTimer?.invalidate()
            dismissTimer = nil
            if next.phase == .completed || next.phase == .failed {
                dismissTimer = Timer.scheduledTimer(
                    withTimeInterval: Double(VoiceSettings.normalizedOverlayDismissDelaySeconds(host.settings.overlayDismissDelaySeconds)),
                    repeats: false
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.hide() }
                }
            }
        }
        displayState = next
        if next.phase == .cancelled { hide() }
    }
    private func updateView() {
        phaseLabel.stringValue = phaseTitle
        let showingText = displayState.phase != .listening
        phaseLabel.isHidden = !showingText
        waveform.isHidden = showingText
        waveform.samples = VoiceWaveform.samples(level: displayState.audioLevel)
        waveform.needsDisplay = true
    }
    public static func durationText(_ milliseconds: UInt64) -> String { let seconds = milliseconds / 1000; return String(format: "%02d:%02d", seconds / 60, seconds % 60) }
    private var phaseTitle: String {
        switch displayState.phase {
        case .idle: return "Ready"
        case .preparing: return "Preparing"
        case .listening: return "Listening"
        case .stopping: return "Stopping"
        case .refining: return "Refining"
        case .completed: return "Completed"
        case .cancelled: return "Cancelled"
        case .failed:
            switch displayState.failureReason {
            case "permission_denied": return "Allow access"
            case "model_unavailable": return "Model needed"
            case "secure_input": return "Secure input"
            case "no_target": return "No input target"
            default: return "Unavailable"
            }
        }
    }
}

private final class VoiceWaveformView: NSView {
    var samples = [Double]()
    override func draw(_ dirtyRect: NSRect) {
        guard !samples.isEmpty else { return }
        NSColor(calibratedRed: 10.0/255.0, green: 132.0/255.0, blue: 255.0/255.0, alpha: 0.9).setFill()
        let barWidth: CGFloat = 2
        let spacing: CGFloat = 2
        let totalWidth = CGFloat(samples.count) * (barWidth + spacing) - spacing
        let startX = (bounds.width - totalWidth) / 2
        
        for (index, sample) in samples.enumerated() {
            let height = max(2, bounds.height * CGFloat(sample) * 0.8)
            let x = startX + CGFloat(index) * (barWidth + spacing)
            let y = (bounds.height - height) / 2
            NSBezierPath(roundedRect: NSRect(x: x, y: y, width: barWidth, height: height), xRadius: 1, yRadius: 1).fill()
        }
    }
}
