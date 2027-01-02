// lingxi-voice-eval: batch evaluation of a forced Apple route or the local helper.
//
//   swift run -c release lingxi-voice-eval --list FILE --route speech|dictation|local \
//       --pace fast|realtime [--locale zh-CN] [--name NAME]
//
// Reads `key<TAB>wav` lines and writes the tools/voice-eval JSONL contract to stdout: one row per
// item, then a summary line. A failing item gets an `error` row and the batch continues.
// Evaluation only: not a product of the package and never bundled into the app.

import AVFoundation
import Darwin
import Foundation
import LingxiVoiceHost
import Speech

struct Options {
    var list = ""
    var route = "speech"
    var modelDirectory: URL?
    var helper: URL?
    var pace = "fast"
    var locale = "zh-CN"
    var name: String?
}

func fail(_ message: String, _ code: Int32 = 64) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

func parseOptions() -> Options {
    var options = Options()
    var args = CommandLine.arguments.dropFirst().makeIterator()
    while let arg = args.next() {
        guard let value = args.next() else { fail("\(arg) needs a value") }
        switch arg {
        case "--list": options.list = value
        case "--route":
            guard ["speech", "dictation", "local"].contains(value) else { fail("invalid route") }
            options.route = value
        case "--model-directory": options.modelDirectory = URL(fileURLWithPath: value)
        case "--helper": options.helper = URL(fileURLWithPath: value)
        case "--pace":
            guard ["fast", "realtime"].contains(value) else { fail("--pace must be fast or realtime") }
            options.pace = value
        case "--locale": options.locale = value
        case "--name": options.name = value
        default: fail("unexpected argument \(arg)")
        }
    }
    if options.list.isEmpty { fail("--list FILE is required") }
    return options
}

func millis(since start: ContinuousClock.Instant) -> Int {
    let d = ContinuousClock.now - start
    return Int(d.components.seconds * 1000 + d.components.attoseconds / 1_000_000_000_000_000)
}

/// Current resident size, in KiB.
func residentKB() -> Int {
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
        }
    }
    return result == KERN_SUCCESS ? Int(info.resident_size) / 1024 : 0
}

/// Peak resident size, in KiB (`ru_maxrss` is bytes on Darwin).
func peakKB() -> Int {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return Int(usage.ru_maxrss) / 1024
}

/// Final segments keyed by start time plus the latest volatile text form the running transcript.
actor Transcript {
    private var finals: [(CMTime, String)] = []
    private var volatile: (CMTime, String)?
    private(set) var firstPartialMs: Int?

    func apply(_ result: AppleTranscriberResult, at ms: Int) {
        if result.isFinal {
            finals.removeAll { $0.0 == result.range.start }
            finals.append((result.range.start, result.text))
            volatile = nil
        } else {
            volatile = (result.range.start, result.text)
        }
        if firstPartialMs == nil, !result.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            firstPartialMs = ms
        }
    }

    var text: String {
        var parts = finals
        if let volatile { parts.append(volatile) }
        return parts.sorted { CMTimeCompare($0.0, $1.0) < 0 }.map(\.1).joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Loads `url` as 100 ms buffers in `format` (the analyzer's preferred format).
func buffers(of url: URL, in format: AVAudioFormat) throws -> (buffers: [AVAudioPCMBuffer], audioMs: Int) {
    let file = try AVAudioFile(forReading: url)
    let source = file.processingFormat
    guard let whole = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(file.length)) else {
        throw CocoaError(.fileReadCorruptFile)
    }
    try file.read(into: whole)
    let audioMs = Int(Double(whole.frameLength) * 1000 / source.sampleRate)
    guard let converter = AVAudioConverter(from: source, to: format) else { throw CocoaError(.fileReadUnsupportedScheme) }
    let ratio = format.sampleRate / source.sampleRate
    let capacity = AVAudioFrameCount(Double(whole.frameLength) * ratio) + 1024
    guard let converted = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
        throw CocoaError(.fileReadCorruptFile)
    }
    var fed = false
    var error: NSError?
    converter.convert(to: converted, error: &error) { _, status in
        if fed {
            status.pointee = .endOfStream
            return nil
        }
        fed = true
        status.pointee = .haveData
        return whole
    }
    if let error { throw error }
    let step = AVAudioFrameCount(format.sampleRate / 10)
    var out: [AVAudioPCMBuffer] = []
    var offset: AVAudioFrameCount = 0
    while offset < converted.frameLength {
        let length = min(step, converted.frameLength - offset)
        guard let chunk = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: length) else { break }
        chunk.frameLength = length
        for channel in 0..<Int(format.channelCount) {
            if let from = converted.int16ChannelData, let to = chunk.int16ChannelData {
                to[channel].update(from: from[channel] + Int(offset), count: Int(length))
            } else if let from = converted.floatChannelData, let to = chunk.floatChannelData {
                to[channel].update(from: from[channel] + Int(offset), count: Int(length))
            } else {
                throw CocoaError(.fileReadUnsupportedScheme)
            }
        }
        out.append(chunk)
        offset += length
    }
    return (out, audioMs)
}

