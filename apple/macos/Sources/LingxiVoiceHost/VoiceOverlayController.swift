import AppKit
import Foundation

public enum VoiceOverlayPhase: Equatable, Sendable {
    case idle
    case preparing
    case listening
    case stopping
    case refining
    case completed
    case cancelled
    case failed
}

public struct VoiceOverlayDisplayState: Equatable, Sendable {
    public var phase: VoiceOverlayPhase
    public var previewText: String?
    public var rawText: String?
    public var finalText: String?
    public var failureReason: String?
    public var modelStatus: SpeechModelStatus

    public init(
        phase: VoiceOverlayPhase = .idle,
        previewText: String? = nil,
        rawText: String? = nil,
        finalText: String? = nil,
        failureReason: String? = nil,
        modelStatus: SpeechModelStatus = .ready
    ) {
        self.phase = phase
        self.previewText = previewText
        self.rawText = rawText
        self.finalText = finalText
        self.failureReason = failureReason
        self.modelStatus = modelStatus
    }
}

public enum VoiceOverlayPresentation: Equatable, Sendable {
    case normal
    case offscreen
    case headless
}

@MainActor
public final class VoiceOverlayController: NSObject, NSWindowDelegate {
    public let panel: NSPanel
    public private(set) var displayState = VoiceOverlayDisplayState() {
        didSet { updateView() }
    }

    private let host: VoiceHost
    private let presentation: VoiceOverlayPresentation
    private let openSystemSettingsAction: () -> Void
    private let phaseLabel = NSTextField(labelWithString: "")
    private let previewLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let startButton = NSButton(title: "Start", target: nil, action: nil)
    private let stopButton = NSButton(title: "Stop", target: nil, action: nil)
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    private let settingsButton = NSButton(title: "Open System Settings", target: nil, action: nil)

    public init(
        host: VoiceHost,
        openSystemSettings: @escaping () -> Void = {},
        presentation: VoiceOverlayPresentation = .normal
    ) {
        self.host = host
        self.presentation = presentation
        self.openSystemSettingsAction = openSystemSettings
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 180),
            styleMask: [.titled, .closable, .utilityWindow, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        super.init()
        panel.title = "Voice Input"
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.becomesKeyOnlyIfNeeded = true
        panel.delegate = self
        phaseLabel.font = .boldSystemFont(ofSize: 13)
        previewLabel.font = .systemFont(ofSize: 22)
        previewLabel.lineBreakMode = .byWordWrapping
        previewLabel.maximumNumberOfLines = 3
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.lineBreakMode = .byWordWrapping
        detailLabel.maximumNumberOfLines = 2
        startButton.target = self
        startButton.action = #selector(start(_:))
        stopButton.target = self
        stopButton.action = #selector(stop(_:))
        cancelButton.target = self
        cancelButton.action = #selector(cancel(_:))
        settingsButton.target = self
        settingsButton.action = #selector(openSystemSettings(_:))
        let buttons = NSStackView(views: [startButton, stopButton, cancelButton, settingsButton])
        buttons.orientation = .horizontal
        buttons.spacing = 8
        let stack = NSStackView(views: [phaseLabel, previewLabel, detailLabel, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        panel.contentView = NSView()
        panel.contentView?.addSubview(stack)
        if let contentView = panel.contentView {
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 18),
                stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -18),
                stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 16),
                stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -16)
            ])
        }
        host.onStateChange = { [weak self] state in self?.apply(state) }
        updateView()
    }

    public func show() {
        panel.center()
        if presentation == .offscreen {
            panel.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        }
        if presentation != .headless {
            panel.orderFront(nil)
        }
    }

    public func hide() {
        panel.orderOut(nil)
    }

    public func start() {
        guard host.currentTake == nil else {
            show()
            return
        }
        displayState = VoiceOverlayDisplayState(modelStatus: displayState.modelStatus)
        show()
        host.start()
    }

    public func stop() {
        host.stop()
    }

    public func cancel() {
        host.cancel()
    }

    public func openSystemSettings() {
        openSystemSettingsAction()
    }

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        cancel()
        return true
    }

    public func updateModelStatus(_ status: SpeechModelStatus) {
        displayState.modelStatus = status
    }

    @objc private func start(_ sender: Any?) { start() }
    @objc private func stop(_ sender: Any?) { stop() }
    @objc private func cancel(_ sender: Any?) { cancel() }
    @objc private func openSystemSettings(_ sender: Any?) { openSystemSettings() }

    private func apply(_ state: VoiceHostState) {
        var next = displayState
        switch state {
        case .idle:
            next.phase = .idle
            next.failureReason = nil
        case .preparing:
            next.phase = .preparing
            next.failureReason = nil
        case let .capturing(preview):
            next.phase = .listening
            next.previewText = preview
            next.failureReason = nil
        case let .finalizing(preview):
            next.phase = .stopping
            next.previewText = preview
            next.failureReason = nil
        case .awaitingRefinement:
            next.phase = .refining
            next.failureReason = nil
        case .publishing:
            next.phase = .stopping
        case let .completed(text):
            next.phase = .completed
            next.previewText = nil
            next.rawText = nil
            next.finalText = text
            next.failureReason = nil
        case .cancelled:
            next.phase = .cancelled
        case let .failed(reason, text):
            next.phase = .failed
            next.failureReason = reason
            next.rawText = text ?? next.rawText
        }
        displayState = next
    }

    private func updateView() {
        phaseLabel.stringValue = phaseTitle
        previewLabel.stringValue = displayState.finalText ?? displayState.rawText ?? displayState.previewText ?? ""
        detailLabel.stringValue = detailText
        stopButton.isEnabled = displayState.phase == .listening || displayState.phase == .stopping
        cancelButton.isEnabled = [.preparing, .listening, .stopping, .refining].contains(displayState.phase)
        startButton.isEnabled = !cancelButton.isEnabled
        settingsButton.isHidden = displayState.failureReason == nil
    }

    private var phaseTitle: String {
        switch displayState.phase {
        case .idle: return "Ready"
        case .preparing: return "Preparing"
        case .listening: return "Listening"
        case .stopping: return "Finalizing"
        case .refining: return "Refining"
        case .completed: return "Completed"
        case .cancelled: return "Cancelled"
        case .failed: return "Error"
        }
    }

    private var detailText: String {
        if let failureReason = displayState.failureReason { return failureReason }
        switch displayState.modelStatus {
        case .ready: return ""
        case .requiresDownload: return "Speech model download required"
        case let .unavailable(reason): return reason
        }
    }
}
