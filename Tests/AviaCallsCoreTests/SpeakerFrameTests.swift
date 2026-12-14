import Foundation
import Testing
@testable import AviaCallsCore

/// Синтетическая полоса миниатюр: плитки 170×96 с «видео» из шума, между ними фон темы.
/// Реальных кадров встреч в репозитории нет, рисуем сами.
private struct Strip {
    static let tile = (w: 170, h: 96)
    static let gap = 6
    static let top = 10
    static func tileRect(_ i: Int) -> CGRect { CGRect(x: 10 + i * (tile.w + gap), y: top, width: tile.w, height: tile.h) }

    var image: PixelImage
    var seed: UInt32 = 7

    init(tiles: Int = 6, background: (UInt8, UInt8, UInt8) = (24, 24, 26)) {
        image = PixelImage(width: 10 + tiles * (Self.tile.w + Self.gap) + 10, height: Self.tile.h + 2 * Self.top, fill: background)
        for i in 0..<tiles { video(Self.tileRect(i)) }
    }

    mutating func random() -> UInt8 { seed = seed &* 1_103_515_245 &+ 12345; return UInt8(truncatingIfNeeded: seed >> 16) }

    /// Лицо на фоне комнаты: тёплые и серые тона, без насыщенной зелени.
    mutating func video(_ r: CGRect) {
        for y in Int(r.minY)..<Int(r.maxY) {
            for x in Int(r.minX)..<Int(r.maxX) {
                let n = random() / 4
                image[x, y] = (120 + n, 100 + n, 90 + n)
            }
        }
    }

    mutating func fill(_ r: CGRect, _ c: (UInt8, UInt8, UInt8)) {
        for y in Int(r.minY)..<Int(r.maxY) { for x in Int(r.minX)..<Int(r.maxX) { image[x, y] = c } }
    }

    /// Рамка толщиной `width` по краю прямоугольника, со скруглёнными углами радиуса `radius`.
    mutating func frame(_ r: CGRect, _ c: (UInt8, UInt8, UInt8) = (63, 222, 89), width: Int = 2, radius: Int = 8,
                        gapsEvery: Int? = nil, sides: Set<Character> = ["t", "b", "l", "r"]) {
        let (x0, y0, x1, y1) = (Int(r.minX), Int(r.minY), Int(r.maxX) - 1, Int(r.maxY) - 1)
        func put(_ x: Int, _ y: Int, _ i: Int) { if gapsEvery.map({ i % $0 != 0 }) ?? true { image[x, y] = c } }
        for t in 0..<width {
            if sides.contains("t") { for x in (x0 + radius)...(x1 - radius) { put(x, y0 + t, x) } }
            if sides.contains("b") { for x in (x0 + radius)...(x1 - radius) { put(x, y1 - t, x) } }
            if sides.contains("l") { for y in (y0 + radius)...(y1 - radius) { put(x0 + t, y, y) } }
            if sides.contains("r") { for y in (y0 + radius)...(y1 - radius) { put(x1 - t, y, y) } }
        }
    }
}

private func near(_ a: CGRect, _ b: CGRect, _ tol: CGFloat = 4) -> Bool {
    abs(a.minX - b.minX) <= tol && abs(a.minY - b.minY) <= tol && abs(a.maxX - b.maxX) <= tol && abs(a.maxY - b.maxY) <= tol
}

@Suite struct SpeakerFrameTests {
    @Test func colorRuleTakesZoomGreenAndOldYellow() {
        let rule = SpeakerFrame.color
        #expect(rule.matches(63, 218, 84))     // рамка на кадре Zoom 7.2
        #expect(rule.matches(79, 230, 97))
        #expect(rule.matches(250, 210, 40))    // жёлтая рамка старых версий
        #expect(!rule.matches(200, 150, 120))  // кожа
        #expect(!rule.matches(60, 110, 50))    // тусклая зелень на видео
        #expect(!rule.matches(240, 240, 240))  // светлая тема
        #expect(!rule.matches(30, 30, 32))     // тёмная тема
        #expect(!rule.matches(40, 90, 230))    // синие кнопки Zoom
    }

