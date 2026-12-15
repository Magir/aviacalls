import ApplicationServices
import AviaCallsCore
import Foundation
import ImageIO
import UserNotifications

enum CLI {
    /// Печатает снимок окна встречи в JSON — так снимаем фикстуры для тестов.
    static func dumpAX() {
        guard AXIsProcessTrusted() else { fail("нет доступа: Системные настройки → Конфиденциальность → Универсальный доступ") }
        let reader = ZoomReader()
        guard let snapshot = reader.read() else { fail("окно встречи Zoom не найдено; окна: \(reader.windowsSummary())") }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        print(String(decoding: try! enc.encode(snapshot), as: UTF8.self))
        let parsed = ZoomTreeParser.parse(window: snapshot.window, muteMenuTitle: snapshot.muteMenuTitle)
        FileHandle.standardError.write(Data("разобрано: \(parsed)\n".utf8))
    }

    /// Пишет обе дорожки N секунд во временную папку — ручная проверка захвата.
    static func recordTest(seconds: Double) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("aviacalls-record-\(Int(Date().timeIntervalSince1970))")
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let audio = AudioCapture()
        do { try audio.start(dir: dir, at: Date()) } catch { fail("захват не стартовал: \(error)") }
        // ручная проверка: звука Zoom не ждём, открываем сразу. Не запускать перед входом в звонок Zoom — повесит его на «Соединении»
        audio.follow(CaptureGate.Zoom(input: true, output: true), at: Date())
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        let alive = audio.zoomAlive
        let offsets = audio.stop()
        print("папка: \(dir.path)\nzoom пошёл: \(alive)\nсмещения: mic \(offsets.micOffset), zoom \(offsets.zoomOffset)")
    }

    /// Собирает транскрипт для готовой папки встречи — восстановление после падения и пересборка после улучшений.
    static func transcribe(dir: String) {
        let done = DispatchSemaphore(value: 0)
        Task {
            do {
                let folder = URL(fileURLWithPath: dir)
                let cached = MeetingStore(existing: folder).loadWords() != nil
                let mode = TranscriptionMode(rawValue: UserDefaults.standard.string(forKey: "transcriptionMode") ?? "") ?? .local
                let local = LocalModel(setting: UserDefaults.standard.string(forKey: "localModel"),
                                       whisperInstalled: WhisperModel.isInstalled)
                var configuration = TranscriptionConfiguration.local
                if !cached && mode == .openRouter {
                    let model = UserDefaults.standard.string(forKey: "openRouterTranscriptionModel")?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let key = try ProcessInfo.processInfo.environment["OPENROUTER_API_KEY"] ?? PostprocessingSettings.savedAPIKey()
                    configuration = TranscriptionConfiguration(mode: .openRouter, key: key,
                                                               model: model?.isEmpty == false ? model! : OpenRouterTranscriber.defaultModel,
                                                               language: UserDefaults.standard.string(forKey: "whisperLanguage"))
                    print("расшифровываю через OpenRouter; аудио отправляется провайдеру модели…")
                } else if !cached && !local.isInstalled {
                    print("ставлю модель \(local.title) (\(local.downloadSize))…")
                    try await local.install { _ in }
                }
                let transcriber: any LocalTranscriber = local == .gigaam ? GigaAMTranscriber() : Transcriber()
                try await Pipeline.process(dir: folder, transcriber: transcriber, configuration: configuration)
                Pipeline.export(dir: URL(fileURLWithPath: dir))
            } catch { fail("не получилось: \(error)") }
            done.signal()
        }
        done.wait()
        print("готово: \(dir)/transcript.md")
    }

    /// Диаризация дорожки Zoom готовой встречи в voices.json. Так её запускает Pipeline — отдельным процессом, чтобы
    /// падение или нехватка памяти в sherpa-onnx не роняли приложение. Ручки для подбора порогов:
    /// --threshold 0.8 (внутри куска), --chunk 600 (секунд), --threads 4, --merge 0.5 или список через запятую
    /// (склейка кусков), --apart (не склеивать голоса одного куска), --out префикс (писать <префикс>-<merge>.json
    /// вместо voices.json в папке встречи).
    static func diarize(dir: String, args: [String]) {
        func value(_ flag: String) -> String? { args.firstIndex(of: flag).flatMap { args.dropFirst($0 + 1).first } }
        if !VoiceModel.isInstalled {
            print("ставлю модели голосов (\(VoiceModel.downloadSize))…")
            let done = DispatchSemaphore(value: 0)
            Task {
                do { try await VoiceModel.package.install { _ in } } catch { fail("модели голосов не скачались: \(error.localizedDescription)") }
                done.signal()
            }
            done.wait()
        }
        var settings = VoiceDiarizer.Settings()
        if let x = value("--threshold").flatMap(Float.init) { settings.threshold = x }
        if let x = value("--chunk").flatMap(Double.init) { settings.chunk = x }
        if let x = value("--threads").flatMap(Int32.init) { settings.threads = x }
        let merges = value("--merge").map { $0.split(separator: ",").compactMap { Double($0) } } ?? [settings.merge]
        settings.merge = merges.first ?? settings.merge
        settings.keepChunkVoicesApart = args.contains("--apart")
        let folder = URL(fileURLWithPath: dir)
        let store = MeetingStore(existing: folder)
        let offset = (try? store.loadInfo())?.zoomOffset ?? 0
        let started = Date()
        do {
            let (voices, stats, units) = try VoiceDiarizer(settings: settings).run(audio: store.audioURL("zoom"), offset: offset) {
                FileHandle.standardError.write(Data("\($0)\n".utf8))
            }
            var usage = rusage()
            getrusage(RUSAGE_SELF, &usage)
            print(String(format: "длительность %.0f с, время %.0f с, пик памяти %.0f МБ, кусков %d, голосов в кусках %d, голосов %d",
                         stats.duration, Date().timeIntervalSince(started), Double(usage.ru_maxrss) / 1_048_576,
                         stats.chunks, stats.chunkVoices, stats.voices))
            guard let out = value("--out") else { return try store.save(voices: voices) }
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            for merge in merges {
                let v = VoiceDiarizer.assemble(units, merge: merge, apart: settings.keepChunkVoicesApart, offset: offset)
                try enc.encode(v).write(to: URL(fileURLWithPath: "\(out)-\(merge).json"), options: .atomic)
                print("merge \(merge): голосов \(Set(v.segments.map(\.voice)).count)")
            }
        } catch { fail("диаризация не удалась: \(error)") }
    }

    /// Показывает пробное уведомление и печатает, разрешены ли они. Запускать бинарник внутри .app.
    static func notifyTest() {
        let center = UNUserNotificationCenter.current()
        let done = DispatchSemaphore(value: 0)
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in
            center.getNotificationSettings { settings in
                print("уведомления: status=\(settings.authorizationStatus.rawValue) (2 — разрешены), баннеры=\(settings.alertSetting.rawValue) (2 — включены), стиль=\(settings.alertStyle.rawValue) (0 — нет, 1 — баннер, 2 — предупреждение)")
                let content = UNMutableNotificationContent()
                content.title = "AviaCalls: проверка уведомлений"
                content.body = "Так будут выглядеть сообщения о начале и конце записи."
                center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)) { error in
                    print(error.map { "не показано: \($0)" } ?? "уведомление отправлено")
                    done.signal()
                }
            }
        }
        done.wait()
    }

    /// Снимает экран N секунд, как при демонстрации, и печатает, что сохранилось. Для проверки без встречи.
    static func screenTest(seconds: Double) {
        guard ScreenGrabber.allowed else { CGRequestScreenCaptureAccess(); fail("нет разрешения «Запись экрана»: выдай его и повтори") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("aviacalls-screens-\(Int(Date().timeIntervalSince1970))")
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // CLI работает в главном потоке, но компилятор об этом не знает
        let grabber = MainActor.assumeIsolated { ScreenGrabber() }
        MainActor.assumeIsolated { grabber.forceDisplay = true; grabber.begin(dir: dir, start: Date()) }
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        let shots = MainActor.assumeIsolated { grabber.end() }
        print("папка: \(dir.path)\nсохранено кадров: \(shots.count)")
        for s in shots { print("  \(s.time.rounded()) с  \(s.path)") }
    }

    /// Ищет рамку говорящего на сохранённых кадрах встречи (`screens/`) и читает имя под ней — проверка без живой встречи.
    /// Координат плиток в старых записях нет, поэтому работает запасной путь: имя по OCR.
    static func speakerFrames(dir: String) {
        let folder = URL(fileURLWithPath: dir)
        let store = MeetingStore(existing: folder)
        let info = try? store.loadInfo()
        let names = info?.participants ?? []
        let me = info?.myName ?? UserDefaults.standard.string(forKey: "myName")
        let shots = (try? FileManager.default.contentsOfDirectory(at: folder.appendingPathComponent("screens"), includingPropertiesForKeys: nil)) ?? []
        var framed = 0, named = 0
        for url in shots.filter({ $0.pathExtension == "jpg" }).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { continue }
            let started = Date()
            let a = SpeakerWatcher.analyze(image, source: CGRect(x: 0, y: 0, width: image.width, height: image.height), tiles: [], names: names, myName: me)
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            if !a.frames.isEmpty { framed += 1 }
            let verdict: String
            switch a.sight {
            case .speaker(let n): verdict = n; named += 1
            case .nobody: verdict = a.frames.isEmpty ? "рамки нет" : "владелец"
            case .unknown: verdict = "не понял"
            }
            let rects = a.frames.map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))×\(Int($0.height))" }.joined(separator: "; ")
            print("\(url.deletingPathExtension().lastPathComponent)  \(verdict)  [\(rects)]  OCR: \(a.lines.joined(separator: " | "))  \(ms) мс")
        }
        print("кадров: \(shots.count), с рамкой: \(framed), с именем: \(named)")
    }

    /// Тихо спрашивает ленту обновлений и печатает ответ. Запускать бинарник внутри релизной .app.
    static func updateTest() {
        let updater = MainActor.assumeIsolated { AppUpdater() }
        guard updater.isConfigured else { fail("в этой сборке нет адреса ленты обновлений (SUFeedURL/SUPublicEDKey)") }
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            let (checking, available) = MainActor.assumeIsolated { (updater.checking, updater.available) }
            if !checking {
                print(available.map { "доступно обновление \($0)" } ?? "обновлений нет (текущая \(updater.version))")
                return
            }
        }
        fail("лента не ответила за 30 секунд")
    }

    static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(1)
    }
}
