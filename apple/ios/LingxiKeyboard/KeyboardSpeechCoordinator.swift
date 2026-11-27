import Foundation
import LingxiIOSVoice
import LingxiVoiceContracts

@MainActor
final class KeyboardSpeechCoordinator {
    enum Status: Equatable {
        case idle
        case listening
        case failed(String)
    }

    private let permissions: IOSSystemVoicePermissions
    private let capture: IOSAudioCaptureDriver
    private let speech: AppleSpeechProvider
    private let locale: @MainActor () -> Locale
    private let insertText: @MainActor (String) -> Void
    private var take: VoiceTake?
    private var task: Task<Void, Never>?
    private var generation: UInt64 = 0

    var status: Status = .idle
    var onChange: () -> Void = {}

    init(locale: @escaping @MainActor () -> Locale,
         insertText: @escaping @MainActor (String) -> Void) {
        let inventory = AppleSpeechAssetInventory()
        permissions = IOSSystemVoicePermissions()
        capture = IOSAudioCaptureDriver()
        speech = AppleSpeechProvider(
            backend: AppleSpeechRecognitionBackend(),
            modelController: SpeechModelController(assetInventory: inventory))
        self.locale = locale
        self.insertText = insertText
        capture.onInterruption = { [weak self] in
            self?.cancel(message: "录音被系统中断。")
        }
    }

    var isListening: Bool { take != nil }

    func toggle() {
        if take != nil {
            finish()
            return
        }
        start()
    }

    func cancel() {
        cancel(message: nil)
    }

    private func start() {
        generation &+= 1
        let take = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: generation)
        self.take = take
        status = .listening
        onChange()
        task?.cancel()
        task = Task { [weak self] in
            guard let self else { return }
            await self.run(take: take)
        }
    }

    private func run(take: VoiceTake) async {
        do {
            var permission = permissions.microphone
            if permission == .notDetermined {
                permission = await permissions.requestMicrophone()
            }
            guard isCurrent(take), permission == .authorized else {
                fail(take: take, message: "请允许灵犀键盘使用麦克风。")
                return
            }
            let selectedLocale = locale()
            let prepared = try await speech.prepare(locale: selectedLocale)
            guard isCurrent(take), prepared == .ready else {
                fail(take: take, message: "当前语言的本地语音模型不可用。")
                return
            }
            let audio = try capture.start(take: take)
            let events = try await speech.start(take: take, locale: selectedLocale, audio: audio)
            for await event in events {
                guard isCurrent(take) else { return }
                if case let .final(eventTake, text) = event, eventTake == take, !text.isEmpty {
                    insertText(text)
                    await stopCurrent(take)
                    return
                }
                if case let .failed(eventTake, _) = event, eventTake == take {
                    fail(take: take, message: "语音识别失败。")
                    return
                }
            }
        } catch is CancellationError {
            return
        } catch {
            fail(take: take, message: "语音输入不可用：\(error.localizedDescription)")
        }
    }

    private func finish() {
        guard let take else { return }
        task = Task { [weak self] in
            guard let self else { return }
            await capture.stop(take: take)
            await speech.stop(take: take)
            guard isCurrent(take) else { return }
            self.take = nil
            self.status = .idle
            self.onChange()
        }
    }

    private func stopCurrent(_ take: VoiceTake) async {
        await capture.stop(take: take)
        await speech.stop(take: take)
        guard isCurrent(take) else { return }
        self.take = nil
        task = nil
        status = .idle
        onChange()
    }

    private func cancel(message: String?) {
        task?.cancel()
        task = nil
        if let take {
            capture.cancel(take: take)
            Task { await speech.cancel(take: take) }
        }
        take = nil
        status = message.map(Status.failed) ?? .idle
        onChange()
    }

    private func fail(take: VoiceTake, message: String) {
        guard isCurrent(take) else { return }
        capture.cancel(take: take)
        Task { await speech.cancel(take: take) }
        self.take = nil
        task = nil
        status = .failed(message)
        onChange()
    }

    private func isCurrent(_ take: VoiceTake) -> Bool {
        self.take == take
    }
}
