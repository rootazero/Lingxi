import AppKit
import XCTest
@testable import InputController

@MainActor
private final class SecureInputFixture {
    var value = false
}

@MainActor
private final class HistoryReader: ClipboardReader {
    var changeCount = 0
    var result: ClipboardReadResult = .text("existing")
    var plainTextReadCount = 0
    func readPlainText() -> ClipboardReadResult {
        plainTextReadCount += 1
        return result
    }
    func copy(_ text: String) {
        changeCount += 1
        result = .text(text)
    }
}

@MainActor
final class ClipboardHistoryTests: XCTestCase {
    func test_os_secure_input_is_checked_on_every_poll() {
        let reader = HistoryReader()
        let state = SecureInputFixture()
        let service = ClipboardHistoryService(reader: reader, secureEventInput: { state.value })
        service.privacyChanged(secure: false)
        service.setEnabled(true)
        state.value = true
        reader.copy("secret")
        service.poll()
        XCTAssertEqual(reader.plainTextReadCount, 0)
        state.value = false
        service.poll()
        XCTAssertTrue(service.items.isEmpty)
        reader.copy("normal")
        service.poll()
        XCTAssertEqual(service.items.map(\.text), ["normal"])
        service.setEnabled(false)
    }

    func test_default_off_never_reads() {
        let reader = HistoryReader()
        let service = ClipboardHistoryService(reader: reader, secureEventInput: { false })
        service.privacyChanged(secure: false)
        reader.copy("new")
        service.poll()
        service.captureCurrentClipboard()
        XCTAssertEqual(reader.plainTextReadCount, 0)
        XCTAssertTrue(service.items.isEmpty)
    }

    func test_enable_does_not_import_current_clipboard() {
        let reader = HistoryReader()
        let service = ClipboardHistoryService(reader: reader, secureEventInput: { false })
        service.privacyChanged(secure: false)
        service.setEnabled(true)
        service.setEnabled(true)
        service.poll()
        XCTAssertEqual(reader.plainTextReadCount, 0)
        reader.copy("next")
        service.poll()
        service.poll()
        XCTAssertEqual(service.items.map(\.text), ["next"])
        XCTAssertEqual(reader.plainTextReadCount, 1)
        service.setEnabled(false)
    }

    func test_mru_deduplicates_and_keeps_twenty() {
        var store = ClipboardHistoryStore()
        for i in 0..<21 { XCTAssertEqual(store.ingest("copy \(i)"), .inserted) }
        XCTAssertEqual(store.items.count, 20)
        XCTAssertEqual(store.items.first?.text, "copy 20")
        XCTAssertFalse(store.items.contains { $0.text == "copy 0" })
        let id = store.items.last!.id
        XCTAssertEqual(store.ingest("copy 1"), .duplicate)
        XCTAssertEqual(store.items.first?.id, id)
        XCTAssertEqual(store.items.count, 20)
        XCTAssertEqual(store.ingest(""), .empty)
        store.clear()
        XCTAssertTrue(store.items.isEmpty)
    }

    func test_oversize_utf8_is_ignored_without_truncation() {
        var store = ClipboardHistoryStore()
        let boundary = String(repeating: "é", count: 32768)
        XCTAssertEqual(store.ingest(boundary), .inserted)
        XCTAssertEqual(store.ingest(boundary + "a"), .tooLarge)
        XCTAssertEqual(store.items.map(\.text), [boundary])
    }

