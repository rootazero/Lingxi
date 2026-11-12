import Foundation

struct ClipboardHistoryItem: Equatable, Sendable {
    let id: UUID
    let text: String
}

enum ClipboardCaptureResult: Equatable, Sendable {
    case inserted, duplicate, empty, tooLarge
}

/// Memory only. Text and identifiers never enter persistence or AI pathways.
struct ClipboardHistoryStore {
    private(set) var items: [ClipboardHistoryItem] = []

    mutating func ingest(_ text: String) -> ClipboardCaptureResult {
        guard !text.isEmpty else { return .empty }
        guard text.utf8.count <= 64 * 1024 else { return .tooLarge }
        if let index = items.firstIndex(where: { $0.text == text }) {
            let item = items.remove(at: index)
            items.insert(item, at: 0)
            return .duplicate
        }
        items.insert(ClipboardHistoryItem(id: UUID(), text: text), at: 0)
        if items.count > 20 { items.removeLast() }
        return .inserted
    }

    mutating func clear() {
        items.removeAll(keepingCapacity: false)
    }
}
