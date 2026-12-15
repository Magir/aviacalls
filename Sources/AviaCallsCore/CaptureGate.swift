import Foundation

/// Когда открывать захват звука встречи. Если AviaCalls откроет микрофон AirPods и поставит tap на Zoom раньше,
/// чем Zoom запустит свой звук, coreaudiod не может запустить ввод Zoom: каждые 14 с попытка обрывается по таймауту,
/// главный поток Zoom ждёт, и окно висит на «Соединении», пока AviaCalls не отпустит звук (так было на каждой
/// встрече с AirPods, 15.12.2026). Когда первым звук запускает Zoom, наши микрофон и tap подключаются за миллисекунды.
/// Поэтому идём за Zoom: tap — как только у Zoom пошёл любой звук, микрофон — только пока у Zoom идёт ввод.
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

    /// Пишем микрофон.
    public private(set) var mic = false
    /// Пишем звук Zoom через tap.
    public private(set) var tap = false

    public init() {}

    /// Учитывает очередной опрос Zoom; true — что-то открылось или закрылось.
    public mutating func update(_ zoom: Zoom) -> Bool {
        let old = self
        // Zoom закрыл ввод (вышел из встречи, сменил микрофон) — отпускаем свой, чтобы на новый ввод он снова пришёл первым
        mic = zoom.input
        // tap не закрываем: звук Zoom затихает и при смене устройства, а пересозданный tap оставит в дорожке дыру
        tap = tap || zoom.input || zoom.output
        return self != old
    }
}
