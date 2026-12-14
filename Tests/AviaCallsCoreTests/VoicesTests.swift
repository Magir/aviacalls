import Foundation
import Testing
@testable import AviaCallsCore

private func ev(_ t: Double, _ e: TimelineEvent) -> TimedEvent { TimedEvent(t: t, event: e) }
private func seg(_ start: Double, _ end: Double, _ voice: Int) -> VoiceSegment { VoiceSegment(start: start, end: end, voice: voice) }
private func w(_ start: Double, _ text: String, len: Double = 0.4) -> Word { Word(start: start, end: start + len, text: text) }

@Suite struct VoiceClusteringTests {
    @Test func closeEmbeddingsMergeAcrossChunks() {
        // голос A в двух кусках, голос B в одном; номера по порядку первого появления
        let labels = VoiceClustering.merge([[1, 0.05, 0], [0, 1, 0], [0.98, 0, 0.1]], threshold: 0.3)
        #expect(labels == [0, 1, 0])
    }

    @Test func farEmbeddingsStayApart() {
        #expect(VoiceClustering.merge([[1, 0], [0, 1], [-1, 0]], threshold: 0.3) == [0, 1, 2])
    }

    @Test func cannotLinkKeepsChunkVoicesApart() {
        let labels = VoiceClustering.merge([[1, 0], [0.99, 0.1], [1, 0.02]], threshold: 0.3, cannotLink: [[0, 1]])
        #expect(labels[0] != labels[1])
        #expect(labels[2] == labels[0] || labels[2] == labels[1])
    }

    @Test func empty() { #expect(VoiceClustering.merge([], threshold: 0.5).isEmpty) }
}

@Suite struct VoiceNamingTests {
    /// Ann и Bob оба открыли микрофон в 0–100, но в 100–200 у Bob он закрыт, а голос 0 звучит и там:
    /// это не Bob. Голос 1 звучит только в 0–100 и в 200–300, когда закрыт у Ann: это Bob.
    private let timeline = [
        ev(0, .joined("Ann")), ev(0, .mic(name: "Ann", on: true)),
        ev(0, .joined("Bob")), ev(0, .mic(name: "Bob", on: true)),
        ev(100, .mic(name: "Bob", on: false)),
        ev(200, .mic(name: "Bob", on: true)), ev(200, .mic(name: "Ann", on: false)),
    ]

    @Test func negativeFactsPickTheSpeaker() {
        let names = VoiceNaming.names([seg(10, 40, 0), seg(120, 150, 0), seg(50, 80, 1), seg(220, 260, 1)],
                                      timeline: timeline, myName: "Ivan", end: 300)
        #expect(names[0]?.name == "Ann")
        #expect(names[0]?.reason == .mic)
        #expect(names[1]?.name == "Bob")
        #expect(names[0]?.shares["Bob"] == 0.5)
    }

    @Test func bothAlwaysOpenStaysUnnamed() {
        let names = VoiceNaming.names([seg(10, 40, 0)], timeline: timeline, myName: "Ivan", end: 300)
        #expect(names[0]?.name == nil)
    }

    @Test func shortVoiceIsNotNamed() {
        let names = VoiceNaming.names([seg(120, 121, 0)], timeline: timeline, myName: "Ivan", end: 300)
        #expect(names[0]?.name == nil)
    }

    @Test func meIsNeverACandidate() {
        let t = [ev(0, .mic(name: "Ivan", on: true)), ev(0, .mic(name: "Bob", on: true)), ev(50, .mic(name: "Bob", on: false))]
        let names = VoiceNaming.names([seg(10, 40, 0)], timeline: t, myName: "Ivan", end: 60)
        #expect(names[0]?.name == "Bob")
    }

    /// Dan не мьютится всю встречу: его открытый микрофон ничего не доказывает. Голос, который звучит, пока
    /// у Ann открыт, — Ann. Голос, который звучит, когда у всех, кроме Dan, закрыто, — Dan.
    @Test func backgroundMicYieldsButNamesItsOwnVoice() {
        let t = [ev(0, .mic(name: "Dan", on: true)), ev(0, .mic(name: "Ann", on: false)),
                 ev(300, .mic(name: "Ann", on: true)), ev(400, .mic(name: "Ann", on: false))]
        let names = VoiceNaming.names([seg(310, 390, 0), seg(500, 560, 1)], timeline: t, myName: "Ivan", end: 1200)
        #expect(names[0]?.name == "Ann")
        #expect(names[1]?.name == "Dan")
        #expect(names[1]?.reason == .background)
    }

