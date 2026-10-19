import Foundation
import InputMethodKit

/// 真实 IMK 客户端的 fail-closed 适配器。协议只有 Void insertText，不能承诺失败零写入，
/// 也没有远端应用 UndoManager/独立 undo-group 注册协议；不能用输入法自己的 UndoManager 代替。
@MainActor
final class IMKL3AtomicTextClient: L3AtomicTextClient {
    let client: any IMKTextInput
    init(client: any IMKTextInput) { self.client = client }
    var supportsAtomicReplacementAndNativeUndo: Bool { false }
    func l3Snapshot(for range: NSRange) -> L3HostSnapshot? { nil }
    func attributedSubstring(from range: NSRange) -> NSAttributedString? {
        guard range.location >= 0, range.location != NSNotFound, range.length > 0,
              range.location <= Int.max - range.length,
              let text = client.attributedSubstring(from: range), text.length == range.length else { return nil }
        return text
    }
    func replaceOneAtomicSentence(range: NSRange, expectedText: String, replacementText: String,
        expectedSnapshot: L3HostSnapshot, transactionID: UInt64,
        nativeUndo: @escaping @MainActor () -> Void) -> L3AtomicWriteConfirmation? {
        // 不调用 insertText，也不注册假的本地 undo callback；所有失败路径零 mutation。
        nil
    }
}
