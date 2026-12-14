import Foundation

/// Картинка в памяти: RGBA, байт на канал, строки сверху вниз. В таком виде кадр полосы миниатюр попадает в поиск рамки,
/// и такие же картинки тесты рисуют сами.
public struct PixelImage: Sendable {
    public let width: Int
    public let height: Int
    public var rgba: [UInt8]

    public init(width: Int, height: Int, rgba: [UInt8]) {
        precondition(rgba.count == width * height * 4)
        self.width = width; self.height = height; self.rgba = rgba
    }

    public init(width: Int, height: Int, fill: (r: UInt8, g: UInt8, b: UInt8)) {
        self.width = width; self.height = height
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for i in stride(from: 0, to: bytes.count, by: 4) { bytes[i] = fill.r; bytes[i + 1] = fill.g; bytes[i + 2] = fill.b }
        rgba = bytes
    }

    public subscript(x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8) {
        get { let i = (y * width + x) * 4; return (rgba[i], rgba[i + 1], rgba[i + 2]) }
        set { let i = (y * width + x) * 4; rgba[i] = newValue.r; rgba[i + 1] = newValue.g; rgba[i + 2] = newValue.b }
    }
}

/// Рамка, которую Zoom рисует вокруг плитки говорящего. AX в режиме «Докладчик» с демонстрацией метку `active speaker`
/// не отдаёт, а рамку видно на кадре окна: на записи с 24 кадрами демонстрации она нашлась на 21.
public enum SpeakerFrame {
    /// Цвет рамки, единственное место, где он задан. Сейчас Zoom рисует её ярко-зелёной (на кадрах 60–80, 218–230, 84–97,
    /// оттенок около 130°), в старых версиях она бывала жёлтой — поэтому диапазон оттенков от жёлтого до зелёного.
    /// Насыщенность и яркость отсекают зелень на видео: листья и фон тусклее рамки. Тема Zoom цвет рамки не меняет,
    /// фон под ней здесь не участвует.
    public struct ColorRule: Sendable {
        public var hue: ClosedRange<Double>   // градусы
        public var minSaturation: Double      // 0…1
        public var minValue: Double           // 0…1

        public func matches(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> Bool {
            let maxC = max(r, g, b), minC = min(r, g, b)
            let v = Double(maxC) / 255
            guard v >= minValue, maxC > minC else { return false }
            let delta = Double(maxC - minC)
            guard delta / Double(maxC) >= minSaturation else { return false }
            let (rd, gd, bd) = (Double(r), Double(g), Double(b))
            var h: Double
            if maxC == r { h = 60 * ((gd - bd) / delta) } else if maxC == g { h = 60 * ((bd - rd) / delta + 2) } else { h = 60 * ((rd - gd) / delta + 4) }
            if h < 0 { h += 360 }
            return hue.contains(h)
        }
    }

    public static var color = ColorRule(hue: 40...165, minSaturation: 0.45, minValue: 0.55)
    /// Короче этого (в пикселях кадра) сторона рамки не бывает: миниатюра в полосе — от сотни точек в ширину.
    public static var minSide = 40
    /// Рамка тонкая (2–3 точки). Толще — это залитая плашка, а не рамка.
    public static var maxThickness = 8
    /// Отношение высоты плитки к ширине: видео 16:9, у плавающего окна плитки бывают почти квадратными.
    public static var aspect: ClosedRange<Double> = 0.3...1.3
    /// Внутри рамки цвета рамки меньше этой доли: там видео, а не заливка.
    public static var maxFill = 0.5

    public struct Found: Equatable, Sendable {
        public var rect: CGRect     // в пикселях кадра, начало — левый верхний угол
        public var score: Double    // 0…1, какая доля периметра закрашена цветом рамки
    }

