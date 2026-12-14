import AVFoundation
import AviaCallsCore
import CSherpaOnnx
import Foundation
import WhisperKit

/// Диаризация дорожки Zoom: кто из голосов где звучит. Имён не знает, их раздаёт VoiceNaming.
///
/// Целиком часовую запись sherpa-onnx диаризует с пиком памяти 1,6–3,2 ГБ: кластеризация идёт по эмбеддингу
/// на каждое окно сегментации, и матрица расстояний растёт квадратично. Поэтому режем на куски по `chunk` секунд,
/// в каждом куске sherpa находит свои голоса, по каждому голосу куска считаем один эмбеддинг из его самых длинных
/// отрезков и склеиваем голоса кусков между собой (VoiceClustering).
final class VoiceDiarizer {
    struct Settings {
        /// Порог кластеризации sherpa внутри куска (косинусное расстояние, полная связь). Больше — меньше голосов.
        var threshold: Float = 0.8
        /// Порог склейки голосов разных кусков (косинусное расстояние между эмбеддингами, средняя связь).
        var merge: Double = 0.5
        /// Длина куска, секунд.
        var chunk: Double = 600
        var threads: Int32 = 4
        /// Не склеивать голоса, которые sherpa разделила внутри одного куска.
        var keepChunkVoicesApart = false
    }

    struct Stats {
        var duration = 0.0
        var chunks = 0
        var chunkVoices = 0
        var voices = 0
    }

    private let diarizer: OpaquePointer
    private let extractor: OpaquePointer
    private let settings: Settings
    /// Сколько секунд самых длинных отрезков голоса куска идёт в его эмбеддинг.
    private static let embeddingSpeech = 30.0
    private static let sampleRate = 16000

    struct Failed: LocalizedError {
        var errorDescription: String? { "Не получилось загрузить модели голосов. Удали их в настройках и поставь заново." }
    }

    init(settings: Settings = Settings()) throws {
        self.settings = settings
        var owned: [UnsafeMutablePointer<CChar>] = []
        defer { owned.forEach { free($0) } }
        func c(_ s: String) -> UnsafePointer<CChar> {
            let p = strdup(s)!
            owned.append(p)
            return UnsafePointer(p)
        }
        var config = SherpaOnnxOfflineSpeakerDiarizationConfig()
        config.segmentation.pyannote.model = c(VoiceModel.segmentation.path)
        config.segmentation.num_threads = settings.threads
        config.segmentation.provider = c("cpu")
        config.embedding.model = c(VoiceModel.embedding.path)
        config.embedding.num_threads = settings.threads
        config.embedding.provider = c("cpu")
        config.clustering.num_clusters = 0
        config.clustering.threshold = settings.threshold
        config.min_duration_on = 0.3
        config.min_duration_off = 0.5
        var embedding = SherpaOnnxSpeakerEmbeddingExtractorConfig()
        embedding.model = c(VoiceModel.embedding.path)
        embedding.num_threads = settings.threads
        embedding.provider = c("cpu")
        guard let d = SherpaOnnxCreateOfflineSpeakerDiarization(&config) else { throw Failed() }
        guard let e = SherpaOnnxCreateSpeakerEmbeddingExtractor(&embedding) else {
            SherpaOnnxDestroyOfflineSpeakerDiarization(d)
            throw Failed()
        }
        diarizer = d
        extractor = e
    }

    deinit {
        SherpaOnnxDestroyOfflineSpeakerDiarization(diarizer)
        SherpaOnnxDestroySpeakerEmbeddingExtractor(extractor)
    }

    /// Голоса дорожки. `offset` — начало дорожки в шкале встречи.
    func run(audio: URL, offset: Double, log: (String) -> Void = { _ in }) throws -> (VoiceDiarization, Stats, [Unit]) {
        let file = try AVAudioFile(forReading: audio)
        var stats = Stats()
        stats.duration = Double(file.length) / file.processingFormat.sampleRate
        // куски равной длины, не длиннее chunk: хвост в пару минут кластеризуется плохо
        let count = max(1, Int((stats.duration / settings.chunk).rounded(.up)))
        let step = stats.duration / Double(count)
        stats.chunks = count

        var units: [Unit] = []
        for k in 0..<count {
            let from = Double(k) * step, to = k == count - 1 ? stats.duration : Double(k + 1) * step
            let samples = AudioProcessor.convertBufferToArray(buffer: try AudioProcessor.loadAudio(fromPath: audio.path, startTime: from, endTime: to))
            let found = diarize(samples)
            let local = Dictionary(grouping: found, by: \.speaker)
            for (_, segments) in local.sorted(by: { $0.key < $1.key }) {
                let spans = segments.map { (start: Double($0.start), end: Double($0.end)) }
                units.append(Unit(embedding: embed(samples, spans), segments: spans.map { ($0.start + from, $0.end + from) }, chunk: k))
            }
            log("кусок \(k + 1)/\(count): \(Int(from))–\(Int(to)) с, голосов \(local.count), отрезков \(found.count)")
        }
        stats.chunkVoices = units.count
        let voices = Self.assemble(units, merge: settings.merge, apart: settings.keepChunkVoicesApart, offset: offset)
        stats.voices = Set(voices.segments.map(\.voice)).count
        return (voices, stats, units)
    }