struct Row: Encodable {
    var key: String
    var text = ""
    var audio_ms = 0
    var compute_ms = 0
    var first_partial_ms: Int?
    var final_after_stop_ms: Int?
    var error: String?
}

func recognize(url: URL, route: AppleTranscriberRoute, realtime: Bool) async throws -> Row {
    let transcriber = AppleTranscriber(route: route)
    guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber.module]) else {
        throw CocoaError(.featureUnsupported)
    }
    let (chunks, audioMs) = try buffers(of: url, in: format)
    let analyzer = SpeechAnalyzer(
        modules: [transcriber.module],
        options: SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .lingering)
    )
    try await analyzer.prepareToAnalyze(in: format)
    let transcript = Transcript()
    let started = ContinuousClock.now
    let collector = Task {
        try await transcriber.forEachResult { result in
            await transcript.apply(result, at: millis(since: started))
            return true
        }
    }
    let (input, feed) = AsyncStream<AnalyzerInput>.makeStream()
    try await analyzer.start(inputSequence: input)
    for (index, chunk) in chunks.enumerated() {
        if realtime {
            try await Task.sleep(until: started + .milliseconds(100 * index), clock: .continuous)
        }
        feed.yield(AnalyzerInput(buffer: chunk))
    }
    let lastSent = ContinuousClock.now
    feed.finish()
    try await analyzer.finalizeAndFinishThroughEndOfInput()
    try await collector.value
    var row = Row(key: "")
    row.text = await transcript.text
    row.audio_ms = audioMs
    row.compute_ms = millis(since: started)
    row.first_partial_ms = await transcript.firstPartialMs
    row.final_after_stop_ms = millis(since: lastSent)
    if row.text.isEmpty { row.error = "empty_result" }
    return row
}

func recognizeLocal(url: URL, locale: Locale, helper: URL, directory: URL, realtime: Bool) async throws -> Row {
    let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
    let (chunks, audioMs) = try buffers(of: url, in: format)
    let provider = LocalModelSpeechProvider(helperURL: helper, modelDirectory: directory)
    let take = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
    _ = try await provider.prepare(locale: locale)
    let (stream, feed) = AsyncStream<AudioSegment>.makeStream()
    let events = try await provider.start(take: take, locale: locale, audio: stream)
    let started = ContinuousClock.now
    let collector = Task {
        var row = Row(key: "", audio_ms: audioMs)
        for await event in events {
            switch event {
            case let .preview(_, text) where row.first_partial_ms == nil && !text.isEmpty:
                row.first_partial_ms = millis(since: started)
            case let .final(_, text): row.text = text
            case .failed: row.error = "recognizer_failed"
            default: break
            }
        }
        return row
    }
    for (index, chunk) in chunks.enumerated() {
        if realtime { try await Task.sleep(until: started + .milliseconds(100 * index), clock: .continuous) }
        feed.yield(AudioSegment(buffer: chunk, sequence: UInt64(index), hostTime: 0))
    }
    let lastSent = ContinuousClock.now
    feed.finish()
    await provider.stop(take: take)
    var row = await collector.value
    row.compute_ms = millis(since: started)
    row.final_after_stop_ms = millis(since: lastSent)
    if row.text.isEmpty && row.error == nil { row.error = "empty_result" }
    return row
}

