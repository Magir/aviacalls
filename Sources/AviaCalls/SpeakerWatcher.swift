import AppKit
import AviaCallsCore
import ScreenCaptureKit
import Vision

/// Говорящий по зелёной рамке Zoom. В режиме «Докладчик» и при демонстрации экрана Zoom не кладёт метку
/// `active speaker` в Accessibility, но рисует рамку вокруг миниатюры говорящего. Пока идёт показ или включён этот вид,
/// дважды в секунду снимаем только полосу миниатюр (небольшой кадр), ищем рамку и узнаём, чья плитка внутри:
/// по координатам плиток из AX, а если они не сошлись — читаем имя под рамкой (Vision) и сверяем со списком участников.
/// Рамка вокруг самого владельца ничего не даёт: его речь есть в дорожке микрофона.
@MainActor
final class SpeakerWatcher {
    static let interval = 0.5
    /// Ширина кадра полосы в пикселях, не больше. Масштаб Retina берём, пока влезает: имя под рамкой читается лучше.
    static let maxWidth = 1600.0
    /// Без координат плиток снимаем верх окна встречи: в «Докладчике» полоса миниатюр там.
    static let topBand = 0.25
    /// Список окон и экранов берём не чаще: SCShareableContent — межпроцессный запрос, а окна меняются редко.
    static let contentCache = 2.0

    struct Context {
        var active = false              // показ экрана или вид «Докладчик»
        var tiles: [SpeakerTile] = []   // плитки с координатами из последнего снимка AX
        var windowFrame: CGRect?        // окно, с которого сняты плитки
        var names: [String] = []        // участники встречи
        var myName: String?
    }

    var context = Context()
    /// Сглаженная смена говорящего: время события уже в секундах записи.
    var onChange: (TimedEvent) -> Void = { _ in }

    private var timer: Timer?
    private var start = Date()
    private var busy = false
    private var tracker = SpeakerFrameTracker()
    private var reads = SpeakerReadCache()
    private var content: (value: SCShareableContent, at: Date)?
    private var loggedMissingWindow = false
    /// Растёт на каждом begin/end: кадр, снятый в прошлом сеансе (захват и Vision идут с await), в новую запись не попадает.
    private var session = 0

