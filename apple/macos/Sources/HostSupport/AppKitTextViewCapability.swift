import AppKit
import CryptoKit

/// 显式合作宿主的进程内 AppKit 实现；不探测或强转普通 IMK client。
///
/// 宿主负责提供并持有真实文档身份、初始 revision、session 与 activation；文档换代时
/// 必须撤销旧 registry 绑定并新建 adapter。所有编辑必须走 MainActor 上的 NSTextView
/// 编辑协议（程序化编辑也必须发送 didChangeText），不能绕过通知直接修改 textStorage。
/// delegate 不得在 shouldChange/didChange 中重入修改文档或更换 UndoManager。
/// adapter 不读取客户端 token、不产生文档身份，也不颁发 Rust ledger 权限。
@MainActor
public final class AppKitL3TextViewCapability: NSObject, LingxiL3HostCapability {
    private weak var textView: NSTextView?
    private weak var observedStorage: NSTextStorage?
    private let documentID: Data
    private let session: UInt64
    private let activation: UInt64
    private var revision: UInt64
    private var available: Bool
    private var replacing = false

    public init(textView: NSTextView, documentID: Data, initialRevision: UInt64,
                session: UInt64, activation: UInt64) {
        self.textView = textView
        self.observedStorage = textView.textStorage
        self.documentID = documentID
        self.revision = initialRevision
        self.session = session
        self.activation = activation
        self.available = documentID.count == 32 && documentID.contains { $0 != 0 }
            && session > 0 && activation > 0 && initialRevision < UInt64.max
        super.init()
        // selector observer 同步收到真实 AppKit 编辑通知，包括本 adapter 写入与原生 undo。
        NotificationCenter.default.addObserver(self, selector: #selector(textDidChange(_:)),
                                               name: NSText.didChangeNotification, object: textView)
        if let storage = textView.textStorage {
            // 原生 undo/redo 可能没有同步的 NSText.didChange；仍以真实字符编辑通知推进。
            NotificationCenter.default.addObserver(self, selector: #selector(storageDidChange(_:)),
                name: NSTextStorage.didProcessEditingNotification, object: storage)
        }
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    @objc private func textDidChange(_ notification: Notification) {
        precondition(Thread.isMainThread)
        guard available else { return }
        guard revision < UInt64.max else { available = false; return }
        revision += 1
    }

    @objc private func storageDidChange(_ notification: Notification) {
        guard let storage = notification.object as? NSTextStorage,
              storage.editedMask.contains(.editedCharacters) else { return }
        textDidChange(notification)
    }

    public var supportsAtomicReplacementAndNativeUndo: Bool {
        guard available, !replacing, revision < UInt64.max, let view = textView,
              let storage = observedStorage, view.textStorage === storage,
              view.isEditable, view.allowsUndo, !view.hasMarkedText(),
              let manager = view.undoManager else { return false }
        // 不嵌入未知的宿主撤销组，不与键入合并；宿主需在组关闭后请求 L3。
        return manager.isUndoRegistrationEnabled && !manager.isUndoing && !manager.isRedoing
            && manager.groupingLevel == 0
    }

    public func exactText(in range: NSRange) -> String? {
        guard available, let view = textView, let storage = observedStorage,
              view.textStorage === storage else { return nil }
        let units = Array(view.string.utf16)
        guard Self.valid(range, in: units) else { return nil }
        if range.length == 0 { return "" }
        var actual = NSRange(location: NSNotFound, length: 0)
        guard let value = view.attributedSubstring(forProposedRange: range, actualRange: &actual),
              actual == range, value.length == range.length,
              value.string.utf16.elementsEqual(units[range.location..<NSMaxRange(range)]) else { return nil }
        return value.string
    }

    public func snapshot(for range: NSRange) -> LingxiL3HostSnapshot? {
        guard available, let view = textView,
              let all = exactText(in: NSRange(location: 0, length: view.string.utf16.count)) else { return nil }
        let units = Array(all.utf16)
        let selection = view.selectedRange()
        guard Self.valid(range, in: units), Self.valid(selection, in: units),
              view.selectedRanges.count == 1 else { return nil }
        let prefix = String(decoding: units[..<range.location], as: UTF16.self)
        let suffix = String(decoding: units[NSMaxRange(range)...], as: UTF16.self)
        // 光标前后各最多 64 个 UTF-16 单元，扩展到完整代理对边界；不规范化文本。
        var left = max(0, selection.location - 64)
        var right = min(units.count, NSMaxRange(selection) + min(64, units.count - NSMaxRange(selection)))
        if !Self.boundary(left, in: units) { left -= 1 }
        if !Self.boundary(right, in: units) { right += 1 }
        let surrounding = String(decoding: units[left..<right], as: UTF16.self)
        return LingxiL3HostSnapshot(session: session, activation: activation,
            document: LingxiL3DocumentAnchor(documentID: documentID, revision: revision,
                prefixDigest: Self.hostOnlyAnchorSHA256(prefix), suffixDigest: Self.hostOnlyAnchorSHA256(suffix)),
            cursor: LingxiL3CursorAnchor(documentID: documentID, utf16Offset: selection.location,
                selectionEmpty: selection.length == 0, surroundingDigest: Self.hostOnlyAnchorSHA256(surrounding)))
    }

    public func replaceOneSentence(range: NSRange, expectedText: String, replacementText: String,
        expectedSnapshot: LingxiL3HostSnapshot, transactionID: UInt64,
        nativeUndo: @escaping @MainActor () -> Void) -> LingxiL3AtomicWriteConfirmation? {
        guard supportsAtomicReplacementAndNativeUndo, let view = textView, let manager = view.undoManager,
              transactionID > 0, range.location >= 0, range.location != NSNotFound,
              range.length > 0, range.length <= Int.max - range.location,
              range.length == expectedText.utf16.count,
              expectedText != replacementText,
              !replacementText.isEmpty, expectedSnapshot.cursor.selectionEmpty,
              expectedSnapshot.cursor.utf16Offset >= NSMaxRange(range),
              snapshot(for: range) == expectedSnapshot,
              let original = exactText(in: range), original.utf16.elementsEqual(expectedText.utf16),
              Self.hostOnlyAnchorSHA256(original) == Self.hostOnlyAnchorSHA256(expectedText),
              let before = exactText(in: NSRange(location: 0, length: view.string.utf16.count)) else { return nil }
        let beforeUnits = Array(before.utf16)
        let beforeLength = beforeUnits.count
        let beforeHostOnlySHA256 = Self.hostOnlyAnchorSHA256(before)
        let newLength = replacementText.utf16.count
        guard newLength <= Int.max - (beforeUnits.count - range.length) else { return nil }
        let newRange = NSRange(location: range.location, length: newLength)
        let expectedCursor = expectedSnapshot.cursor.utf16Offset - range.length + newLength
        let after = String(decoding: beforeUnits[..<range.location], as: UTF16.self)
            + replacementText + String(decoding: beforeUnits[NSMaxRange(range)...], as: UTF16.self)
        // 所有拒绝条件在唯一写 API 前复核；下方无 await、无逐 edit/insertText/AX。
        guard snapshot(for: range) == expectedSnapshot, view.undoManager === manager else { return nil }
        replacing = true
        // groupsByEvent 为 true 时 beginUndoGrouping 会额外创建自动外层组；
        // 拒绝写入并移除见证后该空组仍会吞掉下一次 undo。同步区间只使用显式组，
        // 退出时恢复宿主策略，不留下自动组或要求宿主额外关闭组。
        let groupsByEvent = manager.groupsByEvent
        manager.groupsByEvent = false
        defer {
            manager.groupsByEvent = groupsByEvent
            replacing = false
        }
        view.breakUndoCoalescing()
        manager.beginUndoGrouping()
        // 先登记见证，后由 AppKit 登记文本 undo：逆序执行时，回调看到的是已还原的文本。
        let witness = NativeUndoWitness { [weak self, weak manager] in
            guard let self, let manager, manager.isUndoing,
                  let restored = self.exactText(in: NSRange(location: 0, length: beforeLength)),
                  Self.hostOnlyAnchorSHA256(restored) == beforeHostOnlySHA256, self.textView?.string.utf16.count == beforeLength
            else { return }
            nativeUndo()
        }
        // UndoManager 不持有 target；由 handler 保持见证存活，直至该 action 被消费/移除。
        manager.registerUndo(withTarget: witness) { [witness] _ in
            MainActor.assumeIsolated { witness.invoke() }
        }
        // begin/registerUndo 会触发 UndoManager checkpoint；不让其 observer 改变前置事实后继续写。
        guard snapshot(for: range) == expectedSnapshot, view.undoManager === manager,
              view.isEditable, view.allowsUndo, !view.hasMarkedText(), manager.isUndoRegistrationEnabled,
              view.performValidatedReplacement(in: range, with: NSAttributedString(string: replacementText)) else {
            // 先关闭组再移除见证，避免留下只有空子组的虚假 canUndo。
            manager.endUndoGrouping()
            manager.removeAllActions(withTarget: witness)
            return nil
        }
        if view.selectedRange() != NSRange(location: expectedCursor, length: 0) {
            view.setSelectedRange(NSRange(location: expectedCursor, length: 0))
        }
        manager.setActionName("Lingxi")
        manager.endUndoGrouping()
        guard let post = snapshot(for: newRange),
              revision > expectedSnapshot.document.revision,
              post.document.prefixDigest == expectedSnapshot.document.prefixDigest,
              post.document.suffixDigest == expectedSnapshot.document.suffixDigest,
              post.cursor.selectionEmpty, post.cursor.utf16Offset == expectedCursor,
              let written = exactText(in: newRange), written.utf16.elementsEqual(replacementText.utf16),
              let whole = exactText(in: NSRange(location: 0, length: view.string.utf16.count)),
              whole.utf16.elementsEqual(after.utf16), view.undoManager === manager else {
            // 宿主违反串行编辑契约时不伪造成功或尝试第二次写入“回滚”；永久撤销此能力。
            available = false
            manager.removeAllActions(withTarget: witness)
            return nil
        }
        return LingxiL3AtomicWriteConfirmation(newRange: newRange, postWrite: post)
    }

    /// 宿主自有锚点及原生 undo 全文见证；Rust 仅保留/比对这些不透明值。
    /// 不是 `expected_utf8_digest` 等 frozen wire/binding fingerprint，不能用于其校验。
    private static func hostOnlyAnchorSHA256(_ value: String) -> Data {
        Data(SHA256.hash(data: Data(value.utf8)))
    }

    private static func valid(_ range: NSRange, in units: [UInt16]) -> Bool {
        range.location != NSNotFound && range.location >= 0 && range.length >= 0
            && range.location <= units.count && range.length <= units.count - range.location
            && boundary(range.location, in: units) && boundary(NSMaxRange(range), in: units)
    }

    private static func boundary(_ offset: Int, in units: [UInt16]) -> Bool {
        offset == 0 || offset == units.count
            || !(0xD800...0xDBFF).contains(units[offset - 1]) || !(0xDC00...0xDFFF).contains(units[offset])
    }
}

@MainActor
private final class NativeUndoWitness: NSObject {
    private var action: (@MainActor () -> Void)?
    init(_ action: @escaping @MainActor () -> Void) { self.action = action }
    func invoke() {
        let callback = action
        action = nil
        callback?()
    }
}
