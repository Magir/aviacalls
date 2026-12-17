/// Решает, о какой беде со звуком встречи предупредить. Захват открывается вслед за Zoom (CaptureGate), поэтому
/// сроки считаются от открытия захвата, а не от начала записи. Микрофон, закрытый вслед за Zoom, — не починка:
/// его беда держится, пока он снова не запишет, иначе конец встречи снимал тревогу ложным «Запись восстановилась».
public struct AudioAlarm: Equatable, Sendable {
    public static let openGrace = 15.0    // секунд после открытия захвата без единого звука — скорее всего, нет разрешения
    public static let stallAfter = 20.0   // секунд без звука в дорожке — запись встала (смена гарнитуры занимает до 12)
    public static let noSoundAfter = 30.0 // секунд подтверждённой встречи, за которые Zoom так и не запустил звук

    /// Дорожка на момент проверки.
    public struct Track: Equatable, Sendable {
        /// Сколько секунд захват открыт; nil — закрыт.
        public var open: Double?
        /// Звук в дорожке был хоть раз.
        public var alive: Bool
        /// Секунд без звука, считая от последнего открытия; nil — закрыт или звука ещё не было.
        public var idle: Double?
        /// Звук был после последнего открытия.
        public var writing: Bool

        public init(open: Double?, alive: Bool, idle: Double?, writing: Bool) {
            (self.open, self.alive, self.idle, self.writing) = (open, alive, idle, writing)
        }
    }

    private var micProblem: String?

    public init() {}

    /// meeting — сколько секунд идёт подтверждённая встреча; nil — ещё не подтверждена. Возвращает текст беды или nil.
    public mutating func check(zoom: Track, mic: Track, meeting: Double?) -> String? {
        var zoomProblem: String?
        if zoom.open == nil {
            // встреча идёт, а звука у Zoom нет: вошли без звука компьютера или звук Zoom не стартовал
            if let meeting, meeting > Self.noSoundAfter {
                zoomProblem = "Zoom не включил звук: встреча пишется без звука. Подключи в Zoom звук компьютера"
            }
        } else if let open = zoom.open, open > Self.openGrace, !zoom.alive {
            zoomProblem = "Нет звука Zoom: проверь разрешение «Запись системного звука» для AviaCalls"
        } else if let idle = zoom.idle, idle > Self.stallAfter {
            zoomProblem = "Звук Zoom перестал записываться"
        }
        // микрофон закрыт вслед за Zoom или только что открыт заново — прежняя беда держится
        if let open = mic.open {
            if open > Self.openGrace, !mic.alive {
                micProblem = "Микрофон не пишется: проверь разрешение на микрофон для AviaCalls"
            } else if let idle = mic.idle, idle > Self.stallAfter {
                micProblem = "Микрофон перестал записываться"
            } else if mic.writing {
                micProblem = nil
            }
        }
        return zoomProblem ?? micProblem
    }
}