    func begin(start: Date) {
        session += 1
        self.start = start
        tracker = SpeakerFrameTracker()
        reads = SpeakerReadCache()
        content = nil
        loggedMissingWindow = false
        timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.tick() }
        }
    }

    func end() {
        session += 1
        timer?.invalidate()
        timer = nil
        context = Context()
        if let e = tracker.stop(at: Date().timeIntervalSince(start)) { onChange(e) }
    }

    private func tick() async {
        let t = Date().timeIntervalSince(start)
        guard context.active else {
            if let e = tracker.stop(at: t) { onChange(e) }
            return
        }
        // прошлый кадр ещё снимается или разбирается (первый вызов Vision идёт ~40 с): кадр не готов, серия не рвётся,
        // а без подтверждений метка через несколько секунд снимается
        if busy {
            if let e = tracker.waiting(at: t) { onChange(e) }
            return
        }
        // пропало разрешение на запись экрана: кадра не будет, метка не держится до конца показа
        guard ScreenGrabber.allowed else {
            if let e = tracker.observe(.unknown, at: t) { onChange(e) }
            return
        }
        busy = true
        defer { busy = false }
        let s = session
        let sight = await look(session: s, at: t)
        guard s == session else { return }
        if let e = tracker.observe(sight, at: t) { onChange(e) }
    }

    /// Один кадр полосы → кого видно в рамке.
    /// Номер сеанса проверяется после каждого await: кадр, начатый до конца записи, в следующую не попадает
    /// и не запускает в ней Vision.
    private func look(session s: Int, at t: Double) async -> SpeakerFrameTracker.Sight {
        guard let shot = await capture(session: s) else { return .unknown }
        guard s == session else { return .unknown }
        let ctx = context
        let (cache, confirmed) = (reads, tracker.current)
        let result = await Task.detached(priority: .utility) {
            Self.analyze(shot.image, source: shot.source, tiles: ctx.tiles, names: ctx.names, myName: ctx.myName,
                         cache: cache, confirmed: confirmed, at: t)
        }.value
        guard s == session else { return .unknown }
        if let read = result.read { reads.remember(read.name, at: read.key, time: t) }
        return result.sight
    }

    private struct Shot { let image: CGImage; let source: CGRect }   // source — снятая область в точках экрана

    private func capture(session s: Int) async -> Shot? {
        guard let content = await shareableContent(session: s), s == session else { return nil }
        let zoom = content.windows.filter { $0.owningApplication?.bundleIdentifier == ZoomReader.bundleID }
        let strip = SpeakerMatch.strip(context.tiles, within: context.windowFrame)
        let filter: SCContentFilter
        let source: CGRect      // в точках экрана
        let rect: CGRect        // та же область в координатах содержимого фильтра
        if zoom.contains(where: { $0.title?.hasPrefix("zoom share") == true }) {
            // показываю я: окна встречи нет, миниатюры в плавающем окне поверх всего
            if let strip, let display = content.displays.first(where: { $0.frame.intersects(strip) }) {
                filter = SCContentFilter(display: display, excludingWindows: [])
                source = strip.intersection(display.frame)
                rect = source.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
            } else if let window = zoom.first(where: { $0.title?.hasPrefix("zoom floating video") == true }) {
                filter = SCContentFilter(desktopIndependentWindow: window)
                source = window.frame
                rect = CGRect(origin: .zero, size: window.frame.size)
            } else {
                if !loggedMissingWindow {
                    loggedMissingWindow = true
                    RecorderController.log.notice("рамка говорящего: нет плиток и плавающего окна; окна Zoom: \(zoom.map { $0.title ?? "-" }.joined(separator: ", "), privacy: .public)")
                }
                return nil
            }
        } else if let window = ScreenGrabber.meetingWindow(zoom) {
            filter = SCContentFilter(desktopIndependentWindow: window)
            let size = filter.contentRect.size
            // окно снимается целиком, где бы оно ни стояло; плитки из AX переводим в его координаты
            if let strip, let origin = context.windowFrame?.origin,
               case let local = strip.offsetBy(dx: -origin.x, dy: -origin.y).intersection(CGRect(origin: .zero, size: size)), !local.isNull {
                rect = local
                source = local.offsetBy(dx: origin.x, dy: origin.y)
            } else {
                rect = CGRect(x: 0, y: 0, width: size.width, height: (size.height * Self.topBand).rounded())
                source = rect.offsetBy(dx: window.frame.minX, dy: window.frame.minY)
            }
        } else {
            return nil
        }
        guard rect.width >= 40, rect.height >= 30 else { return nil }
        let config = SCStreamConfiguration()
        let scale = min(CGFloat(filter.pointPixelScale), Self.maxWidth / rect.width)
        config.sourceRect = rect
        config.width = Int(rect.width * scale)
        config.height = Int(rect.height * scale)
        config.showsCursor = false
        let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        guard s == session else { return nil }
        guard let image else {
            self.content = nil   // окно могло закрыться: в следующий раз спросим заново
            return nil
        }
        return Shot(image: image, source: source)
    }

    private func shareableContent(session s: Int) async -> SCShareableContent? {
        if let content, Date().timeIntervalSince(content.at) < Self.contentCache { return content.value }
        guard let fresh = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true), s == session else { return nil }
        content = (fresh, Date())
        return fresh
    }

    struct Analysis {
        var sight: SpeakerFrameTracker.Sight
        var frames: [CGRect] = []                       // найденные рамки, в точках
        var lines: [String] = []                        // что прочиталось под рамкой
        var read: (key: CGRect, name: String?)?         // свежее чтение — для кэша
    }

    /// Кадр → кого видно в рамке. `source` — снятая область в точках, в тех же координатах, что плитки.
    nonisolated static func analyze(_ image: CGImage, source: CGRect, tiles: [SpeakerTile], names: [String], myName: String?,
                                    cache: SpeakerReadCache = SpeakerReadCache(), confirmed: String? = nil, at t: Double = 0) -> Analysis {
        guard let pixels = pixels(image) else { return Analysis(sight: .unknown) }
        let found = SpeakerFrame.find(in: pixels)
        var out = Analysis(sight: .nobody)
        guard !found.isEmpty else { return out }
        var who: [String?] = []
        for f in found.prefix(3) {
            let pts = SpeakerMatch.points(f.rect, source: source, imageWidth: image.width)
            out.frames.append(pts)
            if let name = SpeakerMatch.tile(for: pts, in: tiles) { who.append(name); continue }
            let key = pts.integral
            if let name = cache.name(at: key, time: t, confirmed: confirmed) { who.append(name); continue }
            let lines = readName(image, under: f.rect)
            out.lines += lines
            let name = NameMatch.best(lines, among: names + (myName.map { [$0] } ?? []))
            out.read = (key, name)
            who.append(name)
        }
        // Рамка владельца не мешает: его речь в своей дорожке. Любая неопознанная рамка или две разные чужие — не знаем,
        // кто говорит: неопознанная могла быть настоящей рамкой говорящего.
        let others = Set(who.compactMap { $0 }.filter { $0 != myName })
        if who.contains(where: { $0 == nil }) || others.count > 1 { out.sight = .unknown }
        else if let name = others.first { out.sight = .speaker(name) }
        else { out.sight = .nobody }   // рамка только вокруг владельца
        return out
    }

    /// Имя в левом нижнем углу плитки: нижняя треть внутри рамки.
    nonisolated static func readName(_ image: CGImage, under frame: CGRect) -> [String] {
        let inset = max(2, frame.width * 0.015)
        let crop = CGRect(x: frame.minX + inset, y: frame.minY + frame.height * 0.65,
                          width: frame.width - 2 * inset, height: frame.height * 0.35 - inset).integral
        guard let part = image.cropping(to: crop) else { return [] }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["ru-RU", "en-US"]
        request.usesLanguageCorrection = false   // имена, а не слова
        try? VNImageRequestHandler(cgImage: part).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
    }

    nonisolated static func pixels(_ image: CGImage) -> PixelImage? {
        let w = image.width, h = image.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let ok = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? PixelImage(width: w, height: h, rgba: bytes) : nil
    }
}
