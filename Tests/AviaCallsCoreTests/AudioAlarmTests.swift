import Testing
@testable import AviaCallsCore

@Suite struct AudioAlarmTests {
    private static let closed = AudioAlarm.Track(open: nil, alive: false, idle: nil, writing: false)
    private static let healthy = AudioAlarm.Track(open: 60, alive: true, idle: 0.1, writing: true)

    /// Окно встречи есть, Zoom ещё не запустил звук: захват закрыт, и это не сбой.
    @Test func quietWhileZoomHasNotStartedSound() {
        var alarm = AudioAlarm()
        let unconfirmed = alarm.check(zoom: Self.closed, mic: Self.closed, meeting: nil)
        let early = alarm.check(zoom: Self.closed, mic: Self.closed, meeting: 10)
        #expect(unconfirmed == nil)
        #expect(early == nil)
    }

    /// Встреча подтверждена полминуты, а Zoom так и не включил звук — предупреждаем, а не молчим всю встречу.
    @Test func warnsWhenConfirmedMeetingHasNoZoomSound() {
        var alarm = AudioAlarm()
        let issue = alarm.check(zoom: Self.closed, mic: Self.closed, meeting: 31)
        #expect(issue?.hasPrefix("Zoom не включил звук") == true)
    }

    /// Tap открыт, а звука за 15 секунд не пришло ни разу — похоже на разрешение.
    @Test func openTapWithoutSoundIsPermission() {
        var alarm = AudioAlarm()
        let zoom = AudioAlarm.Track(open: 16, alive: false, idle: nil, writing: false)
        let issue = alarm.check(zoom: zoom, mic: Self.healthy, meeting: 20)
        #expect(issue?.hasPrefix("Нет звука Zoom") == true)
    }

    /// Микрофон встал, потом Zoom закрыл ввод (конец встречи): тревога не снимается. Снимается только тогда,
    /// когда микрофон, открытый заново, действительно записал звук.
    @Test func micClosedByZoomIsNotRecovery() {
        var alarm = AudioAlarm()
        let stalled = AudioAlarm.Track(open: 60, alive: true, idle: 21, writing: true)
        let raised = alarm.check(zoom: Self.healthy, mic: stalled, meeting: 60)
        #expect(raised == "Микрофон перестал записываться")

        let afterClose = alarm.check(zoom: Self.healthy, mic: Self.closed, meeting: 70)
        #expect(afterClose == raised)

        let reopened = AudioAlarm.Track(open: 0.3, alive: true, idle: 0.3, writing: false)
        let beforeSound = alarm.check(zoom: Self.healthy, mic: reopened, meeting: 71)
        #expect(beforeSound == raised)

        let afterSound = alarm.check(zoom: Self.healthy, mic: Self.healthy, meeting: 72)
        #expect(afterSound == nil)
    }

    /// Обе дорожки пишут — тихо.
    @Test func quietWhenBothTracksWrite() {
        var alarm = AudioAlarm()
        let issue = alarm.check(zoom: Self.healthy, mic: Self.healthy, meeting: 100)
        #expect(issue == nil)
    }
}