    @Test func findsFrameAroundSpeakerOnDarkTheme() {
        var s = Strip()
        s.frame(Strip.tileRect(3))
        let found = SpeakerFrame.find(in: s.image)
        #expect(found.count == 1)
        #expect(found.first.map { near($0.rect, Strip.tileRect(3)) } == true)
    }

    @Test func findsFrameOnLightTheme() {
        var s = Strip(background: (236, 236, 238))
        s.frame(Strip.tileRect(0))
        let found = SpeakerFrame.find(in: s.image)
        #expect(found.count == 1)
        #expect(found.first.map { near($0.rect, Strip.tileRect(0)) } == true)
    }

    @Test func findsYellowFrameAndThickFrame() {
        var s = Strip()
        s.frame(Strip.tileRect(1), (250, 210, 40), width: 4)
        #expect(SpeakerFrame.find(in: s.image).map { near($0.rect, Strip.tileRect(1)) } == [true])
    }

    @Test func survivesBrokenLine() {
        // JPEG и сглаживание рвут линию; рамка на настоящем кадре не сплошная
        var s = Strip()
        s.frame(Strip.tileRect(2), gapsEvery: 15)
        #expect(SpeakerFrame.find(in: s.image).map { near($0.rect, Strip.tileRect(2)) } == [true])
    }

    @Test func noFrameNoResult() {
        #expect(SpeakerFrame.find(in: Strip().image).isEmpty)
    }

    @Test func ignoresGreenThatIsNotAFrame() {
        var s = Strip()
        s.fill(CGRect(x: 200, y: 20, width: 300, height: 30), (70, 220, 90))        // залитая плашка («Вы показываете экран»)
        s.fill(CGRect(x: 10, y: 60, width: 900, height: 2), (70, 220, 90))          // линия на слайде
        s.frame(Strip.tileRect(4), sides: ["t", "l"])                               // уголок, а не рамка
        s.fill(CGRect(x: 20, y: 20, width: 14, height: 14), (70, 220, 90))          // значок
        #expect(SpeakerFrame.find(in: s.image).isEmpty)
    }

    @Test func greenBackgroundInsideVideoDoesNotHideFrame() {
        // фон-растение у самого края плитки сливается с рамкой
        var s = Strip()
        var green: UInt32 = 3
        let r = Strip.tileRect(1)
        for y in Int(r.minY)..<Int(r.maxY) {
            for x in Int(r.minX)..<Int(r.minX + 70) {
                green = green &* 1_103_515_245 &+ 12345
                if green >> 30 != 0 { s.image[x, y] = (60, 200 + UInt8(truncatingIfNeeded: green >> 27), 80) }
            }
        }
        s.frame(r)
        let found = SpeakerFrame.find(in: s.image)
        #expect(found.first.map { near($0.rect, r) } == true)
    }

    @Test func findsEveryFrame() {
        // две рамки (наложение речи или своя плитка) — обе найдены, лучшая первой
        var s = Strip()
        s.frame(Strip.tileRect(0))
        s.frame(Strip.tileRect(5), gapsEvery: 6)
        let found = SpeakerFrame.find(in: s.image)
        #expect(found.count == 2)
        #expect(found.contains { near($0.rect, Strip.tileRect(0)) })
        #expect(found.contains { near($0.rect, Strip.tileRect(5)) })
    }

    @Test func verticalStripOfFloatingWindow() {
        // пока показывает сам владелец, миниатюры стоят столбиком в плавающем окне
        var img = PixelImage(width: 270, height: 640, fill: (24, 24, 26))
        var s = Strip(tiles: 0)
        s.image = img
        let rects = (0..<4).map { CGRect(x: 8, y: 8 + $0 * 156, width: 252, height: 148) }
        rects.forEach { s.video($0) }
        s.frame(rects[2], width: 3, radius: 12)
        img = s.image
        #expect(SpeakerFrame.find(in: img).map { near($0.rect, rects[2]) } == [true])
    }
}

@Suite struct SpeakerMatchTests {
    let tiles = [
        SpeakerTile(name: "Ann Lee", frame: CGRect(x: 300, y: 130, width: 170, height: 96)),
        SpeakerTile(name: "Bob Ray", frame: CGRect(x: 476, y: 130, width: 170, height: 96)),
        // на второй странице полосы: AX отдаёт плитку, но её не видно
        SpeakerTile(name: "Eve Moss", frame: CGRect(x: -2000, y: 130, width: 170, height: 96)),
    ]

