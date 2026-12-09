import AppKit
@testable import CandidatePanelController
import CryptoKit
import HostSupport
@testable import InputController
import InputMethodKit
import QuartzCore
import RustHostBridge
import RustHostBridgeFFI
import XCTest

/// Opt-in measurement of the production NSEvent → controller → Rust → NSPanel path.
/// AppKit drawing and compositor submission are measured; physical scanout is not.
final class MixedInputUILatencyTests: XCTestCase {
    @MainActor
    func testProductionInputToPanelLatency() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["LINGXI_UI_PERF"] == "1" else { throw XCTSkip("Explicit UI latency measurement only") }
        let shortCoverageExpectation = env["LINGXI_UI_PERF_EXPECT_SHORT_COVERAGE"]
        if let expectation = shortCoverageExpectation {
            XCTAssertTrue(["0", "1"].contains(expectation))
        } else if SecureInputState.isSecure() {
            throw XCTSkip("Mixed-input measurement requires secure input disabled")
        }
        let dict = try XCTUnwrap(env["LINGXI_UI_PERF_DICT"])
        let domain = env["LINGXI_UI_PERF_DOMAIN"]
        let english = try XCTUnwrap(env["LINGXI_UI_PERF_ENGLISH"])
        let emoji = try XCTUnwrap(env["LINGXI_UI_PERF_EMOJI"])
        let output = URL(fileURLWithPath: try XCTUnwrap(env["LINGXI_UI_PERF_REPORT"]))
        let iterations = Int(env["LINGXI_UI_PERF_SAMPLES"] ?? "250") ?? 250
        XCTAssertGreaterThanOrEqual(iterations, 100)
        _ = NSApplication.shared
        guard NSScreen.main != nil else { throw XCTSkip("A logged-in graphical session is required") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("lingxi-ui-perf-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var records: [[String: Any]] = []
        for scheme in [HostConfig.schemeQuanpin, HostConfig.schemeXiaohe] {
            for orientation in [CandidateOrientation.horizontal, .vertical] {
                let preferences = CandidateLayoutPreferences(orientation: orientation, horizontalWidth: 420)
                let panel = CandidatePanelController(readPreferences: { preferences }, presentation: .offscreen)
                let config = HostConfig(dictPath: dict, learnDir: "", pageSize: 8, scheme: scheme,
                    domainPath: domain ?? "")
                let bridge = RustHostBridge(config: config, queue: HostExecutionContext.shared.queue,
                    backend: try RustFFIBackend(config: config, englishPath: english, emojiPath: emoji))
                let client = LatencyClient()
                let store = LingxiConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
                var configuration = LingxiConfiguration()
                configuration.learningPaused = true
                try store.save(configuration)
                // This controller receives synthetic events for LatencyClient only.
                let controller = InputController(bridge: bridge, panel: panel, client: client, configStore: store)
                defer { panel.hide() }
                let quanpin = scheme == HostConfig.schemeQuanpin
                let shortCoverageKeys = quanpin ? "shihaizhe" : "uihdve"
                let keys = shortCoverageExpectation == nil
                    ? ["app", "net", "application", "wall", "can", "an", quanpin ? "nihao" : "nihc",
                        "ok", "haha", quanpin ? "shuiguo" : "uvgo"]
                    : [quanpin ? "nihao" : "nihc", shortCoverageKeys]
                for word in keys {
                    var handler: [Double] = []
                    var drawn: [Double] = []
                    var first: [Double] = []
                    var terminal: [Double] = []
                    let events = try word.map { try keyEvent(String($0)) }
                    let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero,
                        modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                        characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
                    for round in 0..<(25 + iterations) {
                        _ = controller.handle(escape, client: client)
                        var firstCandidate = true
                        for (index, event) in events.enumerated() {
                            let start = DispatchTime.now().uptimeNanoseconds
                            let consumed = controller.handle(event, client: client)
                            let handled = DispatchTime.now().uptimeNanoseconds
                            let window = try XCTUnwrap(panel.listView.window)
                            window.displayIfNeeded()
                            CATransaction.flush()
                            let end = DispatchTime.now().uptimeNanoseconds
                            XCTAssertTrue(consumed)
                            XCTAssertTrue(window.isVisible)
                            XCTAssertNotNil(panel.currentFrame)
                            if round >= 25 {
                                handler.append(Double(handled - start) / 1_000_000)
                                drawn.append(Double(end - start) / 1_000_000)
                                if index == events.count - 1 { terminal.append(Double(end - start) / 1_000_000) }
                                if firstCandidate, panel.currentFrame?.candidates.isEmpty == false {
                                    first.append(Double(end - start) / 1_000_000)
                                }
                            }
                            if panel.currentFrame?.candidates.isEmpty == false { firstCandidate = false }
                        }
                    }
                    let candidates = Array((panel.currentFrame?.candidates ?? []).prefix(5).map(\.text))
                    XCTAssertFalse(candidates.isEmpty)
                    let frameCandidates = panel.currentFrame?.candidates ?? []
                    // Exact Chinese words precede English under either scheme. Xiaohe `ok`
                    // decodes to ou-ke and the full dictionary contains several exact words.
                    let chineseWall = word == "wall" && !quanpin
                    let chineseOK = word == "ok" && !quanpin
                    if ["app", "net", "application", "wall", "ok"].contains(word), !chineseWall, !chineseOK {
                        XCTAssertEqual(candidates.first?.lowercased(), word)
                        XCTAssertTrue(frameCandidates.first?.isEnglish == true)
                    }
                    if chineseWall {
                        XCTAssertEqual(candidates.first, "瓦亮")
                        XCTAssertFalse(frameCandidates.first?.isEnglish ?? true)
                        XCTAssertTrue(frameCandidates.contains { $0.isEnglish && $0.text.lowercased() == "wall" })
                    }
                    if chineseOK {
                        XCTAssertEqual(Array(candidates.prefix(2)), ["欧克", "欧凯"])
                        XCTAssertFalse(frameCandidates.first?.isEnglish ?? true)
                    }
                    // English uses the lowercase resource key. Emoji follows its visible source;
                    // Xiaohe `ok` has Chinese words ahead of that source, so it is not a leading pair.
                    let emojiSource = ["ok": ("ok", "👌"), "haha": ("哈哈", "😄"), "shuiguo": ("水果", "🍉"),
                        "uvgo": ("水果", "🍉")][word]
                    if let (source, glyph) = emojiSource, !chineseOK {
                        XCTAssertEqual(Array(candidates.prefix(2)), [source, glyph])
                        XCTAssertEqual(frameCandidates.dropFirst().first?.kind, .emoji)
                    }
                    if scheme == HostConfig.schemeQuanpin, word == "can" || word == "an" {
                        XCTAssertFalse(panel.currentFrame?.candidates.first?.isEnglish ?? true)
                    }
                    if word == "nihao" || word == "nihc" { XCTAssertEqual(candidates.first, "你好") }
                    if word == shortCoverageKeys {
                        XCTAssertEqual(candidates.first == "施害者", shortCoverageExpectation == "1")
                        if shortCoverageExpectation == "1" {
                            XCTAssertTrue(controller.handle(try keyEvent(" "), client: client))
                            XCTAssertEqual(client.insertedText, "施害者")
                        }
                    }
                    let label = "\(scheme)-\(orientation)-\(word)"
                    if let bitmap = panel.listView.bitmapImageRepForCachingDisplay(in: panel.listView.bounds) {
                        panel.listView.cacheDisplay(in: panel.listView.bounds, to: bitmap)
                        try bitmap.representation(using: .png, properties: [:])?.write(
                            to: output.deletingLastPathComponent().appendingPathComponent("ui-\(label).png"))
                    }
                    let record: [String: Any] = ["scheme": scheme, "orientation": "\(orientation)", "keys": word,
                        "candidates": candidates, "warmup_compositions": 25, "compositions": iterations,
                        "handler_ms": quantiles(handler), "appkit_draw_submit_ms": quantiles(drawn),
                        "first_candidate_draw_submit_ms": quantiles(first), "terminal_draw_submit_ms": quantiles(terminal)]
                    records.append(record)
                    print("UI_LATENCY " + String(decoding: try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]), as: UTF8.self))
                }
            }
        }
        var report: [String: Any] = ["scope": "NSEvent through production controller, FFI, layout, AppKit drawing and CATransaction.flush; excludes OS event dispatch, external IMK IPC and display scanout",
            "os": ProcessInfo.processInfo.operatingSystemVersionString, "ai": "disabled; no provider attached", "learning": "paused; no learning directory",
            "input_client": "synthetic non-secure client",
            "page_size": 8, "horizontal_width": 420, "sample_method": "25 warmup compositions then the recorded repetitions per group; nearest-rank quantiles; no inter-key sleeps",
            "dictionary": dict, "dictionary_sha256": SHA256.hash(data: try Data(contentsOf: URL(fileURLWithPath: dict))).map { String(format: "%02x", $0) }.joined(),
            "emoji": emoji, "emoji_sha256": SHA256.hash(data: try Data(contentsOf: URL(fileURLWithPath: emoji))).map { String(format: "%02x", $0) }.joined(),
            "english": english, "english_sha256": SHA256.hash(data: try Data(contentsOf: URL(fileURLWithPath: english))).map { String(format: "%02x", $0) }.joined(),
            "records": records]
        if let domain {
            report["domain"] = domain
            report["domain_sha256"] = SHA256.hash(data: try Data(contentsOf: URL(fileURLWithPath: domain)))
                .map { String(format: "%02x", $0) }.joined()
        }
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: output)
    }
}

