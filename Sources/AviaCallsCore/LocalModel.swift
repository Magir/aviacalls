/// Модель распознавания на Mac. Хранится в настройке `localModel`.
public enum LocalModel: String, CaseIterable, Sendable {
    case whisper, gigaam

    /// Нет ключа или в нём мусор — Whisper: старые установки ведут себя как раньше.
    public init(setting: String?) { self = setting.flatMap(Self.init(rawValue:)) ?? .whisper }
}
