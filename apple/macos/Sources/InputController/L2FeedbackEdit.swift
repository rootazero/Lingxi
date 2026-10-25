import AIHostBridge
import Foundation

/// Evidence for an explicit edit of a verified L2 span, captured before the host changes it.
struct L2FeedbackEdit {
    let span: L2FeedbackAcceptedSpan
    let expectedLength: Int?
    let expectedCaret: Int?
    let remaining: String?

    static func capture(span: L2FeedbackAcceptedSpan, selection: NSRange, documentLength: Int,
                        backspace: Bool, readback: (NSRange) -> String?) -> L2FeedbackEdit? {
        let range = NSRange(location: Int(span.range.location), length: Int(span.range.length))
        guard documentLength >= NSMaxRange(range), readback(range) == span.key.text else { return nil }
        if !backspace {
            guard selection == range else { return nil }
            return L2FeedbackEdit(span: span, expectedLength: nil, expectedCaret: nil, remaining: nil)
        }
        let localEdit: NSRange
        if selection.length > 0 {
            guard selection.location >= range.location, NSMaxRange(selection) <= NSMaxRange(range) else { return nil }
            localEdit = NSRange(location: selection.location - range.location, length: selection.length)
        } else {
            guard selection.location == NSMaxRange(range), let last = span.key.text.last else { return nil }
            let units = String(last).utf16.count
            localEdit = NSRange(location: range.length - units, length: units)
        }
        guard let substring = Range(localEdit, in: span.key.text) else { return nil }
        var remaining = span.key.text
        remaining.removeSubrange(substring)
        return L2FeedbackEdit(span: span, expectedLength: documentLength - localEdit.length,
                              expectedCaret: range.location + localEdit.location, remaining: remaining)
    }

    func verify(context: L2FeedbackContext, selection: NSRange, documentLength: Int,
                receipt: OwnCommitReceipt?, readback: (NSRange) -> String?) -> Bool {
        guard context == span.context else { return false }
        if let remaining, let expectedLength, let expectedCaret {
            guard documentLength == expectedLength,
                  selection == NSRange(location: expectedCaret, length: 0) else { return false }
            let range = NSRange(location: Int(span.range.location), length: remaining.utf16.count)
            return readback(range) == remaining
        }
        guard let receipt, receipt.text != span.key.text,
              receipt.range.location == span.range.location,
              selection == NSRange(location: Int(receipt.range.location + receipt.range.length), length: 0) else { return false }
        return readback(NSRange(location: Int(receipt.range.location), length: Int(receipt.range.length))) == receipt.text
    }
}