    /// Голос Dan склеился с голосом Ann: звучит и когда у Ann открыто, и когда закрыто. Ann не кандидат (доля 0,6),
    /// но и Dan не ставим: так склейка выдала бы речь Ann за Dan.
    @Test func mergedVoiceIsNotGivenToBackground() {
        let t = [ev(0, .mic(name: "Dan", on: true)), ev(0, .mic(name: "Ann", on: false)),
                 ev(300, .mic(name: "Ann", on: true)), ev(400, .mic(name: "Ann", on: false))]
        let names = VoiceNaming.names([seg(310, 370, 0), seg(500, 540, 0)], timeline: t, myName: "Ivan", end: 1200)
        #expect(names[0]?.shares["Ann"] == 0.6)
        #expect(names[0]?.name == nil)
    }

    /// Тот же голос под подозрением склейки, но метка Zoom почти всё время на Dan: решает метка.
    /// Метка на ком-то третьем имени не даёт: он не подозреваемый. Метка на Ann тоже: голос 40 с звучал внутри её мьюта,
    /// и метка этот факт не перебивает (см. speechThroughMuteIsNotTheirs).
    @Test func zoomLabelResolvesSuspectedBackgroundMerge() {
        let t = [ev(0, .mic(name: "Dan", on: true)), ev(0, .mic(name: "Ann", on: false)), ev(0, .mic(name: "Cid", on: false)),
                 ev(300, .mic(name: "Ann", on: true)), ev(400, .mic(name: "Ann", on: false))]
        let segments = [seg(310, 370, 0), seg(500, 540, 0)]
        for (label, expected) in [("Dan", "Dan"), ("Ann", nil), ("Cid", nil)] as [(String, String?)] {
            let names = VoiceNaming.names(segments, timeline: t + [ev(301, .speaker(label))], myName: "Ivan", end: 1200)
            #expect(names[0]?.name == expected)
            #expect(names[0]?.reason == (expected == nil ? nil : .label))
        }
    }

    @Test func unknownMicStateIsNotEvidence() {
        // у Eve состояние известно лишь на трети речи голоса: она не кандидат, хотя там микрофон открыт
        let t = [ev(0, .mic(name: "Eve", on: nil)), ev(0, .mic(name: "Bob", on: false)), ev(20, .mic(name: "Eve", on: true))]
        let names = VoiceNaming.names([seg(0, 30, 0)], timeline: t, myName: "Ivan", end: 30)
        #expect(names[0]?.shares["Eve"] == nil)
        #expect(names[0]?.name == nil)
    }

    @Test func absenceCountsAgainst() {
        // Bob пришёл к 100-й секунде: голос, звучавший до этого, не его
        let t = [ev(0, .mic(name: "Ann", on: true)), ev(100, .joined("Bob")), ev(100, .mic(name: "Bob", on: true))]
        let names = VoiceNaming.names([seg(10, 50, 0), seg(110, 150, 0)], timeline: t, myName: "Ivan", end: 200)
        #expect(names[0]?.name == "Ann")
    }

    /// Yury почти не мьютится (66% встречи, до фонового не дотягивает), и голос звучит при его открытом микрофоне в 96%
    /// речи. Но весь его единственный мьют 600–640 этот голос говорит: это не Yury, а склейка с кем-то ещё.
    @Test func speechThroughMuteIsNotTheirs() {
        let t = [ev(0, .mic(name: "Yury", on: true)), ev(600, .mic(name: "Yury", on: false)),
                 ev(640, .mic(name: "Yury", on: true)), ev(700, .mic(name: "Yury", on: nil))]
        let names = VoiceNaming.names([seg(0, 590, 0), seg(605, 630, 0)], timeline: t, myName: "Ivan", end: 1000)
        #expect(names[0]!.shares["Yury"]! >= VoiceNaming.minShare)
        #expect(names[0]?.muted["Yury"] == 25)
        #expect(names[0]?.name == nil)
    }

