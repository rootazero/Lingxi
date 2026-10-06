import AppKit
import InputMethodKit

/// `IMKTextInput` 的最小测试替身。
///
/// 完整实现协议的全部 18 个方法（编译器强制），并把宿主真正关心的
/// `setMarkedText` / `insertText` 调用记录下来供断言。
/// 「不隐式提交」= `deactivate` 之后 `insertedTexts` 仍为空。
final class MockTextInput: NSObject, IMKTextInput {
    struct MarkedWrite: Equatable {
        let text: String
        let selectionRange: NSRange
        let replacementRange: NSRange
    }

    private(set) var insertedTexts: [String] = []
    private(set) var markedWrites: [MarkedWrite] = []

    var selectedRangeValue = NSRange(location: 0, length: 0)
    var markedRangeValue = NSRange(location: NSNotFound, length: 0)

    // MARK: IMKTextInput

    func insertText(_ string: Any!, replacementRange: NSRange) {
        insertedTexts.append(string as? String ?? "")
    }

    func setMarkedText(_ string: Any!, selectionRange: NSRange, replacementRange: NSRange) {
        markedWrites.append(
            MarkedWrite(
                text: string as? String ?? "",
                selectionRange: selectionRange,
                replacementRange: replacementRange
            )
        )
    }

    func selectedRange() -> NSRange { selectedRangeValue }

    func markedRange() -> NSRange { markedRangeValue }

    func attributedSubstring(from range: NSRange) -> NSAttributedString! {
        NSAttributedString()
    }

    func length() -> Int { 0 }

    func characterIndex(
        for point: NSPoint,
        tracking mappingMode: IMKLocationToOffsetMappingMode,
        inMarkedRange: UnsafeMutablePointer<ObjCBool>!
    ) -> Int {
        inMarkedRange?.pointee = false
        return NSNotFound
    }

    func attributes(
        forCharacterIndex index: Int,
        lineHeightRectangle lineRect: NSRectPointer!
    ) -> [AnyHashable: Any]! {
        lineRect?.pointee = .zero
        return [:]
    }

    func validAttributesForMarkedText() -> [Any]! { [] }

    func overrideKeyboard(withKeyboardNamed keyboardUniqueName: String!) {}

    func selectMode(_ modeIdentifier: String!) {}

    func supportsUnicode() -> Bool { true }

    func bundleIdentifier() -> String! { "com.lingxi.inputmethod.mock" }

    func windowLevel() -> CGWindowLevel { 0 }

    func supportsProperty(_ property: TSMDocumentPropertyTag) -> Bool { false }

    func uniqueClientIdentifierString() -> String! { "mock-client" }

    func string(from range: NSRange, actualRange: NSRangePointer!) -> String! {
        actualRange?.pointee = range
        return ""
    }

    func firstRect(
        forCharacterRange aRange: NSRange,
        actualRange: NSRangePointer!
    ) -> NSRect {
        actualRange?.pointee = aRange
        return .zero
    }
}