private func quantiles(_ samples: [Double]) -> [String: Double] {
    let sorted = samples.sorted()
    guard !sorted.isEmpty else { return ["count": 0] }
    return ["count": Double(sorted.count), "p50": sorted[Int(ceil(Double(sorted.count) * 0.50)) - 1],
        "p95": sorted[Int(ceil(Double(sorted.count) * 0.95)) - 1], "p99": sorted[Int(ceil(Double(sorted.count) * 0.99)) - 1]]
}

private func keyEvent(_ text: String) throws -> NSEvent {
    let codes: [String: UInt16] = ["a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7,
        "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
        "o": 31, "u": 32, "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, "n": 45, "m": 46, " ": 49]
    return try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: 0, context: nil, characters: text, charactersIgnoringModifiers: text,
        isARepeat: false, keyCode: try XCTUnwrap(codes[text])))
}

private final class LatencyClient: NSObject, IMKTextInput {
    private(set) var insertedText: String?
    func insertText(_ string: Any!, replacementRange: NSRange) { insertedText = string as? String }
    func setMarkedText(_ string: Any!, selectionRange: NSRange, replacementRange: NSRange) {}
    func selectedRange() -> NSRange { NSRange(location: 0, length: 0) }
    func markedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }
    func attributedSubstring(from range: NSRange) -> NSAttributedString! { NSAttributedString(string: "") }
    func length() -> Int { 0 }
    func characterIndex(for point: NSPoint, tracking mode: IMKLocationToOffsetMappingMode,
                        inMarkedRange: UnsafeMutablePointer<ObjCBool>!) -> Int { NSNotFound }
    func attributes(forCharacterIndex index: Int, lineHeightRectangle rect: NSRectPointer!) -> [AnyHashable: Any]! {
        rect?.pointee = NSRect(x: 100, y: 100, width: 1, height: 20); return [:]
    }
    func validAttributesForMarkedText() -> [Any]! { [] }
    func overrideKeyboard(withKeyboardNamed name: String!) {}
    func selectMode(_ identifier: String!) {}
    func supportsUnicode() -> Bool { true }
    func bundleIdentifier() -> String! { "com.lingxi.latency-probe" }
    func windowLevel() -> CGWindowLevel { 0 }
    func supportsProperty(_ property: TSMDocumentPropertyTag) -> Bool { false }
    func uniqueClientIdentifierString() -> String! { "latency-probe" }
    func string(from range: NSRange, actualRange: NSRangePointer!) -> String! { "" }
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer!) -> NSRect { .zero }
}
