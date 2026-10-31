import AVFAudio
import Foundation
import Testing
@testable import LingxiVoiceHost

@Suite
struct AppleSpeechProviderTests {
    @Test func testUnsupportedLocaleRequiresExplicitSelection() async throws {
        let inventory = FakeSpeechAssetInventory(canonicalLocale: nil, status: .unavailable(reason: "unsupported"))
        let backend = FakeSpeechRecognitionBackend()
        let provider = AppleSpeechProvider(
            backend: backend,
            modelController: SpeechModelController(assetInventory: inventory)
        )

        let status = try await provider.prepare(locale: Locale(identifier: "fr-FR"))

        #expect(status == .unavailable(reason: "unsupported locale"))
        #expect(await backend.prepareCount == 0)
    }

    @Test func testSupportedLocaleUsesCanonicalIdentifier() async throws {
        let inventory = FakeSpeechAssetInventory(
            canonicalLocale: Locale(identifier: "fr-FR"),
            status: .ready
        )
        let backend = FakeSpeechRecognitionBackend()
        let provider = AppleSpeechProvider(
            backend: backend,
            modelController: SpeechModelController(assetInventory: inventory)
        )
        let take = makeTake()
        _ = try await provider.prepare(locale: Locale(identifier: "fr-fr"))
        let audio = AsyncStream<AudioSegment> { continuation in
            continuation.finish()
        }

        _ = try await provider.start(take: take, locale: Locale(identifier: "fr-fr"), audio: audio)

        #expect(await backend.startedLocales == ["fr-FR"])
    }

    @Test func testMissingModelDownloadsWithoutCloudASR() async throws {
        let inventory = FakeSpeechAssetInventory(
            canonicalLocale: Locale(identifier: "fr-FR"),
            status: .requiresDownload,
            downloadedStatus: .ready
        )
        let backend = FakeSpeechRecognitionBackend()
        let provider = AppleSpeechProvider(
            backend: backend,
            modelController: SpeechModelController(assetInventory: inventory)
        )

        let status = try await provider.prepare(locale: Locale(identifier: "fr-FR"))

        #expect(status == .ready)
        #expect(await inventory.downloadCount == 1)
        #expect(await backend.prepareCount == 1)
    }