/// Forces `kind` for `locale`, installing the model when it is missing. Returns the route and
/// whether an install happened.
func forcedRoute(_ kind: AppleTranscriberKind, _ locale: Locale) async throws -> (AppleTranscriberRoute, Bool) {
    let canonical: Locale?
    let installed: [Locale]
    switch kind {
    case .speech:
        guard SpeechTranscriber.isAvailable else { fail("SpeechTranscriber is unavailable on this device", 69) }
        canonical = await SpeechTranscriber.supportedLocale(equivalentTo: locale)
        installed = await SpeechTranscriber.installedLocales
    case .dictation:
        canonical = await DictationTranscriber.supportedLocale(equivalentTo: locale)
        installed = await DictationTranscriber.installedLocales
    }
    guard let canonical else { fail("\(kind.rawValue) does not support \(locale.identifier)", 69) }
    let isInstalled = installed.contains { $0.identifier(.bcp47) == canonical.identifier(.bcp47) }
    let route = AppleTranscriberRoute(kind: kind, locale: canonical, isInstalled: isInstalled)
    if isInstalled { return (route, false) }
    let module = AppleTranscriber(route: route).module
    if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
        try await request.downloadAndInstall()
    }
    return (AppleTranscriberRoute(kind: kind, locale: canonical, isInstalled: true), true)
}

let options = parseOptions()
guard let listText = try? String(contentsOfFile: options.list, encoding: .utf8) else { fail("cannot read \(options.list)", 66) }
let items: [(String, String)] = listText.split(separator: "\n").compactMap { line in
    let parts = line.split(separator: "\t", maxSplits: 1)
    return parts.count == 2 ? (String(parts[0]), String(parts[1])) : nil
}
let encoder = JSONEncoder()
encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
func emit<T: Encodable>(_ value: T) {
    guard let data = try? encoder.encode(value) else { return }
    FileHandle.standardOutput.write(data + Data("\n".utf8))
}

let loading = ContinuousClock.now
let locale = Locale(identifier: options.locale)
let installedNow: Bool
let recognizer: String
let selectedLocale: Locale
let run: (URL, Bool) async throws -> Row
if let kind = AppleTranscriberKind(rawValue: options.route) {
    let (route, installed) = try await forcedRoute(kind, locale)
    installedNow = installed
    recognizer = "apple-\(kind.rawValue)"
    selectedLocale = route.locale
    run = { try await recognize(url: $0, route: route, realtime: $1) }
} else {
    guard let directory = options.modelDirectory, let helper = options.helper,
          LocalModelSpeechProvider.hasModelFiles(in: directory), FileManager.default.isExecutableFile(atPath: helper.path)
    else { fail("local route requires --model-directory and --helper", 66) }
    installedNow = false
    recognizer = "local-x-asr"
    selectedLocale = locale
    run = { try await recognizeLocal(url: $0, locale: locale, helper: helper, directory: directory, realtime: $1) }
}
// Warm-up on the first item so `load_ms` covers model load and is not charged to item one.
if let first = items.first {
    _ = try? await run(URL(fileURLWithPath: first.1), false)
}
let loadMs = millis(since: loading)
let idle = residentKB()
var failed = 0
for (key, path) in items {
    var row: Row
    do {
        row = try await run(URL(fileURLWithPath: path), options.pace == "realtime")
    } catch {
        row = Row(key: key, error: "recognizer_failed")
    }
    row.key = key
    if row.error != nil { failed += 1 }
    emit(row)
}

struct Summary: Encodable {
    var summary = true
    var recognizer: String
    var pace: String
    var load_ms: Int
    var idle_rss_kb: Int
    var peak_rss_kb: Int
    var route: String
    var locale: String
    var installed_during_run: Bool
    var items: Int
    var failed: Int
}

emit(Summary(
    recognizer: options.name ?? recognizer,
    pace: options.pace, load_ms: loadMs, idle_rss_kb: idle, peak_rss_kb: peakKB(),
    route: options.route, locale: selectedLocale.identifier(.bcp47),
    installed_during_run: installedNow, items: items.count, failed: failed
))
