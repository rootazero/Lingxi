import Foundation
import LingxiIOSRustBridge
import LingxiIOSShared
import Testing
import UIKit

/// Uses UIKit's real marked-range/selection behavior, not a call-count-only proxy.
@MainActor
final class UIKitProxyHost: NSObject, UITextDocumentProxy {
    let textView = UITextView()
    var documentIdentifier = UUID()
    var documentInputMode: UITextInputMode? { nil }
    var keyboardType: UIKeyboardType {
        get { textView.keyboardType }
        set { textView.keyboardType = newValue }
    }
    var isSecureTextEntry: Bool {
        get { textView.isSecureTextEntry }
        set { textView.isSecureTextEntry = newValue }
    }
    var textContentType: UITextContentType! {
        get { textView.textContentType }
        set { textView.textContentType = newValue }
    }
    var returnKeyType: UIReturnKeyType = .default
    var enablesReturnKeyAutomatically = false
    var dropsInsertions = false
    var hideContext = false
    var hideBeforeContext = false
    var hideAfterContext = false
    var onWrite: (() -> Void)?
    private(set) var writes: [String] = []
    var hasText: Bool { textView.hasText }
    var selectedText: String? { textView.selectedTextRange.flatMap { textView.text(in: $0) } }
    var documentContextBeforeInput: String? {
        guard !hideContext, !hideBeforeContext, let selection = textView.selectedTextRange,
              let range = textView.textRange(from: textView.beginningOfDocument, to: selection.start) else { return nil }
        return textView.text(in: range)
    }
    var documentContextAfterInput: String? {
        guard !hideContext, !hideAfterContext, let selection = textView.selectedTextRange,
              let range = textView.textRange(from: selection.end, to: textView.endOfDocument) else { return nil }
        return textView.text(in: range)
    }
    func insertText(_ text: String) {
        if !dropsInsertions { textView.insertText(text) }
        writes.append("insert")
        onWrite?()
    }
    func deleteBackward() { textView.deleteBackward(); writes.append("delete"); onWrite?() }
    func setMarkedText(_ text: String, selectedRange: NSRange) {
        textView.setMarkedText(text, selectedRange: selectedRange)
        writes.append("mark"); onWrite?()
    }
    func unmarkText() { textView.unmarkText(); writes.append("unmark"); onWrite?() }
    func adjustTextPosition(byCharacterOffset offset: Int) {
        guard let selection = textView.selectedTextRange,
              let position = textView.position(from: selection.end, offset: offset) else { return }
        textView.selectedTextRange = textView.textRange(from: position, to: position)
    }
    func replaceDocument(_ text: String) {
        textView.text = text
        textView.selectedRange = NSRange(location: (text as NSString).length, length: 0)
        documentIdentifier = UUID()
    }
}

@MainActor
final class ScriptedEngine: IOSRustEngine {
    var frames: [IOSFrame] = []
    var confirmations: [(UInt64, Bool)] = []
    var confirmationFailure: IOSHostError?
    func finishSelection(token: UInt64, accepted: Bool) throws(IOSHostError) {
        confirmations.append((token, accepted))
        if let confirmationFailure { throw confirmationFailure }
    }
    var maintenanceFrame: IOSFrame?
    var failure: IOSHostError?
    private(set) var events: [IOSInputEvent] = []
    private(set) var persistCount = 0
    private(set) var maintainCount = 0
    private(set) var destroyCount = 0
    private(set) var selectionIntents: [IOSSelectionIntent] = []
    private(set) var schemes: [IOSInputScheme] = []
    func process(_ event: IOSInputEvent, selectionIntent: IOSSelectionIntent) throws(IOSHostError) -> IOSFrame {
        events.append(event)
        selectionIntents.append(selectionIntent)
        if let failure { throw failure }
        if case .reset = event { return testFrame(0) }
        return frames.removeFirst()
    }
    func setScheme(_ scheme: IOSInputScheme) throws(IOSHostError) -> IOSFrame {
        schemes.append(scheme)
        return testFrame(0)
    }
    func maintain(nowMs: UInt64) throws(IOSHostError) -> IOSFrame? {
        maintainCount += 1
        if let failure { throw failure }
        return maintenanceFrame
    }
    func persist() throws(IOSHostError) {
        persistCount += 1
        if let failure { throw failure }
    }
    func destroy() { destroyCount += 1 }
}

@MainActor
final class ManualRepeatScheduler {
    final class Entry {
        let delay: UInt64
        let action: @MainActor () -> Void
        var cancelled = false
        init(_ delay: UInt64, _ action: @escaping @MainActor () -> Void) { self.delay = delay; self.action = action }
    }
    var entries: [Entry] = []
    func schedule(_ delay: UInt64, _ action: @escaping @MainActor () -> Void) -> () -> Void {
        let entry = Entry(delay, action)
        entries.append(entry)
        return { entry.cancelled = true }
    }
    func fire() {
        guard !entries.isEmpty else { return }
        let entry = entries.removeFirst()
        if !entry.cancelled { entry.action() }
    }
}

func testFrame(_ generation: UInt64, sessionID: UInt64 = 0, pending: String = "",
               committedPreedit: String = "", display: String? = nil, commit: String? = nil,
               indices: [UInt32] = [], windowStart: UInt32 = 0, highlight: UInt32 = 0, hint: UInt32 = 0,
               error: IOSFrameError? = nil) -> IOSFrame {
    let segments = (committedPreedit.isEmpty ? [] : [IOSPreeditSegment(text: committedPreedit, kind: .committed)])
        + (pending.isEmpty ? [] : [IOSPreeditSegment(text: pending, kind: .pending)])
    return IOSFrame(generation: generation, sessionID: sessionID, preedit: segments,
        candidates: indices.map { IOSCandidate(text: "你", keySpan: 2, kind: .word, source: .static, flags: 0,
            identity: IOSCandidateIdentity(sessionID: sessionID, generation: generation, absoluteIndex: $0)) },
        windowStart: windowStart, highlight: highlight, displayPinyin: display, commit: commit, selectionToken: commit == nil ? 0 : generation,
        hasMore: false, truncated: false, persistHint: hint, error: error)
}

@MainActor
func testConfiguration(scheme: IOSInputScheme = .quanpin) throws -> IOSRustHostConfiguration {
    let url = try #require(Bundle(for: UIKitProxyHost.self).url(
        forResource: "sample", withExtension: "lx", subdirectory: "ffi-fixtures"))
    return try IOSRustHostConfiguration(dictionaryPath: url.path, scheme: scheme)
}

@MainActor
func scriptedSession(_ host: UIKitProxyHost, _ engine: ScriptedEngine) throws -> KeyboardSession {
    let session = KeyboardSession(proxy: TextDocumentProxyAdapter { host }, makeEngine: { _ in engine })
    try session.activate(configuration: testConfiguration(), nowMs: 0)
    return session
}