    @Test func testPreviewStableAndMultipleFinalSegmentsAggregate() async throws {
        let (provider, backend) = makeProvider()
        let take = makeTake()
        let audio = emptyAudioStream()
        let events = try await provider.start(take: take, locale: Locale(identifier: "fr-FR"), audio: audio)
        let session = try #require(await backend.lastSession)
        let collected = collect(events)

        await session.emit(SpeechRecognitionResult(sequence: 0, text: "bonjour", isFinal: false))
        await session.emit(SpeechRecognitionResult(sequence: 0, text: "bonjour", isFinal: true))
        await session.emit(SpeechRecognitionResult(sequence: 1, text: " le monde", isFinal: false))
        await session.emit(SpeechRecognitionResult(sequence: 1, text: " le monde", isFinal: true))

        try await Task.sleep(for: .milliseconds(10))
        let snapshot = await collected.snapshot()
        #expect(await provider.isActive)
        #expect(eventListContains(snapshot, .stable(take, "bonjour le monde")))
        #expect(eventListContains(snapshot, .preview(take, "bonjour le monde")))
        #expect(!snapshot.contains { event in
            if case .final = event { return true }
            return false
        })

        await provider.stop()
        let result = await collected.values()
        #expect(eventMatches(result.last, .final(take, "bonjour le monde")))
    }

    @Test func testSilentInputDoesNotInventFinalText() async throws {
        let (provider, backend) = makeProvider()
        let take = makeTake()
        let events = try await provider.start(take: take, locale: Locale(identifier: "fr-FR"), audio: emptyAudioStream())
        let session = try #require(await backend.lastSession)
        let collected = collect(events)

        await session.emit(SpeechRecognitionResult(sequence: 0, text: "", isFinal: true))
        await provider.stop()

        let result = await collected.values()
        #expect(eventMatches(result.last, .final(take, "")))
        #expect(result.allSatisfy { event in
            switch event {
            case .preview(_, let text), .stable(_, let text), .final(_, let text):
                return text.isEmpty
            case .failed:
                return false
            }
        })
    }

    @Test func testStopFinalizesAndDrainsTailResults() async throws {
        let (provider, backend) = makeProvider()
        let take = makeTake()
        let events = try await provider.start(take: take, locale: Locale(identifier: "fr-FR"), audio: emptyAudioStream())
        let session = try #require(await backend.lastSession)
        let collected = collect(events)

        await session.queueResultOnFinalize(SpeechRecognitionResult(sequence: 0, text: "tail", isFinal: true))
        await provider.stop()

        let result = await collected.values()
        #expect(eventMatches(result.last, .final(take, "tail")))
        #expect(await session.finalizeCount == 1)
    }

    @Test func testCancelAndPrepareRaceIsWonByCancel() async throws {
        let inventory = FakeSpeechAssetInventory(
            canonicalLocale: Locale(identifier: "fr-FR"),
            status: .requiresDownload,
            prepareDelayMilliseconds: 50
        )
        let backend = FakeSpeechRecognitionBackend()
        let provider = AppleSpeechProvider(
            backend: backend,
            modelController: SpeechModelController(assetInventory: inventory)
        )
        let preparing = Task {
            try await provider.prepare(locale: Locale(identifier: "fr-FR"))
        }

        for _ in 0..<100 {
            if await inventory.downloadStarted { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(await inventory.downloadStarted)
        await provider.cancel()

        do {
            _ = try await preparing.value
            Issue.record("prepare completed after cancellation")
        } catch let error as SpeechFailure {
            #expect(error == .cancelled)
        }
    }

    @Test func testCancelStopsCaptureAndIgnoresLateResults() async throws {
        let capture = CancellationCapture()
        let (provider, backend) = makeProvider(audioCapture: AudioCaptureAdapter(capture))
        let take = makeTake()
        let events = try await provider.start(take: take, locale: Locale(identifier: "fr-FR"), audio: emptyAudioStream())
        let session = try #require(await backend.lastSession)
        let collected = collect(events)

        await provider.cancel()
        await session.emit(SpeechRecognitionResult(sequence: 0, text: "late", isFinal: true))
        try await Task.sleep(for: .milliseconds(10))

        #expect(!(await provider.isActive))
        #expect(capture.cancelCount == 1)
        #expect(await collected.values().isEmpty)
    }

    @Test func testUnexpectedBackpressureStreamEndBecomesSpeechError() async throws {
        let (provider, backend) = makeProvider(audioCapture: AudioCaptureAdapter(FakeBackpressureCapture()))
        let take = makeTake()
        let events = try await provider.start(take: take, locale: Locale(identifier: "fr-FR"), audio: emptyAudioStream())
        let session = try #require(await backend.lastSession)
        let collected = collect(events)

        await session.finishUnexpectedly()
        let result = await collected.values()

        #expect(eventListContains(result, .failed(take, .backpressure)))
    }

    private func makeProvider(audioCapture: AudioCaptureAdapter? = nil) -> (AppleSpeechProvider, FakeSpeechRecognitionBackend) {
        let inventory = FakeSpeechAssetInventory(
            canonicalLocale: Locale(identifier: "fr-FR"),
            status: .ready
        )
        let backend = FakeSpeechRecognitionBackend()
        return (
            AppleSpeechProvider(
                backend: backend,
                modelController: SpeechModelController(assetInventory: inventory),
                audioCapture: audioCapture
            ),
            backend
        )
    }

    private func makeTake() -> VoiceTake {
        VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
    }

    private func emptyAudioStream() -> AsyncStream<AudioSegment> {
        AsyncStream { continuation in continuation.finish() }
    }

    private func collect(_ stream: AsyncStream<SpeechEvent>) -> EventCollector {
        EventCollector(stream: stream)
    }
}

private func eventListContains(_ events: [SpeechEvent], _ expected: SpeechEvent) -> Bool {
    events.contains { eventMatches($0, expected) }
}

private func eventMatches(_ actual: SpeechEvent?, _ expected: SpeechEvent) -> Bool {
    guard let actual else { return false }
    switch (actual, expected) {
    case let (.preview(actualTake, actualText), .preview(expectedTake, expectedText)):
        return actualTake == expectedTake && actualText == expectedText
    case let (.stable(actualTake, actualText), .stable(expectedTake, expectedText)):
        return actualTake == expectedTake && actualText == expectedText
    case let (.final(actualTake, actualText), .final(expectedTake, expectedText)):
        return actualTake == expectedTake && actualText == expectedText
    case let (.failed(actualTake, actualFailure), .failed(expectedTake, expectedFailure)):
        return actualTake == expectedTake && actualFailure == expectedFailure
    default:
        return false
    }
}

private actor FakeSpeechAssetInventory: SpeechAssetInventory {
    let canonicalLocale: Locale?
    let status: SpeechModelStatus
    let downloadedStatus: SpeechModelStatus
    let prepareDelayMilliseconds: UInt64
    private(set) var downloadCount = 0
    private(set) var downloadStarted = false

    init(
        canonicalLocale: Locale?,
        status: SpeechModelStatus,
        downloadedStatus: SpeechModelStatus = .ready,
        prepareDelayMilliseconds: UInt64 = 0
    ) {
        self.canonicalLocale = canonicalLocale
        self.status = status
        self.downloadedStatus = downloadedStatus
        self.prepareDelayMilliseconds = prepareDelayMilliseconds
    }

    func canonicalLocale(for locale: Locale) async -> Locale? {
        canonicalLocale
    }

    func status(for locale: Locale) async -> SpeechModelStatus {
        status
    }

    func download(locale: Locale) async throws -> SpeechModelStatus {
        downloadCount += 1
        downloadStarted = true
        if prepareDelayMilliseconds > 0 {
            try await Task.sleep(for: .milliseconds(prepareDelayMilliseconds))
        }
        return downloadedStatus
    }
}

private actor FakeSpeechRecognitionBackend: SpeechRecognitionBackend {
    private(set) var prepareCount = 0
    private(set) var startedLocales: [String] = []
    private(set) var lastSession: FakeSpeechRecognitionSession?

    func prepare(locale: Locale) async throws -> SpeechModelStatus {
        prepareCount += 1
        return .ready
    }

    func start(locale: Locale, audio: AsyncStream<AudioSegment>) async throws -> any SpeechRecognitionSession {
        startedLocales.append(locale.identifier)
        let session = FakeSpeechRecognitionSession()
        lastSession = session
        return session
    }
}

private actor FakeSpeechRecognitionSession: SpeechRecognitionSession {
    private let stream: AsyncThrowingStream<SpeechRecognitionResult, Error>
    private let continuation: AsyncThrowingStream<SpeechRecognitionResult, Error>.Continuation
    private var queuedOnFinalize: [SpeechRecognitionResult] = []
    private(set) var finalizeCount = 0

    init() {
        let (stream, continuation) = AsyncThrowingStream<SpeechRecognitionResult, Error>.makeStream()
        self.stream = stream
        self.continuation = continuation
    }

    nonisolated var results: AsyncThrowingStream<SpeechRecognitionResult, Error> { stream }

    func emit(_ result: SpeechRecognitionResult) {
        continuation.yield(result)
    }

    func queueResultOnFinalize(_ result: SpeechRecognitionResult) {
        queuedOnFinalize.append(result)
    }

    func finalizeAndFinishThroughEndOfInput() async throws {
        finalizeCount += 1
        queuedOnFinalize.forEach { continuation.yield($0) }
        continuation.finish()
    }

    func cancelAndFinishNow() async {
        continuation.finish()
    }

    func finishUnexpectedly() {
        continuation.finish()
    }
}

private final class EventCollector: @unchecked Sendable {
    private let storage = EventStorage()
    private let task: Task<[SpeechEvent], Never>

    init(stream: AsyncStream<SpeechEvent>) {
        let storage = storage
        task = Task {
            for await event in stream {
                storage.append(event)
            }
            return storage.values()
        }
    }

    func snapshot() async -> [SpeechEvent] {
        await Task.yield()
        return storage.values()
    }

    func values() async -> [SpeechEvent] {
        await task.value
    }
}

private final class EventStorage: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [SpeechEvent] = []

    func append(_ event: SpeechEvent) {
        lock.lock()
        events.append(event)
        lock.unlock()
    }

    func values() -> [SpeechEvent] {
        lock.lock()
        defer { lock.unlock() }
        return events
    }
}

private struct FakeBackpressureCapture: AudioCapturing {
    func start(take: VoiceTake) throws -> AsyncStream<AudioSegment> { emptyStream() }
    func stop() async {}
    func cancel() {}
    func backpressure(for take: VoiceTake) -> AudioBackpressure? { AudioBackpressure() }

    private func emptyStream() -> AsyncStream<AudioSegment> {
        AsyncStream { continuation in continuation.finish() }
    }
}

private final class CancellationCapture: AudioCapturing, @unchecked Sendable {
    private let lock = NSLock()
    private var cancellations = 0

    var cancelCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return cancellations
    }

    func start(take: VoiceTake) throws -> AsyncStream<AudioSegment> {
        AsyncStream { continuation in continuation.finish() }
    }

    func stop() async {}

    func cancel() {
        lock.lock()
        cancellations += 1
        lock.unlock()
    }

    func backpressure(for take: VoiceTake) -> AudioBackpressure? { nil }
}
