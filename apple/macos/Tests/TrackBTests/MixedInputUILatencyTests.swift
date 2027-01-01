import AppKit
@testable import CandidatePanelController
import CryptoKit
import HostSupport
@testable import InputController
import InputMethodKit
import QuartzCore
import ScreenCaptureKit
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
                    var cpu: [Double] = []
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
                            let cpuStart = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                            let start = DispatchTime.now().uptimeNanoseconds
                            let consumed = controller.handle(event, client: client)
                            let handled = DispatchTime.now().uptimeNanoseconds
                            let cpuEnd = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                            let window = try XCTUnwrap(panel.listView.window)
                            window.displayIfNeeded()
                            CATransaction.flush()
                            let end = DispatchTime.now().uptimeNanoseconds
                            XCTAssertTrue(consumed)
                            XCTAssertTrue(window.isVisible)
                            XCTAssertNotNil(panel.currentFrame)
                            if round >= 25 {
                                handler.append(Double(handled - start) / 1_000_000)
                                cpu.append(Double(cpuEnd - cpuStart) / 1_000_000)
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
                    // Xiaohe wall has an exact Chinese match. Xiaohe ou-ke requires ouke, not ok.
                    let chineseWall = word == "wall" && !quanpin
                    if ["app", "net", "application", "wall", "ok"].contains(word), !chineseWall {
                        XCTAssertEqual(candidates.first?.lowercased(), word)
                        XCTAssertTrue(frameCandidates.first?.isEnglish == true)
                    }
                    if chineseWall {
                        XCTAssertEqual(candidates.first, "瓦亮")
                        XCTAssertFalse(frameCandidates.first?.isEnglish ?? true)
                        XCTAssertTrue(frameCandidates.contains { $0.isEnglish && $0.text.lowercased() == "wall" })
                    }
                    // The official English table supplies display spelling. With two or more
                    // ordinary candidates, the full-span leader's emoji occupies slot three.
                    let emojiSource = ["ok": ("OK", "👌"), "haha": ("哈哈", "😄"), "shuiguo": ("水果", "🍉"),
                        "uvgo": ("水果", "🍉")][word]
                    if let (source, glyph) = emojiSource {
                        XCTAssertEqual(candidates.first, source)
                        XCTAssertFalse(frameCandidates.prefix(2).contains { $0.kind == .emoji })
                        let suggestion = try XCTUnwrap(frameCandidates.dropFirst(2).first)
                        XCTAssertEqual(suggestion.text, glyph)
                        XCTAssertEqual(suggestion.kind, .emoji)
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
                    // Pair CPU and elapsed time in event order without changing the wall-time gate.
                    var samples = record
                    samples["handler_samples_ms"] = handler
                    samples["handler_thread_cpu_samples_ms"] = cpu
                    records.append(samples)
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

    @MainActor
    func testFirstDisplayTimeSurvivesAnotherFrameBeforePolling() async throws {
        let frames = OwnedWindowFrames()
        frames.record(.complete, at: 10)
        frames.record(.suspended, at: 11)
        frames.record(.complete, at: 14)
        frames.record(.complete, at: 19)
        let first = try await frames.wait(for: .complete, after: 12)
        XCTAssertEqual(first, 14)
    }

    @MainActor
    func testWindowServerFirstCandidate() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["LINGXI_UI_VISIBLE"] == "1" else { throw XCTSkip("Opt-in visible panel measurement") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let output = URL(fileURLWithPath: try XCTUnwrap(env["LINGXI_UI_PERF_REPORT"]))
        let samples = Int(env["LINGXI_UI_PERF_SAMPLES"] ?? "100") ?? 100
        let store = LingxiConfigurationStore(fileURL: root.appendingPathComponent("config.json"))
        var configuration = LingxiConfiguration()
        configuration.learningPaused = true
        try store.save(configuration)
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        if !NSApp.isRunning { NSApp.finishLaunching() }
        var records: [[String: Any]] = []
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let scale = Double(timebase.numer) / Double(timebase.denom) / 1e6
        let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        for scheme in [HostConfig.schemeQuanpin, HostConfig.schemeXiaohe] {
            for orientation in [CandidateOrientation.horizontal, .vertical] {
                let preferences = CandidateLayoutPreferences(orientation: orientation, horizontalWidth: 420)
                let panel = CandidatePanelController(readPreferences: { preferences }, presentation: .normal)
                defer { panel.hide() }
                let config = HostConfig(dictPath: try XCTUnwrap(env["LINGXI_UI_PERF_DICT"]), learnDir: "",
                    pageSize: 8, scheme: scheme, domainPath: env["LINGXI_UI_PERF_DOMAIN"] ?? "")
                let bridge = RustHostBridge(config: config, queue: HostExecutionContext.shared.queue,
                    backend: try RustFFIBackend(config: config, englishPath: try XCTUnwrap(env["LINGXI_UI_PERF_ENGLISH"]),
                        emojiPath: try XCTUnwrap(env["LINGXI_UI_PERF_EMOJI"])))
                let client = LatencyClient()
                let controller = InputController(bridge: bridge, panel: panel, client: client, configStore: store)
                let event = try keyEvent("n")
                try OwnedWindowFrames.checkDesktop()
                XCTAssertTrue(controller.handle(event, client: client))
                let window = try XCTUnwrap(panel.listView.window)
                let first = try XCTUnwrap(panel.currentFrame?.candidates.first?.text)
                try await Task.sleep(for: .milliseconds(100))
                let own = try await SCShareableContent.currentProcess
                let target = try XCTUnwrap(own.windows.first {
                    $0.windowID == CGWindowID(window.windowNumber) && $0.isOnScreen
                        && $0.owningApplication?.processID == ProcessInfo.processInfo.processIdentifier
                }, "The test panel must be on screen")
                let frames = OwnedWindowFrames()
                let settings = SCStreamConfiguration()
                settings.showsCursor = false
                settings.ignoreShadowsSingleWindow = true
                settings.width = Int(target.frame.width * window.backingScaleFactor)
                settings.height = Int(target.frame.height * window.backingScaleFactor)
                settings.minimumFrameInterval = CMTime(value: 1, timescale: 120)
                let stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: target),
                    configuration: settings, delegate: nil)
                try stream.addStreamOutput(frames, type: .screen, sampleHandlerQueue: DispatchQueue(label: "test.own.panel"))
                var visible: [Double] = [], handled: [Double] = []
                try await stream.startCapture()
                do {
                    _ = try await frames.wait(for: .complete, after: 0)
                    for i in 0..<(25 + samples) {
                        try OwnedWindowFrames.checkDesktop()
                        let hide = mach_absolute_time()
                        _ = controller.handle(escape, client: client)
                        XCTAssertFalse(window.isVisible)
                        _ = try await frames.wait(for: .suspended, after: hide)
                        // Vary the phase relative to vsync instead of typing at a fixed display tick.
                        try await Task.sleep(for: .microseconds(1_000 + (i * 7919) % 17000))
                        let start = mach_absolute_time()
                        let consumed = controller.handle(event, client: client)
                        let end = mach_absolute_time()
                        XCTAssertTrue(consumed)
                        XCTAssertTrue(panel.listView.window === window && window.isVisible)
                        XCTAssertEqual(panel.currentFrame?.candidates.first?.text, first)
                        XCTAssertEqual(panel.visibleAbsoluteIndices.first, 0)
                        let display = try await frames.wait(for: .complete, after: start)
                        if i >= 25 {
                            visible.append(Double(display - start) * scale)
                            handled.append(Double(end - start) * scale)
                        }
                    }
                } catch {
                    try? await stream.stopCapture()
                    throw error
                }
                try await stream.stopCapture()
                let record: [String: Any] = ["orientation": "\(orientation)", "scheme": scheme, "key": "n",
                    "first": first, "handler_ms": quantiles(handled), "window_server_ms": quantiles(visible),
                    "max_fps": window.screen?.maximumFramesPerSecond ?? 0, "samples_ms": visible]
                records.append(record)
                try JSONSerialization.data(withJSONObject: records, options: [.prettyPrinted, .sortedKeys]).write(to: output)
                XCTAssertGreaterThanOrEqual(visible.count, 100)
                XCTAssertLessThanOrEqual(try XCTUnwrap(quantiles(visible)["p95"]), 20)
            }
        }
    }
}