    @Test func pixelsToPointsWithRetina() {
        // кадр снят с области 600×120 точек при двойном масштабе — 1200 пикселей
        let p = SpeakerMatch.points(CGRect(x: 360, y: 20, width: 344, height: 196), source: CGRect(x: 290, y: 120, width: 600, height: 120), imageWidth: 1200)
        #expect(p == CGRect(x: 470, y: 130, width: 172, height: 98))
    }

    @Test func frameMatchesTileByPosition() {
        #expect(SpeakerMatch.tile(for: CGRect(x: 474, y: 128, width: 174, height: 100), in: tiles) == "Bob Ray")
        #expect(SpeakerMatch.tile(for: CGRect(x: 302, y: 132, width: 166, height: 92), in: tiles) == "Ann Lee")
    }

    @Test func frameBetweenTilesOrElsewhereMatchesNothing() {
        #expect(SpeakerMatch.tile(for: CGRect(x: 390, y: 130, width: 170, height: 96), in: tiles) == nil)
        #expect(SpeakerMatch.tile(for: CGRect(x: 300, y: 400, width: 170, height: 96), in: tiles) == nil)
        // окно сдвинулось, координаты устарели: большая рамка вокруг двух плиток — не плитка
        #expect(SpeakerMatch.tile(for: CGRect(x: 300, y: 130, width: 346, height: 96), in: tiles) == nil)
    }

    @Test func namesakesAreNotGuessed() {
        let twins = [SpeakerTile(name: "Ann Lee", frame: CGRect(x: 0, y: 0, width: 100, height: 60)),
                     SpeakerTile(name: "Ann Lee", frame: CGRect(x: 0, y: 0, width: 100, height: 60))]
        #expect(SpeakerMatch.tile(for: CGRect(x: 0, y: 0, width: 100, height: 60), in: twins) == "Ann Lee")
        let overlap = [SpeakerTile(name: "Ann Lee", frame: CGRect(x: 0, y: 0, width: 100, height: 60)),
                       SpeakerTile(name: "Bob Ray", frame: CGRect(x: 0, y: 0, width: 100, height: 60))]
        #expect(SpeakerMatch.tile(for: CGRect(x: 0, y: 0, width: 100, height: 60), in: overlap) == nil)
    }

    @Test func stripCoversTilesWithMargin() {
        #expect(SpeakerMatch.strip(Array(tiles.prefix(2)), margin: 10) == CGRect(x: 290, y: 120, width: 366, height: 116))
        #expect(SpeakerMatch.strip([]) == nil)
        // плитка со второй страницы за краем окна область не растягивает
        #expect(SpeakerMatch.strip(tiles, within: CGRect(x: 0, y: 0, width: 1440, height: 900), margin: 10)
                == CGRect(x: 290, y: 120, width: 366, height: 116))
    }
}

@Suite struct NameMatchTests {
    let names = ["Ann Lee", "Ivan Sobolev", "Ivar Soboleff", "Мария Петрова", "COBA"]

    @Test func exactAndNoisyLines() {
        #expect(NameMatch.best(["Ann Lee"], among: names) == "Ann Lee")
        #expect(NameMatch.best(["& Ann Lee"], among: names) == "Ann Lee")          // значок микрофона
        #expect(NameMatch.best(["Мария Петрова", "12"], among: names) == "Мария Петрова")
        #expect(NameMatch.best(["Мapия Пeтpoвa"], among: names) == "Мария Петрова") // латиница вперемешку
    }

    @Test func cyrillicLookalikesOfLatinName() {
        // Vision с русским языком читает латинский ник кириллицей
        #expect(NameMatch.best(["СОВА"], among: names) == "COBA")
    }

    @Test func truncatedName() {
        #expect(NameMatch.best(["Мария Петр..."], among: names) == "Мария Петрова")
        #expect(NameMatch.best(["Мария Пет…"], among: names) == "Мария Петрова")
    }

