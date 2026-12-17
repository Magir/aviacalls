import Foundation
import Testing
@testable import AviaCallsCore

@Suite struct CaptureGateTests {
    private static let silent = CaptureGate.Zoom(input: false, output: false)
    private static let speaking = CaptureGate.Zoom(input: true, output: true)
    private static func at(_ t: Double) -> Date { Date(timeIntervalSince1970: t) }

    /// Окно встречи уже есть, а звук Zoom ещё не запущен («Соединение…»): ничего не открываем.
    @Test func waitsWhileZoomHasNoAudio() {
        var gate = CaptureGate()
        let changed = gate.update(Self.silent, at: Self.at(0))
        #expect(!changed)
        #expect(!gate.mic && !gate.tap)
    }

    @Test func opensBothWhenZoomStartsInputAndOutput() {
        var gate = CaptureGate()
        let opened = gate.update(Self.speaking, at: Self.at(0))
        #expect(opened)
        #expect(gate.mic && gate.tap)
        let again = gate.update(Self.speaking, at: Self.at(0))
        #expect(!again)
    }

    /// Зашли без звука компьютера или слушателем вебинара: звук Zoom пишем, микрофон не трогаем.
    @Test func outputAloneOpensOnlyTap() {
        var gate = CaptureGate()
        let changed = gate.update(.init(input: false, output: true), at: Self.at(0))
        #expect(changed)
        #expect(gate.tap && !gate.mic)
    }

    /// Zoom открыл ввод, а вывод ещё нет: tap не ставим, иначе он будет ждать процессов Zoom со звуком.
    @Test func inputAloneOpensOnlyMic() {
        var gate = CaptureGate()
        let changed = gate.update(.init(input: true, output: false), at: Self.at(0))
        #expect(changed)
        #expect(gate.mic && !gate.tap)
    }

    /// Переход между сессионными залами: Zoom закрывает ввод на 1,5–2,8 с (встреча 17.12.2026). Микрофон не трогаем:
    /// перезапуск занимает до 7 секунд, и первые слова в новом зале пропали бы.
    @Test func micSurvivesBreakoutRoomSwitch() {
        var gate = CaptureGate()
        _ = gate.update(Self.speaking, at: Self.at(0))
        for (from, to) in [(10.0, 11.5), (20.0, 22.8)] {
            for t in stride(from: from, to: to, by: 0.3) {
                let changed = gate.update(Self.silent, at: Self.at(t))
                #expect(!changed)
            }
            let back = gate.update(Self.speaking, at: Self.at(to))
            #expect(!back)
        }
        #expect(gate.mic && gate.tap)
    }

    /// Zoom не открыл ввод за время ожидания: микрофон отпускаем и снова открываем вслед за Zoom; tap держим всю встречу.
    @Test func micFollowsZoomInputTapStays() {
        var gate = CaptureGate()
        _ = gate.update(Self.speaking, at: Self.at(0))
        let held = gate.update(Self.silent, at: Self.at(10))
        #expect(!held && gate.mic)
        let closed = gate.update(Self.silent, at: Self.at(10 + CaptureGate.micHold))
        #expect(closed)
        #expect(!gate.mic && gate.tap)
        let reopened = gate.update(.init(input: true, output: false), at: Self.at(30))
        #expect(reopened)
        #expect(gate.mic && gate.tap)
    }

    /// Опрос задержался (Zoom не отвечал): ждём с момента, когда увидели закрытый ввод, а не с прошлого опроса.
    @Test func slowPollDoesNotShortenHold() {
        var gate = CaptureGate()
        _ = gate.update(Self.speaking, at: Self.at(0))
        let changed = gate.update(Self.silent, at: Self.at(60))
        #expect(!changed && gate.mic)
    }
}