    func test_secure_resume_skips_backfill() {
        let reader = HistoryReader()
        let service = ClipboardHistoryService(reader: reader, secureEventInput: { false })
        service.setEnabled(true)
        reader.copy("unknown")
        service.poll()
        service.captureCurrentClipboard()
        service.privacyChanged(secure: false)
        service.poll()
        XCTAssertEqual(reader.plainTextReadCount, 0)
        reader.copy("public")
        service.poll()
        service.privacyChanged(secure: true)
        reader.copy("secret")
        service.poll()
        service.captureCurrentClipboard()
        service.privacyChanged(secure: false)
        service.poll()
        service.privacyChanged(secure: nil)
        reader.copy("uncertain")
        service.privacyChanged(secure: false)
        service.poll()
        XCTAssertEqual(reader.plainTextReadCount, 1)
        XCTAssertEqual(service.items.map(\.text), ["public"])
        reader.copy("later")
        service.poll()
        XCTAssertEqual(service.items.map(\.text), ["later", "public"])
        service.setEnabled(false)
    }

    func test_disable_clears_and_stops_reads() {
        let reader = HistoryReader()
        let service = ClipboardHistoryService(reader: reader, secureEventInput: { false })
        service.privacyChanged(secure: false)
        service.setEnabled(true)
        service.captureCurrentClipboard()
        XCTAssertEqual(service.items.count, 1)
        service.setEnabled(false)
        reader.copy("disabled")
        service.poll()
        service.captureCurrentClipboard()
        XCTAssertEqual(reader.plainTextReadCount, 1)
        XCTAssertTrue(service.items.isEmpty)
        service.setEnabled(true)
        service.poll()
        XCTAssertTrue(service.items.isEmpty)
        service.setEnabled(false)
    }

    func test_explicit_capture_and_notices_obey_same_gates() {
        let reader = HistoryReader()
        let service = ClipboardHistoryService(reader: reader, secureEventInput: { false })
        service.privacyChanged(secure: false)
        service.setEnabled(true)
        reader.result = .sensitive
        service.captureCurrentClipboard()
        XCTAssertTrue(service.items.isEmpty)
        XCTAssertNotNil(service.notice)
        reader.result = .text(String(repeating: "a", count: 65537))
        service.captureCurrentClipboard()
        XCTAssertNotNil(service.notice)
        reader.result = .unsupported
        service.captureCurrentClipboard()
        reader.result = .empty
        service.captureCurrentClipboard()
        XCTAssertTrue(service.items.isEmpty)
        reader.result = .text("explicit")
        service.captureCurrentClipboard()
        XCTAssertEqual(service.items.map(\.text), ["explicit"])
        XCTAssertNil(service.notice)
        service.clear()
        XCTAssertTrue(service.items.isEmpty)
        service.setEnabled(false)
    }

    func test_polling_timer_does_not_retain_service() {
        let reader = HistoryReader()
        var service: ClipboardHistoryService? = ClipboardHistoryService(reader: reader, secureEventInput: { false })
        weak let released = service
        service?.privacyChanged(secure: false)
        service?.setEnabled(true)
        service = nil
        XCTAssertNil(released)
        XCTAssertEqual(reader.plainTextReadCount, 0)
    }

    func test_pasteboard_reader_rejects_sensitive_and_nontext_representations() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let reader = PasteboardClipboardReader(pasteboard: pasteboard)
        for marker in ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType"] {
            pasteboard.clearContents()
            pasteboard.declareTypes([.string, NSPasteboard.PasteboardType(marker)], owner: nil)
            pasteboard.setString("sensitive", forType: .string)
            XCTAssertEqual(reader.readPlainText(), .sensitive)
        }
        for type in [NSPasteboard.PasteboardType.rtf, .fileURL, .png] {
            pasteboard.clearContents()
            pasteboard.declareTypes([type], owner: nil)
            pasteboard.setData(Data([1, 2, 3]), forType: type)
            XCTAssertEqual(reader.readPlainText(), .unsupported)
            pasteboard.addTypes([.string], owner: nil)
            pasteboard.setString("derived text", forType: .string)
            XCTAssertEqual(reader.readPlainText(), .unsupported)
        }
        pasteboard.clearContents()
        pasteboard.setString("plain", forType: .string)
        XCTAssertEqual(reader.readPlainText(), .text("plain"))
        pasteboard.clearContents()
        XCTAssertEqual(reader.readPlainText(), .empty)
    }
}