    /// Речь, задевшая мьют на секунду-полторы с краю, — запаздывание опроса и границ диаризации, а не чужой голос.
    @Test func muteEdgesAreForgiven() {
        let t = [ev(0, .mic(name: "Ann", on: true)), ev(100, .mic(name: "Ann", on: false)),
                 ev(200, .mic(name: "Ann", on: true)), ev(300, .mic(name: "Ann", on: false))]
        let names = VoiceNaming.names([seg(10, 101.5, 0), seg(198.5, 301.5, 0)], timeline: t, myName: "Ivan", end: 400)
        #expect(names[0]?.muted["Ann"] == nil)
        #expect(names[0]?.name == "Ann")
    }

    @Test func zoomLabelBreaksTie() {
        var t = timeline
        t.append(ev(11, .speaker("Bob")))
        t.append(ev(41, .speaker(nil)))
        let names = VoiceNaming.names([seg(10, 40, 0)], timeline: t, myName: "Ivan", end: 300)
        #expect(names[0]?.name == "Bob")
        #expect(names[0]?.reason == .label)
    }

    @Test func zoomLabelCannotOverrideMics() {
        // метка на Bob, но в 120–150 у Bob микрофон закрыт: кандидат по микрофонам один, Ann
        var t = timeline
        t.append(ev(0, .speaker("Bob")))
        let names = VoiceNaming.names([seg(10, 40, 0), seg(120, 150, 0)], timeline: t, myName: "Ivan", end: 300)
        #expect(names[0]?.name == "Ann")
    }

    @Test func spansCarryNames() {
        let names = VoiceNaming.names([seg(50, 80, 1), seg(10, 40, 0), seg(120, 150, 0)], timeline: timeline, myName: "Ivan", end: 300)
        let spans = VoiceNaming.spans([seg(50, 80, 1), seg(10, 40, 0), seg(120, 150, 0)], names: names)
        #expect(spans.map(\.start) == [10, 50, 120])
        #expect(spans.map(\.name) == ["Ann", nil, "Ann"])
    }
}

@Suite struct AttributorVoiceTests {
    private func run(_ zoom: [Word], _ timeline: [TimedEvent], _ voices: [VoiceSpan]) -> [String] {
        Attributor.attribute(mic: [], zoom: zoom, timeline: timeline, myName: "Ivan", voices: voices).map(\.speaker)
    }

    @Test func voiceResolvesSeveralOpenMics() {
        let t = [ev(0, .mic(name: "Ann", on: true)), ev(0, .mic(name: "Bob", on: true))]
        #expect(run([w(5, "да")], t, []) == ["Ann / Bob"])
        #expect(run([w(5, "да")], t, [VoiceSpan(start: 4.8, end: 6, name: "Bob")]) == ["Bob"])
    }

    @Test func singleDeliberateMicStaysMain() {
        let t = [ev(0, .mic(name: "Ann", on: true)), ev(0, .mic(name: "Bob", on: nil))]
        #expect(run([w(5, "да")], t, [VoiceSpan(start: 4.8, end: 6, name: "Bob")]) == ["Ann"])
    }

    @Test func voiceBeatsLoneBackgroundMic() {
        // Dan не мьютится всю встречу; Eve на второй странице плиток, её микрофон не виден
        let t = [ev(0, .mic(name: "Dan", on: true)), ev(0, .mic(name: "Eve", on: nil))]
        let zoom = [w(5, "раз"), w(700, "два")]
        #expect(run(zoom, t, []) == ["Dan", "Dan"])
        #expect(run(zoom, t, [VoiceSpan(start: 4.8, end: 6, name: "Eve"), VoiceSpan(start: 699, end: 701, name: "Eve")]) == ["Eve", "Eve"])
    }

