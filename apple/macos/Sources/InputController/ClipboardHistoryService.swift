import AppKit
import HostSupport

enum ClipboardReadResult: Equatable, Sendable {
    case text(String), empty, unsupported, sensitive
}

@MainActor
protocol ClipboardReader {
    var changeCount: Int { get }
    func readPlainText() -> ClipboardReadResult
}

@MainActor
final class PasteboardClipboardReader: ClipboardReader {
    private let pasteboard: NSPasteboard

    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    var changeCount: Int { pasteboard.changeCount }

    func readPlainText() -> ClipboardReadResult {
        let types = pasteboard.types ?? []
        // Inspect metadata before asking AppKit for any text representation.
        let sensitive = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType"]
        guard !types.contains(where: { sensitive.contains($0.rawValue) }) else {
            return .sensitive
        }
        // Do not accept synthesized strings from file/image/rich-text pasteboards.
        let nontext: Set<NSPasteboard.PasteboardType> = [.fileURL, .png, .tiff, .rtf, .rtfd, .html]
        guard !types.contains(where: { nontext.contains($0) }) else { return .unsupported }
        guard types.contains(.string) else { return types.isEmpty ? .empty : .unsupported }
        guard let text = pasteboard.string(forType: .string), !text.isEmpty else { return .empty }
        return .text(text)
    }
}

/// The IMK host owns one instance for the process, shared across input controllers.
/// Construction is inert; enabling imports no existing pasteboard contents.
@MainActor
final class ClipboardHistoryService {
    private let reader: any ClipboardReader
    private let secureEventInput: @MainActor () -> Bool
    private var store = ClipboardHistoryStore()
    private var enabled = false
    private var secure: Bool?
    private var baseline: Int?
    private var timer: Timer?

    var items: [ClipboardHistoryItem] { store.items }
    private(set) var notice: String?

    init(reader: any ClipboardReader = PasteboardClipboardReader(),
         secureEventInput: @escaping @MainActor () -> Bool = { SecureInputState.isSecure() }) {
        self.reader = reader
        self.secureEventInput = secureEventInput
    }

    isolated deinit {
        timer?.invalidate()
        store.clear()
    }

    func setEnabled(_ enabled: Bool) {
        guard self.enabled != enabled else { return }
        self.enabled = enabled
        baseline = enabled ? reader.changeCount : nil
        if !enabled { clear() }
        updatePolling()
    }

    func privacyChanged(secure: Bool?) {
        guard self.secure != secure else { return }
        self.secure = secure
        // Both entering and leaving a pause discard intervening changes.
        if enabled { baseline = reader.changeCount }
        updatePolling()
    }

    func poll() {
        guard enabled else { return }
        let current = reader.changeCount
        defer { baseline = current }
        guard secure == false, !secureEventInput(), current != baseline else { return }
        capture()
    }

    func captureCurrentClipboard() {
        guard enabled, secure == false else { return }
        baseline = reader.changeCount
        guard !secureEventInput() else { return }
        capture()
    }

    func clear() {
        store.clear()
        notice = nil
    }

    private func capture() {
        switch reader.readPlainText() {
        case .text(let text):
            notice = store.ingest(text) == .tooLarge ? "文本超过 64 KiB，未加入历史。" : nil
        case .sensitive:
            notice = "敏感或临时剪贴板内容未加入历史。"
        case .unsupported:
            notice = "剪贴板中没有可收录的纯文本。"
        case .empty:
            notice = nil
        }
    }

    private func updatePolling() {
        timer?.invalidate()
        timer = nil
        guard enabled, secure == false else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
    }
}
