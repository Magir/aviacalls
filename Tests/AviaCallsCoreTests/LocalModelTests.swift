import Testing
@testable import AviaCallsCore

struct LocalModelTests {
    /// Кто обновился и уже скачал Whisper, остаётся на нём: ключа в настройках нет, а модель на диске.
    /// Новым пользователям — GigaAM.
    @Test func defaultDependsOnInstalledWhisper() {
        #expect(LocalModel(setting: nil, whisperInstalled: true) == .whisper)
        #expect(LocalModel(setting: nil, whisperInstalled: false) == .gigaam)
        #expect(LocalModel(setting: "что-то", whisperInstalled: false) == .gigaam)
    }

    @Test func explicitChoiceWins() {
        #expect(LocalModel(setting: "whisper", whisperInstalled: false) == .whisper)
        #expect(LocalModel(setting: "gigaam", whisperInstalled: true) == .gigaam)
    }
}