    /// Рамки на кадре, лучшие первыми. Ищем прямые горизонтальные отрезки цвета рамки и собираем из них прямоугольники:
    /// верх и низ одной длины, а столбцы у их концов закрашены почти на всю высоту. Пятна зелени внутри видео так не складываются.
    public static func find(in image: PixelImage) -> [Found] {
        let w = image.width, h = image.height
        guard w >= minSide, h >= minSide / 2 else { return [] }
        var mask = [Bool](repeating: false, count: w * h)
        image.rgba.withUnsafeBufferPointer { p in
            for i in 0..<(w * h) { mask[i] = color.matches(p[i * 4], p[i * 4 + 1], p[i * 4 + 2]) }
        }
        let rows = edges(mask, w, h)
        /// Доля строк y0…y1, где в столбце x есть цвет рамки (с допуском в пиксель по вертикали на разрывы).
        func column(_ x: Int, _ y0: Int, _ y1: Int) -> Double {
            guard x >= 0, x < w else { return 0 }
            var on = 0
            for y in y0...y1 where mask[y * w + x] || (y > 0 && mask[(y - 1) * w + x]) || (y + 1 < h && mask[(y + 1) * w + x]) { on += 1 }
            return Double(on) / Double(y1 - y0 + 1)
        }

        var found: [Found] = []
        for (ai, top) in rows.enumerated() {
            for bottom in rows[(ai + 1)...] where bottom.across.lowerBound > top.across.upperBound {
                let width = Double(top.along.count + bottom.along.count) / 2
                let tol = max(6, Int(width * 0.08))
                guard abs(top.along.lowerBound - bottom.along.lowerBound) <= tol,
                      abs(top.along.upperBound - bottom.along.upperBound) <= tol else { continue }
                let y0 = top.across.lowerBound, y1 = bottom.across.upperBound
                let height = Double(y1 - y0 + 1)
                guard height >= Double(minSide), aspect.contains(height / width) else { continue }
                // скруглённые углы: горизонтальные отрезки короче рамки, боковые стороны стоят чуть снаружи от их концов
                let x0 = min(top.along.lowerBound, bottom.along.lowerBound), x1 = max(top.along.upperBound, bottom.along.upperBound)
                func side(_ range: ClosedRange<Int>) -> (x: Int, cover: Double) {
                    range.map { ($0, column($0, y0, y1)) }.max { $0.1 != $1.1 ? $0.1 < $1.1 : abs($0.0 - range.lowerBound) > abs($1.0 - range.lowerBound) }!
                }
                let left = side((x0 - tol)...(x0 + tol)), right = side((x1 - tol)...(x1 + tol))
                guard left.cover >= 0.6, right.cover >= 0.6 else { continue }
                let rx0 = min(x0, left.x), rx1 = max(x1, right.x)
                let rect = CGRect(x: rx0, y: y0, width: rx1 - rx0 + 1, height: y1 - y0 + 1)
                // рамка пустая внутри; прямоугольник, нарезанный из сплошного зелёного пятна, — нет
                let inset = CGFloat(min(maxThickness + 2, Int(rect.height) / 4))
                guard fill(mask, w, rect.insetBy(dx: inset, dy: inset)) < maxFill else { continue }
                let hc = Double(top.along.count + bottom.along.count) / (2 * rect.width)
                found.append(Found(rect: rect, score: (hc + (left.cover + right.cover) / 2) / 2))
            }
        }
        // одна рамка даёт несколько похожих прямоугольников: оставляем лучший
        var out: [Found] = []
        for f in found.sorted(by: { $0.score != $1.score ? $0.score > $1.score : $0.rect.width > $1.rect.width }) {
            if !out.contains(where: { overlap($0.rect, f.rect) > 0.5 }) { out.append(f) }
        }
        return out
    }

    /// Доля пикселей цвета рамки внутри прямоугольника.
    static func fill(_ mask: [Bool], _ w: Int, _ r: CGRect) -> Double {
        guard r.width >= 1, r.height >= 1 else { return 0 }
        var on = 0
        for y in Int(r.minY)..<Int(r.maxY) { for x in Int(r.minX)..<Int(r.maxX) where mask[y * w + x] { on += 1 } }
        return Double(on) / Double(Int(r.width) * Int(r.height))
    }

    /// Пересечение к меньшей из площадей.
    static func overlap(_ a: CGRect, _ b: CGRect) -> Double {
        let i = a.intersection(b)
        guard !i.isNull else { return 0 }
        return Double(i.width * i.height) / Double(min(a.width * a.height, b.width * b.height))
    }

    /// Горизонтальный отрезок цвета рамки толщиной в несколько строк. `along` — столбцы, `across` — строки.
    struct Edge { var along: ClosedRange<Int>; var across: ClosedRange<Int> }

    static func edges(_ mask: [Bool], _ w: Int, _ h: Int) -> [Edge] {
        var open: [Edge] = []
        var done: [Edge] = []
        for y in 0..<h {
            var runs: [ClosedRange<Int>] = []
            var start: Int?
            var last = 0
            for x in 0..<w {
                if mask[y * w + x] {
                    if start == nil { start = x }
                    last = x
                } else if let s = start, x - last > 2 {   // JPEG и сглаживание рвут линию на пиксель-два
                    if last - s + 1 >= minSide { runs.append(s...last) }
                    start = nil
                }
            }
            if let s = start, last - s + 1 >= minSide { runs.append(s...last) }

            var next: [Edge] = []
            for run in runs {
                // продолжение отрезка — строка почти той же длины на том же месте; зелень на видео рядом с рамкой
                // даёт строки другой длины и к рамке не прилипает
                if let j = open.firstIndex(where: { e in
                    let o = min(e.along.upperBound, run.upperBound) - max(e.along.lowerBound, run.lowerBound) + 1
                    return Double(o) >= Double(max(e.along.count, run.count)) * 0.8
                }) {
                    var e = open.remove(at: j)
                    e.along = min(e.along.lowerBound, run.lowerBound)...max(e.along.upperBound, run.upperBound)
                    e.across = e.across.lowerBound...y
                    next.append(e)
                } else {
                    next.append(Edge(along: run, across: y...y))
                }
            }
            done += open   // в этой строке не продолжились
            open = next
        }
        done += open
        return done.filter { $0.across.count <= maxThickness }
    }
}
