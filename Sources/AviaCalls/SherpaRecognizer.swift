import CSherpaOnnx
import Foundation

/// Распознаватель sherpa-onnx для GigaAM v4 (NeMo-трансдьюсер). Не потокобезопасен: держит его один actor.
final class SherpaRecognizer {
    private let recognizer: OpaquePointer

    struct Failed: LocalizedError {
        var errorDescription: String? { "Не получилось загрузить модель GigaAM. Удали её в настройках и поставь заново." }
    }

    init(folder: URL) throws {
        // строки для C живут до конца init: sherpa копирует конфиг при создании
        var owned: [UnsafeMutablePointer<CChar>] = []
        defer { owned.forEach { free($0) } }
        func c(_ s: String) -> UnsafePointer<CChar> {
            let p = strdup(s)!
            owned.append(p)
            return UnsafePointer(p)
        }
        var config = SherpaOnnxOfflineRecognizerConfig()   // нули во всех полях, в том числе в моделях, которые не используем
        config.feat_config.sample_rate = 16000
        config.feat_config.feature_dim = 64
        config.model_config.transducer.encoder = c(folder.appendingPathComponent("encoder.int8.onnx").path)
        config.model_config.transducer.decoder = c(folder.appendingPathComponent("decoder.onnx").path)
        config.model_config.transducer.joiner = c(folder.appendingPathComponent("joiner.onnx").path)
        config.model_config.tokens = c(folder.appendingPathComponent("tokens.txt").path)
        config.model_config.num_threads = 4
        config.model_config.provider = c("cpu")
        config.decoding_method = c("greedy_search")
        // model_type пустой: тип NeMo-трансдьюсера sherpa берёт из метаданных модели (проверено на example.wav из её репозитория)
        guard let created = SherpaOnnxCreateOfflineRecognizer(&config) else { throw Failed() }
        recognizer = created
    }

    deinit { SherpaOnnxDestroyOfflineRecognizer(recognizer) }

    /// Клипы 16 кГц моно. На выходе токены, время начала каждого от начала клипа и логарифм его вероятности.
    func recognize(_ clips: [[Float]]) -> [(tokens: [String], times: [Float], logProbs: [Float])] {
        let streams = clips.map { clip -> OpaquePointer in
            let stream = SherpaOnnxCreateOfflineStream(recognizer)!
            clip.withUnsafeBufferPointer { SherpaOnnxAcceptWaveformOffline(stream, 16000, $0.baseAddress, Int32($0.count)) }
            return stream
        }
        defer { streams.forEach { SherpaOnnxDestroyOfflineStream($0) } }
        var pointers: [OpaquePointer?] = streams
        SherpaOnnxDecodeMultipleOfflineStreams(recognizer, &pointers, Int32(streams.count))
        return streams.map { stream in
            guard let result = SherpaOnnxGetOfflineStreamResult(stream) else { return ([], [], []) }
            defer { SherpaOnnxDestroyOfflineRecognizerResult(result) }
            let r = result.pointee
            let count = Int(r.count)
            guard count > 0, let tokens = r.tokens_arr, let times = r.timestamps else { return ([], [], []) }
            let logProbs = r.ys_log_probs.map { Array(UnsafeBufferPointer(start: $0, count: count)) } ?? []
            return ((0..<count).map { String(cString: tokens[$0]!) }, Array(UnsafeBufferPointer(start: times, count: count)), logProbs)
        }
    }
}
