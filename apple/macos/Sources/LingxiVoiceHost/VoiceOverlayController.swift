import AppKit
import Foundation
import QuartzCore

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
    public static let capsuleSize = CGSize(width: 120, height: 32)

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
    private let effectView = VoiceCapsuleEffectView()
    private var dismissTimer: Timer?
    private var anchor: VoiceOverlayAnchor?
    private var hasPendingAnchor = false
    private var warningTake: VoiceTake?
    private var serviceTake: VoiceTake?

    public func warnRecordingLimit(for take: VoiceTake) {
        guard host.currentTake == take, host.settings.recognitionMode == .cloud,
              displayState.phase == .listening else { return }
        warningTake = take
        updateView()
    }

    public func waitForCloudService(for take: VoiceTake) {
        guard host.currentTake == take, host.settings.recognitionMode == .cloud,
              displayState.phase == .stopping else { return }
        serviceTake = take
        updateView()
    }

    public init(host: VoiceHost, openSystemSettings: @escaping () -> Void = {}, presentation: VoiceOverlayPresentation = .normal) {
        // Accepted for legacy callers; the capsule has no settings action.
        self.host = host; self.presentation = presentation
        panel = NSPanel(contentRect: CGRect(origin: .zero, size: VoiceOverlayLayout.capsuleSize), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        super.init()
        panel.isFloatingPanel = true; panel.hidesOnDeactivate = false; panel.level = .floating; panel.becomesKeyOnlyIfNeeded = true; panel.delegate = self
        panel.contentMinSize = VoiceOverlayLayout.capsuleSize
        panel.contentMaxSize = VoiceOverlayLayout.capsuleSize
        panel.hasShadow = true; panel.isOpaque = false; panel.backgroundColor = .clear
        phaseLabel.font = .systemFont(ofSize: 11, weight: .medium)
        phaseLabel.textColor = NSColor(calibratedWhite: 223.0/255.0, alpha: 1)
        waveform.setAccessibilityLabel("Audio level")
        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close")
        closeButton.setAccessibilityLabel("Close")
        closeButton.isBordered = false
        closeButton.controlSize = .mini
        closeButton.contentTintColor = NSColor(calibratedWhite: 223.0/255.0, alpha: 1)
        closeButton.imageScaling = .scaleProportionallyDown
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        if let cell = closeButton.cell as? NSButtonCell {
            cell.imageScaling = .scaleProportionallyDown
        }
        closeButton.target = self
        closeButton.action = #selector(close(_:))
        let closeContainer = VoiceCapsuleCloseButtonContainer()
        closeContainer.translatesAutoresizingMaskIntoConstraints = false
        closeContainer.wantsLayer = true
        closeContainer.layer?.backgroundColor = NSColor(calibratedWhite: 57.0/255.0, alpha: 1).cgColor
        closeContainer.layer?.cornerRadius = 12
        closeContainer.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        closeContainer.layer?.borderWidth = 1
        closeContainer.addSubview(closeButton)
        NSLayoutConstraint.activate([
            closeButton.leadingAnchor.constraint(equalTo: closeContainer.leadingAnchor),
            closeButton.trailingAnchor.constraint(equalTo: closeContainer.trailingAnchor),
            closeButton.topAnchor.constraint(equalTo: closeContainer.topAnchor),
            closeButton.bottomAnchor.constraint(equalTo: closeContainer.bottomAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 24),
            closeButton.heightAnchor.constraint(equalToConstant: 24),
        ])
        let stack = NSStackView(views: [closeContainer, phaseLabel, waveform])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        panel.contentView = NSView()
        effectView.translatesAutoresizingMaskIntoConstraints = false
        if let content = panel.contentView {
            content.addSubview(effectView)
            effectView.addSubview(stack)
            NSLayoutConstraint.activate([
                effectView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                effectView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                effectView.topAnchor.constraint(equalTo: content.topAnchor),
                effectView.bottomAnchor.constraint(equalTo: content.bottomAnchor),
                stack.leadingAnchor.constraint(equalTo: effectView.leadingAnchor, constant: 6),
                stack.trailingAnchor.constraint(equalTo: effectView.trailingAnchor, constant: -6),
                stack.centerYAnchor.constraint(equalTo: effectView.centerYAnchor),
                closeContainer.widthAnchor.constraint(equalToConstant: 24),
                closeContainer.heightAnchor.constraint(equalToConstant: 24),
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
        updateView()
        if presentation != .headless { panel.orderFront(nil) }
    }
    public func hide() {
        dismissTimer?.invalidate()
        dismissTimer = nil
        isShown = false
        effectView.setThinking(false)
        panel.orderOut(nil)
    }
    public func start() {
        // Never reuse a previous take's anchor unless a new snapshot was supplied.
        start(anchor: hasPendingAnchor ? anchor : nil)
    }

    public func start(anchor: VoiceOverlayAnchor?, replacingCurrentTake: Bool = false) {
        dismissTimer?.invalidate()
        dismissTimer = nil
        guard replacingCurrentTake || host.currentTake == nil else { show(); return }
        self.anchor = anchor
        hasPendingAnchor = false
        warningTake = nil
        serviceTake = nil
        displayState = VoiceOverlayDisplayState(modelStatus: displayState.modelStatus)
        show()
        host.start()
        // Retirement of the previous take must not leave the new capsule hidden.
        if host.currentTake != nil && !isShown { show() }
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
        if host.settings.recognitionMode == .cloud {
            next.previewText = nil
            next.rawText = nil
            next.finalText = nil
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
        let showingText = displayState.phase != .listening || showingWarning
        phaseLabel.isHidden = !showingText
        waveform.isHidden = showingText
        waveform.samples = VoiceWaveform.samples(level: displayState.audioLevel)
        waveform.needsDisplay = true
        effectView.setThinking(isShown && displayState.phase == .refining)
    }
    public static func durationText(_ milliseconds: UInt64) -> String { let seconds = milliseconds / 1000; return String(format: "%02d:%02d", seconds / 60, seconds % 60) }
    private var showingWarning: Bool { warningTake != nil && warningTake == host.currentTake }

    var phaseTitle: String {
        switch displayState.phase {
        case .idle: return "Ready"
        case .preparing: return "Preparing"
        case .listening: return showingWarning ? "剩余 ≤10 秒" : "Listening"
        case .stopping:
            guard host.settings.recognitionMode == .cloud else { return "Stopping" }
            return serviceTake != nil && serviceTake == host.currentTake ? "等待服务" : "本机检查"
        case .refining: return "Refining"
        case .completed: return "Completed"
        case .cancelled: return "Cancelled"
        case .failed:
            switch displayState.failureReason {
            case "audio_too_long": return "请缩短录音"
            case "audio_privacy": return "未发，请重录"
            case "audio_authorization": return "请检查授权"
            case "audio_transcription": return "请检查服务"
            case "permission_denied": return "Allow access"
            case "model_unavailable": return "Model"
            case "secure_input": return "Secure input"
            case "no_target": return "No target"
            default: return "Unavailable"
            }
        }
    }
}

private final class VoiceCapsuleCloseButtonContainer: NSView {
    override var intrinsicContentSize: NSSize { CGSize(width: 24, height: 24) }
}

private final class VoiceCapsuleEffectView: NSVisualEffectView {
    private static let thinkingAnimationKey = "voice-thinking-flow"
    private let gradientLayer = CAGradientLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        material = .hudWindow
        state = .active
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.94).cgColor
        layer?.cornerRadius = 16
        layer?.borderColor = NSColor(calibratedWhite: 63.0/255.0, alpha: 1).cgColor
        layer?.borderWidth = 1
        layer?.masksToBounds = true
        // Sampled from the reference capsule; a broad gray highlight travels over the black base.
        gradientLayer.colors = [
            NSColor.clear.cgColor,
            NSColor(calibratedRed: 48.0/255.0, green: 47.0/255.0, blue: 47.0/255.0, alpha: 0.96).cgColor,
            NSColor(calibratedRed: 58.0/255.0, green: 57.0/255.0, blue: 57.0/255.0, alpha: 0.96).cgColor,
            NSColor(calibratedRed: 48.0/255.0, green: 47.0/255.0, blue: 47.0/255.0, alpha: 0.96).cgColor,
            NSColor.clear.cgColor,
        ]
        gradientLayer.locations = [0, 0.2, 0.5, 0.8, 1]
        gradientLayer.startPoint = CGPoint(x: 0, y: 0.5)
        gradientLayer.endPoint = CGPoint(x: 1, y: 0.5)
        gradientLayer.opacity = 0
        gradientLayer.cornerRadius = 16
        layer?.addSublayer(gradientLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        gradientLayer.frame = bounds
    }

    func setThinking(_ thinking: Bool) {
        if thinking {
            guard gradientLayer.animation(forKey: Self.thinkingAnimationKey) == nil else { return }
            gradientLayer.opacity = 1
            let animation = CABasicAnimation(keyPath: "locations")
            animation.fromValue = [-0.9, -0.55, -0.2, 0.15, 0.5]
            animation.toValue = [0.5, 0.85, 1.2, 1.55, 1.9]
            animation.duration = 1.8
            animation.autoreverses = true
            animation.repeatCount = .infinity
            animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            gradientLayer.add(animation, forKey: Self.thinkingAnimationKey)
            return
        }
        gradientLayer.removeAnimation(forKey: Self.thinkingAnimationKey)
        gradientLayer.opacity = 0
    }
}

private final class VoiceWaveformView: NSView {
    var samples = [Double]()
    override func draw(_ dirtyRect: NSRect) {
        guard !samples.isEmpty else { return }
        NSColor(calibratedWhite: 223.0/255.0, alpha: 1).setFill()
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