/// Only the test process's own panel is streamed. Keep timestamps, never pixels.
private final class OwnedWindowFrames: NSObject, SCStreamOutput, @unchecked Sendable {
    private let lock = NSLock()
    private var times: [Int: [UInt64]] = [:]

    @MainActor static func checkDesktop() throws {
        let state = CGSessionCopyCurrentDictionary() as? [String: Any]
        guard state?["CGSSessionScreenIsLocked"] as? Bool != true, !SecureInputState.isSecure(),
              CGDisplayIsActive(CGMainDisplayID()) != 0 else { throw ProbeError.inactiveDesktop }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sample.isValid,
              let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]])?.first,
              let time = info[.displayTime] as? UInt64, let status = info[.status] as? Int,
              status == SCFrameStatus.suspended.rawValue ||
                (status == SCFrameStatus.complete.rawValue && sample.imageBuffer != nil) else { return }
        if let state = SCFrameStatus(rawValue: status) { record(state, at: time) }
    }

    func record(_ status: SCFrameStatus, at time: UInt64) {
        lock.withLock { times[status.rawValue, default: []].append(time) }
    }

    enum ProbeError: Error { case inactiveDesktop, missingFrame(Int) }

    func wait(for status: SCFrameStatus, after start: UInt64) async throws -> UInt64 {
        let deadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < deadline {
            let first = lock.withLock {
                let pending = times.removeValue(forKey: status.rawValue)
                return pending?.first { $0 > start }
            }
            if let first { return first }
            try await Task.sleep(for: .milliseconds(1))
        }
        throw ProbeError.missingFrame(status.rawValue)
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