    /// Голос одного куска: эмбеддинг и отрезки в шкале дорожки.
    struct Unit {
        var embedding: [Float]?
        var segments: [(start: Double, end: Double)]
        var chunk: Int
    }

    /// Склейка голосов кусков в голоса встречи.
    static func assemble(_ units: [Unit], merge: Double, apart: Bool, offset: Double) -> VoiceDiarization {
        // голоса без эмбеддинга (одни обрывки короче секунды) не склеиваем: у каждого свой номер, имени они не получат
        let withEmbedding = units.indices.filter { units[$0].embedding != nil }
        var cannotLink: Set<[Int]> = []
        if apart {
            for (a, i) in withEmbedding.enumerated() { for (b, j) in withEmbedding.enumerated() where a < b && units[i].chunk == units[j].chunk { cannotLink.insert([a, b]) } }
        }
        let merged = VoiceClustering.merge(withEmbedding.map { units[$0].embedding! }, threshold: merge, cannotLink: cannotLink)
        var voice = [Int](repeating: -1, count: units.count)
        for (i, label) in zip(withEmbedding, merged) { voice[i] = label }
        var next = (merged.max() ?? -1) + 1
        for i in units.indices where voice[i] < 0 { voice[i] = next; next += 1 }
        var segments: [VoiceSegment] = []
        for (i, unit) in units.enumerated() {
            segments += unit.segments.map { VoiceSegment(start: $0.start + offset, end: $0.end + offset, voice: voice[i]) }
        }
        return VoiceDiarization(segments: segments.sorted { $0.start < $1.start })
    }

    private func diarize(_ samples: [Float]) -> [SherpaOnnxOfflineSpeakerDiarizationSegment] {
        guard !samples.isEmpty else { return [] }
        let result = samples.withUnsafeBufferPointer {
            SherpaOnnxOfflineSpeakerDiarizationProcess(diarizer, $0.baseAddress, Int32($0.count))
        }
        guard let result else { return [] }
        defer { SherpaOnnxOfflineSpeakerDiarizationDestroyResult(result) }
        let n = Int(SherpaOnnxOfflineSpeakerDiarizationResultGetNumSegments(result))
        guard n > 0, let sorted = SherpaOnnxOfflineSpeakerDiarizationResultSortByStartTime(result) else { return [] }
        defer { SherpaOnnxOfflineSpeakerDiarizationDestroySegment(sorted) }
        return Array(UnsafeBufferPointer(start: sorted, count: n))
    }

    /// Эмбеддинг голоса по его самым длинным отрезкам куска, склеенным подряд. nil — речи меньше секунды.
    private func embed(_ samples: [Float], _ spans: [(start: Double, end: Double)]) -> [Float]? {
        var clip: [Float] = []
        var taken = 0.0
        for s in spans.sorted(by: { $0.end - $0.start > $1.end - $1.start }) where taken < Self.embeddingSpeech {
            let a = max(0, Int(s.start * Double(Self.sampleRate))), b = min(samples.count, Int(s.end * Double(Self.sampleRate)))
            guard b > a else { continue }
            clip += samples[a..<b]
            taken += s.end - s.start
        }
        guard taken >= 1 else { return nil }
        guard let stream = SherpaOnnxSpeakerEmbeddingExtractorCreateStream(extractor) else { return nil }
        defer { SherpaOnnxDestroyOnlineStream(stream) }
        clip.withUnsafeBufferPointer { SherpaOnnxOnlineStreamAcceptWaveform(stream, Int32(Self.sampleRate), $0.baseAddress, Int32($0.count)) }
        SherpaOnnxOnlineStreamInputFinished(stream)
        guard SherpaOnnxSpeakerEmbeddingExtractorIsReady(extractor, stream) != 0,
              let v = SherpaOnnxSpeakerEmbeddingExtractorComputeEmbedding(extractor, stream) else { return nil }
        defer { SherpaOnnxSpeakerEmbeddingExtractorDestroyEmbedding(v) }
        return Array(UnsafeBufferPointer(start: v, count: Int(SherpaOnnxSpeakerEmbeddingExtractorDim(extractor))))
    }
}
