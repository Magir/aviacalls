import AviaCallsCore
import Foundation
import WhisperKit

/// Локальный распознаватель дорожки: Whisper или GigaAM.
protocol LocalTranscriber: Actor {
    /// `levels` — громкость дорожки (Pipeline.levels), `offset` — начало дорожки в шкале встречи.
    func words(audio: URL, offset: Double, levels: [Float]) async throws -> [Word]
    /// Освобождает модель в памяти, следующий вызов загрузит её заново.
    func unload()
}

extension Transcriber: LocalTranscriber {}

/// GigaAM v4 через sherpa-onnx. Модель обучена на отрезках до 30 с, поэтому дорожку режем на куски речи до 25 с
/// по громкости. Целые окна, как Whisper, она не теряет, повторная расшифровка пропусков не нужна.
actor GigaAMTranscriber: LocalTranscriber {
    private var recognizer: SherpaRecognizer?
    private static let maxChunk = 25.0
    private static let batch = 8

    func unload() { recognizer = nil }

    func words(audio: URL, offset: Double, levels: [Float]) async throws -> [Word] {
        try Task.checkCancellation()
        guard GigaAMModel.isInstalled else { throw ModelMissing() }
        guard SilenceGate.loudestWindow(levels, seconds: 30) != nil else { return [] }
        // одиночный щелчок громкий, но короче куска речи: модель на 250 МБ ради него не грузим
        let chunks = TranscriptionAudioChunk.owning(SilenceGate.speechChunks(levels, maxLength: Self.maxChunk))
        guard !chunks.isEmpty else { return [] }
        if recognizer == nil {
            recognizer = try SherpaRecognizer(folder: GigaAMModel.folder)
            NSLog("GigaAMTranscriber: модель загружена")
        }
        let active = recognizer!   // удерживаем на время запуска: unload может освободить его между await
        var words: [Word] = []
        for start in stride(from: 0, to: chunks.count, by: Self.batch) {
            // Пачка распознаётся синхронно, секунды на CPU. Между пачками отдаём поток: так отмена и unload
            // срабатывают не позже чем через одну пачку.
            await Task.yield()
            try Task.checkCancellation()
            let group = Array(chunks[start..<min(start + Self.batch, chunks.count)])
            let clips = try group.map { chunk in
                AudioProcessor.convertBufferToArray(buffer: try AudioProcessor.loadAudio(fromPath: audio.path, startTime: chunk.start, endTime: chunk.end))
            }
            for (chunk, result) in zip(group, active.recognize(clips)) {
                let found = TokenWords.words(tokens: result.tokens, times: result.times, logProbs: result.logProbs,
                                             end: chunk.end - chunk.start)
                words += chunk.place(found, offset: offset)
            }
        }
        return words.sorted { $0.start < $1.start }
    }
}