    @Test func typoStillMatches() {
        #expect(NameMatch.best(["Ivan Sobolew"], among: names) == "Ivan Sobolev")
        #expect(NameMatch.best(["lvan Sobolev"], among: names) == "Ivan Sobolev")   // I и l
    }

    @Test func garbageAndAmbiguityGiveNothing() {
        #expect(NameMatch.best(["Screen"], among: names) == nil)
        #expect(NameMatch.best([], among: names) == nil)
        #expect(NameMatch.best(["Iva Sobole"], among: names) == nil)   // одинаково похоже на двоих
    }
}

@Suite struct SpeakerFrameTrackerTests {
    @Test func singleBlipIsIgnored() {
        var t = SpeakerFrameTracker()
        #expect(t.observe(.speaker("Ann"), at: 1) == nil)
        #expect(t.observe(.nobody, at: 1.5) == nil)
        #expect(t.observe(.nobody, at: 2) == nil)
        #expect(t.current == nil)
    }

    @Test func confirmedChangeIsDatedByFirstSighting() {
        var t = SpeakerFrameTracker()
        #expect(t.observe(.speaker("Ann"), at: 1) == nil)
        #expect(t.observe(.speaker("Ann"), at: 1.5) == TimedEvent(t: 1, event: .speaker("Ann")))
        #expect(t.observe(.speaker("Ann"), at: 2) == nil)
        #expect(t.observe(.speaker("Bob"), at: 2.5) == nil)
        #expect(t.observe(.speaker("Bob"), at: 3) == TimedEvent(t: 2.5, event: .speaker("Bob")))
        #expect(t.observe(.nobody, at: 3.5) == nil)
        #expect(t.observe(.nobody, at: 4) == TimedEvent(t: 3.5, event: .speaker(nil)))
    }

