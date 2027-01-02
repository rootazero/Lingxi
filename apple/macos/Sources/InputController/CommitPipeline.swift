import Foundation
import InputMethodKit
import RustHostBridge

struct CommitContext {
    let client: (any IMKTextInput)?
    let targetToken: UInt64
    let adjacent: AdjacentTextSnapshot
    let secure: Bool
}

enum CommitOutcome: Equatable {
    case rejected
    /// IMK has no insertion return value. Missing proof never means retry the insertion.
    case inserted(receipt: OwnCommitReceipt?)
}

@MainActor
final class CommitPipeline {
    func insert(_ plan: UtilityFrameSnapshot.CommitPlan, context: CommitContext) -> CommitOutcome {
        guard (!context.secure || plan.origin == "l1"), plan.targetToken == context.targetToken,
              context.adjacent.targetToken == context.targetToken,
              let client = context.client, !plan.text.isEmpty else { return .rejected }
        let replacement = NSRange(location: NSNotFound, length: 0)
        if context.secure {
            client.insertText(plan.text, replacementRange: replacement)
            return .inserted(receipt: nil)
        }
        let current = client.selectedRange()
        guard context.adjacent.selection.location == NSNotFound || current == context.adjacent.selection else {
            return .rejected
        }
        let marked = client.markedRange()
        let replacingMark = marked.location != NSNotFound && marked.length > 0
        let target = replacingMark ? marked : current
        client.insertText(plan.text, replacementRange: replacement)
        // Identical preedit text can already satisfy both caret and substring checks.
        if replacingMark {
            let remaining = client.markedRange()
            guard remaining.location == NSNotFound || remaining.length == 0 else { return .inserted(receipt: nil) }
        }
        guard target.location != NSNotFound, target.location >= 0, target.length >= 0,
              target.location <= Int.max - target.length else { return .inserted(receipt: nil) }
        return .inserted(receipt: OwnCommitReceipt.capture(text: plan.text, client: client,
            secure: false, expectedStart: target.location))
    }
}
