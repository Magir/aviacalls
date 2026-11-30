import Testing
@testable import AviaCallsCore

struct LocalModelTests {
    /// Кто обновился со старой версии, остаётся на Whisper: ключа в настройках нет.
    @Test func defaultsToWhisper() {
        #expect(LocalModel(setting: nil) == .whisper)
        #expect(LocalModel(setting: "что-то") == .whisper)
        #expect(LocalModel(setting: "gigaam") == .gigaam)
    }
}
