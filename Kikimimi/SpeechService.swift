import AVFoundation
import Speech
import CoreMedia
import UIKit

enum SpeechStartError: LocalizedError {
    case permission, unsupported, audioFormat, foreground

    var errorDescription: String? {
        switch self {
        case .permission: "設定でkikimimiのマイクへのアクセスを許可してください。"
        case .unsupported: "この端末では選択した言語を文字起こしできません。"
        case .audioFormat: "マイクを利用できません。音声入力先を確認してください。"
        case .foreground: "アプリを開いた状態で会話を開始してください。"
        }
    }
}

@MainActor
final class SpeechService {
    private var engine: AVAudioEngine?
    private var analyzer: SpeechAnalyzer?
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var tasks: [Task<Void, Never>] = []
    private var observers: [NSObjectProtocol] = []
    private var stopping = false

    func start(
        language: ConversationLanguage,
        onPreparation: (String) -> Void,
        onText: @escaping (SpeechTranscriber.Result) -> Void,
        onFailure: @escaping @MainActor @Sendable (String) -> Void
    ) async throws {
        guard await AVAudioApplication.requestRecordPermission() else { throw SpeechStartError.permission }
        try Task.checkCancellation()
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: language.rawValue))
        else { throw SpeechStartError.unsupported }

        let transcriber = SpeechTranscriber(locale: locale, preset: .timeIndexedProgressiveTranscription)
        if let installation = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            onPreparation("音声認識モデルをダウンロード中…")
            try await installation.downloadAndInstall()
        }

        try Task.checkCancellation()
        onPreparation("マイクを準備中…")
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        guard let targetFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])
        else { throw SpeechStartError.audioFormat }
        try await analyzer.prepareToAnalyze(in: targetFormat)
        try Task.checkCancellation()
        guard UIApplication.shared.applicationState == .active else { throw SpeechStartError.foreground }

        let audio = AVAudioSession.sharedInstance()
        try audio.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .allowBluetoothHFP])
        try audio.setActive(true)
        do {
            let engine = AVAudioEngine()
            let node = engine.inputNode
            let sourceFormat = node.outputFormat(forBus: 0)
            guard sourceFormat.sampleRate > 0, sourceFormat.channelCount > 0,
                  let converter = AVAudioConverter(from: sourceFormat, to: targetFormat)
            else { throw SpeechStartError.audioFormat }

            let (stream, continuation) = AsyncStream.makeStream(
                of: AnalyzerInput.self, bufferingPolicy: .bufferingNewest(24)
            )
            node.installTap(
                onBus: 0, bufferSize: 4096, format: sourceFormat,
                block: Self.tap(converter: converter, destination: targetFormat, input: continuation)
            )
            do {
                engine.prepare()
                try engine.start()
            } catch {
                node.removeTap(onBus: 0)
                continuation.finish()
                throw error
            }
            self.engine = engine
            self.analyzer = analyzer
            self.input = continuation
            tasks = [
                Task {
                    do {
                        for try await result in transcriber.results {
                            guard !Task.isCancelled else { break }
                            onText(result)
                        }
                        if !Task.isCancelled && !stopping { onFailure("文字起こしが終了しました。") }
                    } catch {
                        if !Task.isCancelled && !stopping { onFailure("文字起こしが中断されました。") }
                    }
                },
                Task {
                    do {
                        try await analyzer.start(inputSequence: stream)
                    } catch {
                        if !Task.isCancelled && !stopping { onFailure("音声認識を続けられませんでした。") }
                    }
                }
            ]
            let interruption = NotificationCenter.default.addObserver(
                forName: AVAudioSession.interruptionNotification, object: audio, queue: .main
            ) { notification in
                let kind = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                if kind == AVAudioSession.InterruptionType.began.rawValue {
                    Task { @MainActor in onFailure("音声入力が中断されました。") }
                }
            }
            let configurationChange = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
            ) { _ in
                Task { @MainActor in onFailure("音声入力先が変更されました。") }
            }
            observers = [interruption, configurationChange]
        } catch {
            try? audio.setActive(false, options: .notifyOthersOnDeactivation)
            throw error
        }
    }

    func finishInput() {
        stopping = true
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        engine = nil
        input?.finish()
        input = nil
    }

    func finalize() async throws {
        guard let analyzer else { return }
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        // Finalization publishes results; also wait for the result consumer to read them.
        for task in tasks { await task.value }
        tasks.removeAll()
        self.analyzer = nil
    }

    func cancel() {
        finishInput()
        tasks.forEach { $0.cancel() }
        tasks.removeAll()
        if let analyzer { Task { await analyzer.cancelAndFinishNow() } }
        analyzer = nil
    }

    private nonisolated static func tap(
        converter: AVAudioConverter, destination: AVAudioFormat,
        input: AsyncStream<AnalyzerInput>.Continuation
    ) -> AVAudioNodeTapBlock {
        { buffer, _ in
            let frames = AVAudioFrameCount(ceil(Double(buffer.frameLength) * destination.sampleRate
                / buffer.format.sampleRate)) + 32
            guard let converted = AVAudioPCMBuffer(pcmFormat: destination, frameCapacity: frames) else { return }
            // The converter can ask for input more than once per tap callback.
            let feeder = AudioBufferFeeder(buffer)
            let status = converter.convert(to: converted, error: nil) { _, state in
                guard let buffer = feeder.take() else {
                    state.pointee = .noDataNow
                    return nil
                }
                state.pointee = .haveData
                return buffer
            }
            if status != .error && converted.frameLength > 0 {
                input.yield(AnalyzerInput(buffer: converted))
            }
        }
    }
}

// AVAudioConverter invokes its input block synchronously on the tap thread.
private final class AudioBufferFeeder: @unchecked Sendable {
    private var buffer: AVAudioPCMBuffer?
    init(_ buffer: AVAudioPCMBuffer) { self.buffer = buffer }
    func take() -> AVAudioPCMBuffer? {
        defer { buffer = nil }
        return buffer
    }
}
