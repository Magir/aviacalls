/// Модель распознавания на Mac. Хранится в настройке `localModel`.
public enum LocalModel: String, CaseIterable, Sendable {
    case whisper, gigaam

    /// Нет ключа или в нём мусор: Whisper, если он уже скачан — кто обновился со старой версии, остаётся на нём;
    /// иначе GigaAM — на четырёх встречах ноября–декабря 2026 точность та же, а работает в 2,5–3 раза быстрее.
    public init(setting: String?, whisperInstalled: Bool) {
        self = setting.flatMap(Self.init(rawValue:)) ?? (whisperInstalled ? .whisper : .gigaam)
    }
}
