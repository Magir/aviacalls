import AVFoundation
import AviaCallsCore
import Foundation

enum Pipeline {
    /// Папка встречи → transcript.md. Готовые segments.json не требуют ни модели, ни сети.
    static func process(dir: URL, transcriber: any LocalTranscriber, configuration: TranscriptionConfiguration = .local) async throws {
        let store = MeetingStore(existing: dir)
        // meeting.json может не быть, если приложение убили до первого сохранения
        let info = (try? store.loadInfo()) ?? MeetingInfo(title: nil, start: Date(), end: nil, participants: [], myName: nil,
                                                           namesRead: false, micOffset: 0, zoomOffset: 0)
        let timeline = try store.loadTimeline()

        let words: TrackWords
        if let saved = store.loadWords() {
            words = saved
        } else {
            func track(_ name: String, _ offset: Double) async throws -> [Word] {
                try Task.checkCancellation()
                let url = store.audioURL(name)
                let levels = try levels(of: url)
                if configuration.mode == .openRouter {
                    let client = OpenRouterTranscriber()
                    let cloud = CloudTranscriptionTrack { data, duration in
                        try await client.transcribe(audio: data, format: "wav", key: configuration.key,
                                                    model: configuration.model, language: configuration.language, duration: duration)
                    }
                    return try await cloud.words(audio: url, offset: offset, levels: levels, model: configuration.model,
                                                 language: configuration.language, store: store)
                }
                return try await transcriber.words(audio: url, offset: offset, levels: levels)
            }
            words = TrackWords(mic: try await track("mic", info.micOffset), zoom: try await track("zoom", info.zoomOffset))
            try Task.checkCancellation()
            try store.save(words: words)
        }

        // запомненное имя годится, только если такой участник был на этой встрече; иначе вычисляем по микрофону
        var me = info.myName
        if me == nil || !info.participants.contains(me!) {
            if let inferred = Attributor.inferMe(timeline) {
                me = inferred
                UserDefaults.standard.set(inferred, forKey: "myName")
            }
        }
        let zoom = audible(words.zoom, "zoom", offset: info.zoomOffset, store)
        let mic = audible(words.mic, "mic", offset: info.micOffset, store)
        let voices = try await voiceSpans(dir: dir, store: store, timeline: timeline, myName: me ?? "Я",
                                      end: (mic + zoom).map(\.end).max() ?? 0)
        let utterances = Attributor.attribute(mic: mic, zoom: zoom, timeline: timeline, myName: me ?? "Я", voices: voices)
        let transcript = TranscriptRenderer.document(title: info.title ?? "Встреча", start: info.start, participants: info.participants,
                                                       utterances: utterances, screenshots: store.loadScreenshots())
        try TranscriptCorrection.saveSpeakers(transcript.speakers, source: transcript.text, in: dir)
        try store.save(transcript: transcript.text)
        for name in ["mic", "zoom"] { compress(dir.appendingPathComponent("\(name).caf")) }
        _ = try? await mix(dir: dir)
    }

