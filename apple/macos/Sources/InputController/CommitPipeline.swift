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
        let current = client.selectedRange()
        guard context.adjacent.selection.location == NSNotFound || current == context.adjacent.selection else {
            return .rejected
        }
        client.insertText(plan.text, replacementRange: NSRange(location: NSNotFound, length: 0))
        return .inserted(receipt: OwnCommitReceipt.capture(text: plan.text, client: client, secure: context.secure))
    }
}
