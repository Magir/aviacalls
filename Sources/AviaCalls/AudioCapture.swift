import AviaCallsCore
import Foundation

/// Пишет две дорожки встречи: mic.caf и zoom.caf. Захват открывается вслед за звуком самого Zoom (см. CaptureGate):
/// открытый раньше Zoom, он не даёт Zoom запустить звук, и Zoom висит на «Соединении».
final class AudioCapture {
    private var mic: MicCapture?
    private var zoom: ZoomTap?
    private var micWriter: TrackWriter?
    private var zoomWriter: TrackWriter?
    private let micQueue = DispatchQueue(label: "aviacalls.mic")
    private var gate = CaptureGate()
    /// С какого момента идёт захват; nil — ждём звука Zoom. Проверки «звук не пишется» считают от этого момента.
    private(set) var micSince: Date?
    private(set) var zoomSince: Date?

    /// Пошёл ли звук Zoom. false через 15 секунд после открытия tap — скорее всего, нет разрешения на захват звука.
    var zoomAlive: Bool { zoomWriter?.alive ?? false }
    var micAlive: Bool { micWriter?.alive ?? false }
    /// Сколько секунд захват открыт, а звука в дорожке нет; nil — захват закрыт или звука ещё не было.
    func zoomIdle(_ now: Date) -> Double? { idle(zoomWriter, since: zoomSince, now) }
    func micIdle(_ now: Date) -> Double? { idle(micWriter, since: micSince, now) }

    private func idle(_ writer: TrackWriter?, since: Date?, _ now: Date) -> Double? {
        guard let since, let last = writer?.lastWritten else { return nil }
        return now.timeIntervalSince(max(last, since))   // после паузы микрофона считаем от возобновления
    }

    /// Готовит дорожки. Звук пойдёт в них после follow(), когда звук запустит сам Zoom: момент первого звука
    /// TrackWriter запомнит как смещение дорожки, паузу микрофона посреди встречи добьёт тишиной.
    func start(dir: URL, at start: Date) throws {
        let zoomWriter = try TrackWriter(url: dir.appendingPathComponent("zoom.caf"), start: start)
        let micWriter = try TrackWriter(url: dir.appendingPathComponent("mic.caf"), start: start)
        (zoom, mic, self.zoomWriter, self.micWriter) = (ZoomTap(writer: zoomWriter), MicCapture(writer: micWriter), zoomWriter, micWriter)
        (gate, micSince, zoomSince) = (CaptureGate(), nil, nil)
    }

    /// Открывает и закрывает захват вслед за звуком Zoom. Возвращает, что изменилось, — строки для лога.
    @discardableResult
    func follow(_ zoomAudio: CaptureGate.Zoom, at now: Date) -> [String] {
        let old = gate
        guard zoom != nil, gate.update(zoomAudio) else { return [] }
        var changes: [String] = []
        // порядок важен: эхоподавление при старте перестраивает аудиоустройства, и уже запущенный tap замолкает
        if gate.tap && !old.tap {
            zoom?.start()
            zoomSince = now
            changes.append("пишу звук Zoom")
        }
        if gate.mic != old.mic {
            let mic = self.mic
            // эхоподавление во время звонка стартует до 7 секунд; не держим этим ни главный поток, ни дорожку Zoom
            if gate.mic { micQueue.async { mic?.start() } } else { micQueue.async { mic?.stop() } }
            micSince = gate.mic ? now : nil
            changes.append(gate.mic ? "пишу микрофон" : "Zoom закрыл микрофон, свой отпускаю")
        }
        return changes
    }

    func stop() -> (micOffset: Double, zoomOffset: Double) {
        micQueue.sync { mic?.stop() }
        zoom?.stop()
        let offsets = (micWriter?.close() ?? 0, zoomWriter?.close() ?? 0)
        (mic, zoom, micWriter, zoomWriter) = (nil, nil, nil, nil)
        (micSince, zoomSince) = (nil, nil)
        return offsets
    }
}