    @Test func voiceIgnoredWhenTheirMicIsOff() {
        let t = [ev(0, .mic(name: "Ann", on: true)), ev(0, .mic(name: "Bob", on: true)), ev(0, .mic(name: "Cid", on: false))]
        #expect(run([w(5, "да")], t, [VoiceSpan(start: 4.8, end: 6, name: "Cid")]) == ["Ann / Bob"])
    }

    @Test func voiceFillsUnknown() {
        let t = [ev(0, .mic(name: "Ann", on: nil)), ev(0, .mic(name: "Bob", on: nil))]
        #expect(run([w(5, "да")], t, []) == ["Ann? / Bob?"])
        #expect(run([w(5, "да")], t, [VoiceSpan(start: 4.8, end: 6, name: "Ann")]) == ["Ann"])
    }

    @Test func zoomLabelStillFirst() {
        let t = [ev(0, .mic(name: "Ann", on: true)), ev(0, .mic(name: "Bob", on: true)), ev(0, .speaker("Ann"))]
        #expect(run([w(5, "да")], t, [VoiceSpan(start: 4.8, end: 6, name: "Bob")]) == ["Ann"])
    }

    @Test func unnamedVoiceDoesNotBorrowNeighbour() {
        let t = [ev(0, .mic(name: "Ann", on: true)), ev(0, .mic(name: "Bob", on: true))]
        let voices = [VoiceSpan(start: 3, end: 4.9, name: "Bob"), VoiceSpan(start: 4.9, end: 6, name: nil)]
        #expect(run([w(5, "да")], t, voices) == ["Ann / Bob"])
    }

    @Test func nearbyVoiceCoversWordAtEdge() {
        let t = [ev(0, .mic(name: "Ann", on: true)), ev(0, .mic(name: "Bob", on: true))]
        #expect(run([w(5, "да")], t, [VoiceSpan(start: 5.6, end: 7, name: "Bob")]) == ["Bob"])
        #expect(run([w(5, "да")], t, [VoiceSpan(start: 6.5, end: 7, name: "Bob")]) == ["Ann / Bob"])
    }
}

@Suite struct VoiceFailureTests {
    private let at = Date(timeIntervalSince1970: 1_790_000_000)

    @Test func sameCodeAndModelsDoNotRetry() {
        let f = VoiceFailure(app: "0.12.0", at: at, reason: "код 1")
        #expect(!f.allowsRetry(app: "0.12.0", modelsInstalledAt: at.addingTimeInterval(-60)))
    }

    @Test func newAppVersionRetries() {
        #expect(VoiceFailure(app: "0.12.0", at: at, reason: "").allowsRetry(app: "0.12.1", modelsInstalledAt: nil))
    }

    @Test func newDiarizationFormatRetries() {
        #expect(VoiceFailure(version: VoiceDiarization.currentVersion - 1, app: "1", at: at, reason: "").allowsRetry(app: "1", modelsInstalledAt: nil))
    }

    @Test func reinstalledModelsRetry() {
        #expect(VoiceFailure(app: "1", at: at, reason: "").allowsRetry(app: "1", modelsInstalledAt: at.addingTimeInterval(60)))
    }

    /// Самосборка всегда «0.0.0-dev»: пересборка должна давать повтор, иначе одна неудача залипает навсегда.
    @Test func rebuildWithSameVersionRetries() {
        let before = VoiceFailure.build(version: "0.0.0-dev", executableModified: at)
        let after = VoiceFailure.build(version: "0.0.0-dev", executableModified: at.addingTimeInterval(3600))
        #expect(before != after)
        let f = VoiceFailure(app: before, at: at, reason: "")
        #expect(!f.allowsRetry(app: before, modelsInstalledAt: nil))
        #expect(f.allowsRetry(app: after, modelsInstalledAt: nil))
        #expect(VoiceFailure.build(version: nil, executableModified: nil) == "dev ?")
    }

    @Test func storedNextToMeeting() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("aviacalls-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = MeetingStore(existing: dir)
        #expect(store.loadVoiceFailure() == nil)
        let f = VoiceFailure(app: "1", at: at, reason: "таймаут")
        try store.save(voiceFailure: f)
        #expect(store.loadVoiceFailure() == f)
        store.removeVoiceFailure()
        #expect(store.loadVoiceFailure() == nil)
    }
}
