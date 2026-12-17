import Testing
@testable import AviaCallsCore

@Suite struct CaptureGateTests {
    private static let silent = CaptureGate.Zoom(input: false, output: false)
    private static let speaking = CaptureGate.Zoom(input: true, output: true)

    /// Окно встречи уже есть, а звук Zoom ещё не запущен («Соединение…»): ничего не открываем.
    @Test func waitsWhileZoomHasNoAudio() {
        var gate = CaptureGate()
        let changed = gate.update(Self.silent)
        #expect(!changed)
        #expect(!gate.mic && !gate.tap)
    }

    @Test func opensBothWhenZoomStartsInputAndOutput() {
        var gate = CaptureGate()
        let opened = gate.update(Self.speaking)
        #expect(opened)
        #expect(gate.mic && gate.tap)
        let again = gate.update(Self.speaking)
        #expect(!again)
    }

    /// Зашли без звука компьютера или слушателем вебинара: звук Zoom пишем, микрофон не трогаем.
    @Test func outputAloneOpensOnlyTap() {
        var gate = CaptureGate()
        let changed = gate.update(.init(input: false, output: true))
        #expect(changed)
        #expect(gate.tap && !gate.mic)
    }

    /// Zoom открыл ввод, а вывод ещё нет: tap не ставим, иначе он будет ждать процессов Zoom со звуком.
    @Test func inputAloneOpensOnlyMic() {
        var gate = CaptureGate()
        let changed = gate.update(.init(input: true, output: false))
        #expect(changed)
        #expect(gate.mic && !gate.tap)
    }

    /// Ввод Zoom закрылся: микрофон отпускаем и снова открываем вслед за Zoom; tap держим всю встречу.
    @Test func micFollowsZoomInputTapStays() {
        var gate = CaptureGate()
        _ = gate.update(Self.speaking)
        let closed = gate.update(Self.silent)
        #expect(closed)
        #expect(!gate.mic && gate.tap)
        let reopened = gate.update(.init(input: true, output: false))
        #expect(reopened)
        #expect(gate.mic && gate.tap)
    }
}