    /// Голоса дорожки Zoom с именами. Диаризация идёт один раз, результат лежит в voices.json; имена раздаются
    /// при каждой сборке. Нет моделей, диаризация упала или не уложилась во время — пусто, подпись как раньше.
    /// Неудача запоминается в voices.failed.json: следующая сборка не тратит на неё минуты, пока не обновятся код или модели.
    private static func voiceSpans(dir: URL, store: MeetingStore, timeline: [TimedEvent], myName: String, end: Double) async throws -> [VoiceSpan] {
        var voices = store.loadVoices()
        let executable = Bundle.main.executableURL.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path) }
        let app = VoiceFailure.build(version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                                     executableModified: executable?[.modificationDate] as? Date)
        let failed = store.loadVoiceFailure().map { !$0.allowsRetry(app: app, modelsInstalledAt: VoiceModel.package.installedAt) } ?? false
        if voices == nil, failed {
            NSLog("Pipeline: диаризация этой встречи уже не удалась (voices.failed.json), подпись только по микрофонам")
        } else if voices == nil, VoiceModel.isInstalled, FileManager.default.fileExists(atPath: store.audioURL("zoom").path) {
            let duration = (try? AVAudioFile(forReading: store.audioURL("zoom"))).map { Double($0.length) / $0.processingFormat.sampleRate } ?? 0
            do {
                try await VoiceProcess.run(dir: dir, timeout: max(600, duration))
                voices = store.loadVoices()
                store.removeVoiceFailure()
            } catch {
                try Task.checkCancellation()   // расшифровку остановили: транскрипт без голосов не пишем, и это не неудача
                NSLog("Pipeline: диаризация не удалась, подпись только по микрофонам: %@", "\(error)")
                try? store.save(voiceFailure: VoiceFailure(app: app, at: Date(), reason: error.localizedDescription))
            }
        }
        guard let voices, !voices.segments.isEmpty else { return [] }
        let names = VoiceNaming.names(voices.segments, timeline: timeline, myName: myName, end: end)
        // в системный лог — без имён: участники обозначены номерами по алфавиту
        let people = Set(names.values.flatMap { Array($0.shares.keys) + Array($0.labels.keys) + ($0.name.map { [$0] } ?? []) }).sorted()
        func id(_ name: String) -> String { people.firstIndex(of: name).map { "участник \($0 + 1)" } ?? "участник ?" }
        for (voice, r) in names.sorted(by: { $0.key < $1.key }) {
            let shares = r.shares.filter { $0.value >= 0.5 }.sorted { $0.value > $1.value }.map { String(format: "%@ %.2f", id($0.key), $0.value) }
            let muted = r.muted.filter { $0.value >= 1 && (r.shares[$0.key] ?? 0) >= 0.5 }.sorted { $0.value > $1.value }.map { String(format: "%@ %.0f с", id($0.key), $0.value) }
            NSLog("Pipeline: голос %d: %.0f с, %@ (%@); доли: %@; в мьюте: %@", voice, r.speech, r.name.map(id) ?? "без имени", r.reason?.rawValue ?? "-",
                  shares.joined(separator: ", "), muted.joined(separator: ", "))
        }
        return VoiceNaming.spans(voices.segments, names: names)
    }

    /// Копия транскрипта в папку из настройки: defaults write ru.magir.aviacalls transcriptExportDir "~/Vault/00-Inbox".
    /// Берёт лучшую версию на диске: вычитанную, если постобработка уже прошла. Имя файла то же, поэтому
    /// вычитанная версия перезаписывает исходную. Ошибка выгрузки расшифровку не ломает.
    static func export(dir: URL) {
        guard let target = TranscriptExporter.directory(from: UserDefaults.standard.string(forKey: "transcriptExportDir")) else { return }
        guard let transcript = TranscriptExporter.currentTranscript(in: dir) else {
            NSLog("Pipeline: нечего выгружать, нет транскрипта в %@", dir.path)
            return
        }
        let info = TranscriptExporter.info(meetingDir: dir)
        do {
            let url = try TranscriptExporter.export(transcript: transcript, info: info, meetingDir: dir, to: target)
            NSLog("Pipeline: транскрипт выгружен в %@", url.path)
        } catch {
            NSLog("Pipeline: выгрузка транскрипта в %@ не удалась: %@", target.path, "\(error)")
        }
    }

    /// segments.json хранит слова распознавания; тишину и галлюцинации отсеиваем при каждой сборке транскрипта,
    /// чтобы пороги можно было менять без повторной расшифровки. В облаке тот же Whisper с теми же дежурными фразами;
    /// вероятностей слов оттуда нет, поэтому фильтр неуверенных обрывков там сам не срабатывает.
    private static func audible(_ words: [Word], _ name: String, offset: Double, _ store: MeetingStore) -> [Word] {
        guard let levels = try? levels(of: store.audioURL(name)) else { return words }
        let audible = SilenceGate.keep(words, levels: levels, offset: offset)
        let clean = HallucinationGate.keep(audible)
        NSLog("Pipeline: дорожка %@: %d слов распознано, %d после фильтра тишины, %d после фильтра галлюцинаций",
              name, words.count, audible.count, clean.count)
        return clean
    }

    /// Громкость дорожки (RMS) по отсчётам длиной SilenceGate.frame.
    static func levels(of url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)   // читает во float, 1.0 — полная шкала
        let step = AVAudioFrameCount(file.processingFormat.sampleRate * SilenceGate.frame)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: step) else { return [] }
        var out: [Float] = []
        while file.framePosition < file.length {
            try file.read(into: buffer, frameCount: step)
            guard buffer.frameLength > 0, let samples = buffer.floatChannelData?[0] else { break }
            var sum: Float = 0
            for i in 0..<Int(buffer.frameLength) { sum += samples[i] * samples[i] }
            out.append((sum / Float(buffer.frameLength)).squareRoot())
        }
        return out
    }

    /// Сводит две дорожки в один файл для прослушивания: recording.m4a. Раздельные дорожки остаются для подписи по голосу.
    @discardableResult
    static func mix(dir: URL) async throws -> URL {
        let store = MeetingStore(existing: dir)
        let info = try? store.loadInfo()
        let out = dir.appendingPathComponent("recording.m4a")
        let composition = AVMutableComposition()
        for (name, offset) in [("mic", info?.micOffset ?? 0), ("zoom", info?.zoomOffset ?? 0)] {
            let asset = AVURLAsset(url: store.audioURL(name))
            // пустая дорожка — обычное дело (Zoom не открывал микрофон), а вставка нулевой длины роняет всё сведение
            guard let source = try? await asset.loadTracks(withMediaType: .audio).first,
                  let duration = try? await asset.load(.duration), duration.seconds > 0,
                  let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
            try track.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: source,
                                      at: CMTime(seconds: offset, preferredTimescale: 16000))
        }
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetAppleM4A) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try? FileManager.default.removeItem(at: out)
        export.outputURL = out
        export.outputFileType = .m4a
        await export.export()
        if let error = export.error { throw error }
        return out
    }

    /// CAF → m4a системным afconvert; исходник удаляем только при успехе.
    private static func compress(_ caf: URL) {
        guard FileManager.default.fileExists(atPath: caf.path) else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/afconvert")
        process.arguments = ["-f", "m4af", "-d", "aac", "-b", "32000", caf.path, caf.deletingPathExtension().appendingPathExtension("m4a").path]
        guard (try? process.run()) != nil else { return }
        process.waitUntilExit()
        if process.terminationStatus == 0 { try? FileManager.default.removeItem(at: caf) }
    }
}