    @Test func flickerBetweenTwoDoesNotChange() {
        var t = SpeakerFrameTracker()
        _ = t.observe(.speaker("Ann"), at: 0); _ = t.observe(.speaker("Ann"), at: 0.5)
        for (i, n) in ["Bob", "Ann", "Bob", "Ann"].enumerated() { #expect(t.observe(.speaker(n), at: 1 + Double(i) * 0.5) == nil) }
        #expect(t.current == "Ann")
    }

    @Test func shortGapKeepsSpeakerLongGapDropsIt() {
        var t = SpeakerFrameTracker()
        _ = t.observe(.speaker("Ann"), at: 0); _ = t.observe(.speaker("Ann"), at: 0.5)
        #expect(t.observe(.unknown, at: 2) == nil)
        #expect(t.observe(.unknown, at: 4) == nil)
        #expect(t.observe(.unknown, at: 5.5) == TimedEvent(t: 0.5, event: .speaker(nil)))
        #expect(t.current == nil)
        #expect(t.observe(.unknown, at: 20) == nil)
    }

    @Test func farApartSightingsDoNotConfirm() {
        // первый вызов Vision идёт ~40 с: два кадра через разрыв — не серия, разрыв не приписывается говорящему
        var t = SpeakerFrameTracker()
        #expect(t.observe(.speaker("Ann"), at: 1) == nil)
        #expect(t.observe(.speaker("Ann"), at: 43) == nil)
        #expect(t.observe(.speaker("Ann"), at: 43.5) == TimedEvent(t: 43, event: .speaker("Ann")))
    }

    @Test func unknownBreaksTheSeries() {
        var t = SpeakerFrameTracker()
        #expect(t.observe(.speaker("Ann"), at: 1) == nil)
        #expect(t.observe(.unknown, at: 1.5) == nil)
        #expect(t.observe(.speaker("Ann"), at: 2) == nil)
        #expect(t.observe(.speaker("Ann"), at: 2.5) == TimedEvent(t: 2, event: .speaker("Ann")))
    }

    // Разбор кадра длится дольше такта 0,5 с: между кадрами идут такты waiting, результат приходит через 0,5–1 с.
    @Test func slowFramesStillConfirmFirstSpeaker() {
        var t = SpeakerFrameTracker()
        #expect(t.waiting(at: 0.5) == nil)
        #expect(t.observe(.speaker("Bob"), at: 0) == nil)
        #expect(t.waiting(at: 1.5) == nil)
        #expect(t.observe(.speaker("Bob"), at: 1) == TimedEvent(t: 0, event: .speaker("Bob")))
    }

    @Test func slowFramesSwitchConfirmedSpeaker() {
        var t = SpeakerFrameTracker()
        _ = t.observe(.speaker("Ann"), at: 8.5); _ = t.observe(.speaker("Ann"), at: 9)
        #expect(t.observe(.speaker("Bob"), at: 10) == nil)
        #expect(t.waiting(at: 10.5) == nil)
        #expect(t.waiting(at: 11) == nil)
        #expect(t.observe(.speaker("Bob"), at: 11) == TimedEvent(t: 10, event: .speaker("Bob")))
        #expect(t.current == "Bob")
    }

    @Test func slowFramesDropVanishedFrame() {
        var t = SpeakerFrameTracker()
        _ = t.observe(.speaker("Ann"), at: 8.5); _ = t.observe(.speaker("Ann"), at: 9)
        #expect(t.observe(.nobody, at: 10) == nil)
        #expect(t.waiting(at: 10.5) == nil)
        #expect(t.observe(.nobody, at: 11) == TimedEvent(t: 10, event: .speaker(nil)))
    }

    @Test func longHangStillDropsSpeaker() {
        var t = SpeakerFrameTracker()
        _ = t.observe(.speaker("Ann"), at: 0); _ = t.observe(.speaker("Ann"), at: 0.5)
        for i in 1...9 { #expect(t.waiting(at: 0.5 + Double(i) * 0.5) == nil) }
        #expect(t.waiting(at: 5.5) == TimedEvent(t: 0.5, event: .speaker(nil)))
        #expect(t.current == nil)
    }

    @Test func otherNameThatNeverConfirmsDoesNotKeepOldSpeaker() {
        // кадры Bob приходят реже maxGap и в серию не складываются — Ann от этого не держится бессрочно
        var t = SpeakerFrameTracker()
        _ = t.observe(.speaker("Ann"), at: 0); _ = t.observe(.speaker("Ann"), at: 0.5)
        #expect(t.observe(.speaker("Bob"), at: 2) == nil)
        #expect(t.observe(.speaker("Bob"), at: 4) == nil)
        #expect(t.observe(.speaker("Bob"), at: 6) == TimedEvent(t: 0.5, event: .speaker(nil)))
        #expect(t.current == nil)
    }

    @Test func stopDropsSpeaker() {
        var t = SpeakerFrameTracker()
        #expect(t.stop(at: 1) == nil)
        _ = t.observe(.speaker("Ann"), at: 2); _ = t.observe(.speaker("Ann"), at: 2.5)
        #expect(t.stop(at: 3) == TimedEvent(t: 3, event: .speaker(nil)))
        #expect(t.current == nil)
    }
}

@Suite struct SpeakerReadCacheTests {
    let place = CGRect(x: 300, y: 130, width: 170, height: 96)

    @Test func holdsConfirmedSpeakerOnTheSamePlace() {
        var c = SpeakerReadCache()
        c.remember("Ann", at: place, time: 10)
        #expect(c.name(at: place.offsetBy(dx: 2, dy: -1), time: 12, confirmed: "Ann") == "Ann")
    }

    @Test func neverConfirmsSomeoneNew() {
        // повтор из кэша не может быть вторым кадром серии: пока Ann не подтверждена, кэш молчит
        var c = SpeakerReadCache()
        c.remember("Ann", at: place, time: 10)
        #expect(c.name(at: place, time: 10.5, confirmed: nil) == nil)
        #expect(c.name(at: place, time: 10.5, confirmed: "Bob") == nil)
    }

    @Test func expiresMovesAndForgets() {
        var c = SpeakerReadCache()
        c.remember("Ann", at: place, time: 10)
        #expect(c.name(at: place, time: 13, confirmed: "Ann") == nil)                          // устарело
        #expect(c.name(at: place.offsetBy(dx: 176, dy: 0), time: 11, confirmed: "Ann") == nil) // рамка на другой плитке
        c.remember(nil, at: place, time: 11)
        #expect(c.name(at: place, time: 11.5, confirmed: "Ann") == nil)                        // не опознали — забыли
    }
}
