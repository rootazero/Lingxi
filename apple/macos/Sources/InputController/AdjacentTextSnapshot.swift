import Foundation
import InputMethodKit

struct AdjacentTextSnapshot: Equatable {
    let targetToken: UInt64
    let selection: NSRange
    let left: String?
    let right: String?

    static func unknown(targetToken: UInt64, selection: NSRange) -> Self {
        Self(targetToken: targetToken, selection: selection, left: nil, right: nil)
    }
}

/// Fallback for clients without a composed-character context API. It retains only
/// the final grapheme from an actual verified insertion and checks it at the exact caret.
@MainActor
final class AdjacentTextTracker {
    private var targetToken: UInt64?
    private var range: NSRange?
    private var grapheme: String?

    func record(_ receipt: OwnCommitReceipt?, targetToken: UInt64) {
        invalidate()
        guard let receipt, let last = receipt.text.last else { return }
        let text = String(last)
        let end = receipt.range.location + receipt.range.length
        guard end <= UInt64(Int.max), end >= UInt64(text.utf16.count) else { return }
        self.targetToken = targetToken
        range = NSRange(location: Int(end) - text.utf16.count, length: text.utf16.count)
        grapheme = text
    }

    func invalidate() {
        targetToken = nil
        range = nil
        grapheme = nil
    }

    func snapshot(client: any IMKTextInput, targetToken: UInt64, secure: Bool) -> AdjacentTextSnapshot {
        let selection = client.selectedRange()
        let unknown = AdjacentTextSnapshot.unknown(targetToken: targetToken, selection: selection)
        guard !secure, self.targetToken == targetToken, let range, let grapheme,
              selection.length == 0, selection.location == NSMaxRange(range),
              client.attributedSubstring(from: range)?.string == grapheme else {
            invalidate()
            return unknown
        }
        return AdjacentTextSnapshot(targetToken: targetToken, selection: selection, left: grapheme, right: nil)
    }
}
