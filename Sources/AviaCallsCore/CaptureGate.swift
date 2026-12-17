import Foundation

/// Когда открывать захват звука встречи. Если AviaCalls откроет микрофон AirPods и поставит tap на Zoom раньше,
/// чем Zoom запустит свой звук, coreaudiod не может запустить ввод Zoom: каждые 14 с попытка обрывается по таймауту,
/// главный поток Zoom ждёт, и окно висит на «Соединении», пока AviaCalls не отпустит звук (так было на каждой
/// встрече с AirPods, 15.12.2026). Когда первым звук запускает Zoom, наши микрофон и tap подключаются за миллисекунды.
/// Поэтому идём за Zoom, каждый захват за своим направлением: tap — когда у Zoom идёт вывод, микрофон — пока у Zoom
/// идёт ввод. Микрофон это или tap, по логам не различить. Tap, поставленный до вывода Zoom, всю минуту ждал
/// «writers» (процессы Zoom со звуком), пока ввод Zoom застрял на подключении обработчиков. Поставленный при уже
/// идущем выводе, он стартует сразу.
public struct CaptureGate: Equatable, Sendable {
    /// Что Zoom делает со звуком: свойства его аудиопроцессов в CoreAudio.
    public struct Zoom: Equatable, Sendable {
        public var input: Bool
        public var output: Bool
        public init(input: Bool, output: Bool) {
            self.input = input
            self.output = output
        }
    }

    /// Сколько секунд держим микрофон, когда Zoom закрыл свой ввод. При переходе между сессионными залами Zoom закрывает
    /// его на 1,5–2,8 с, а наш микрофон перезапускается до 7 с, и первые слова в новом зале терялись. Удержание Zoom
    /// не мешало: 11 переходов 17.12.2026, из них 4 на AirPods (macOS 27.2). Если где-то помешает,
    /// Zoom застрянет не дольше этого срока: потом микрофон отпускаем.
    public static let micHold = 5.0

    /// Пишем микрофон.
    public private(set) var mic = false
    /// Пишем звук Zoom через tap.
    public private(set) var tap = false
    /// Когда увидели, что Zoom закрыл ввод, а свой микрофон ещё держим.
    private var inputLost: Date?

    public init() {}

    /// Учитывает очередной опрос Zoom; true — что-то открылось или закрылось.
    public mutating func update(_ zoom: Zoom, at now: Date) -> Bool {
        let old = (mic, tap)
        if zoom.input {
            (mic, inputLost) = (true, nil)
        } else if mic {
            // Zoom закрыл ввод и не вернул (отключил звук компьютера) — отпускаем свой, чтобы на новый ввод он снова пришёл первым
            let lost = inputLost ?? now
            inputLost = lost
            if now.timeIntervalSince(lost) >= Self.micHold { (mic, inputLost) = (false, nil) }
        }
        // tap не закрываем: звук Zoom затихает и при смене устройства, а пересозданный tap оставит в дорожке дыру
        tap = tap || zoom.output
        return (mic, tap) != old
    }
}
