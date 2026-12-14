import Foundation

/// Плитка участника с координатами из Accessibility, в точках экрана (начало — левый верхний угол главного экрана).
public struct SpeakerTile: Equatable, Sendable {
    public var name: String
    public var frame: CGRect
    public init(name: String, frame: CGRect) { self.name = name; self.frame = frame }
}

/// Кто в рамке: по координатам плиток из AX, а если они не сошлись — по имени, прочитанному под рамкой.
public enum SpeakerMatch {
    /// Прямоугольник из пикселей кадра в точки экрана. Кадр снят с области `source` (точки) и имеет ширину `imageWidth` пикселей:
    /// масштаб Retina и уменьшение кадра учитываются одним отношением.
    public static func points(_ r: CGRect, source: CGRect, imageWidth: Int) -> CGRect {
        let k = source.width / CGFloat(max(1, imageWidth))
        return CGRect(x: source.minX + r.minX * k, y: source.minY + r.minY * k, width: r.width * k, height: r.height * k)
    }

    /// Плитка, вокруг которой нарисована рамка: центр рамки внутри плитки и площади близки. Рамка у Zoom
    /// бывает чуть снаружи или чуть внутри плитки, поэтому точного совпадения не ждём.
    public static func tile(for frame: CGRect, in tiles: [SpeakerTile]) -> String? {
        let center = CGPoint(x: frame.midX, y: frame.midY)
        let hits = tiles.filter { t in
            guard t.frame.width > 0, t.frame.height > 0, t.frame.insetBy(dx: -2, dy: -2).contains(center) else { return false }
            let i = t.frame.intersection(frame)
            guard !i.isNull else { return false }
            let union = t.frame.width * t.frame.height + frame.width * frame.height - i.width * i.height
            return i.width * i.height / union >= 0.6
        }
        // тёзок не различить, как и в ZoomTreeParser
        return Set(hits.map(\.name)).count == 1 ? hits[0].name : nil
    }

    /// Область, которую стоит снимать: видимые плитки с запасом. Плитки с другой страницы полосы AX отдаёт с координатами
    /// за краем окна — их не берём, иначе кадр растянется на всё окно. nil — видимых плиток с координатами нет.
    public static func strip(_ tiles: [SpeakerTile], within bounds: CGRect? = nil, margin: CGFloat = 12) -> CGRect? {
        let rects = tiles.map(\.frame).filter { r in
            r.width > 0 && r.height > 0 && bounds.map { b in b.intersection(r).width * b.intersection(r).height >= r.width * r.height * 0.5 } ?? true
        }
        guard let first = rects.first else { return nil }
        return rects.dropFirst().reduce(first) { $0.union($1) }.insetBy(dx: -margin, dy: -margin)
    }
}

/// Нечёткое сравнение прочитанного под рамкой текста с именами участников. Vision путает похожие буквы двух алфавитов
/// (латинский ник читается кириллицей: «COBA» — «СОВА»), а длинные имена Zoom обрезает многоточием.
public enum NameMatch {
    public static var minSimilarity = 0.75

    /// Лучшее имя из `names` для строк `lines`, если оно заметно лучше второго.
    public static func best(_ lines: [String], among names: [String]) -> String? {
        let folded = lines.map(fold).filter { !$0.isEmpty }
        let scored = Set(names).map { name -> (String, Double) in
            let n = fold(name)
            return (name, folded.map { score($0, n) }.max() ?? 0)
        }.sorted { $0.1 > $1.1 }
        guard let top = scored.first, top.1 >= minSimilarity else { return nil }
        if scored.count > 1, top.1 - scored[1].1 < 0.1 { return nil }
        return top.0
    }

    static func score(_ text: String, _ name: String) -> Double {
        guard !name.isEmpty else { return 0 }
        if text == name || text.contains(name) { return 1 }
        // обрезанное имя: «ivan sobol…» — начало имени
        if text.count >= 5, name.hasPrefix(text) { return 0.9 }
        let sim = similarity(text, name)
        // в строку попало что-то ещё (значок микрофона, соседняя подпись): сравниваем и по словам
        let words = text.split(separator: " ").map(String.init)
        let n = name.split(separator: " ").count
        var best = sim
        if words.count > n {
            for i in 0...(words.count - n) { best = max(best, similarity(words[i..<(i + n)].joined(separator: " "), name)) }
        }
        return best
    }

    /// Нижний регистр, без диакритики и знаков; кириллица, похожая на латиницу, — латиницей; I, l и 1 — одна буква.
    static func fold(_ s: String) -> String {
        let map: [Character: String] = [
            "а": "a", "в": "b", "с": "c", "е": "e", "к": "k", "м": "m", "н": "h", "о": "o", "р": "p", "т": "t",
            "у": "y", "х": "x", "ы": "bl", "ь": "b", "з": "3", "ё": "e", "i": "l", "1": "l", "|": "l",
        ]
        var out = ""
        for ch in s.lowercased().folding(options: [.diacriticInsensitive], locale: nil) {
            if let m = map[ch] { out += m } else if ch.isLetter || ch.isNumber { out.append(ch) } else { out += " " }
        }
        return out.split(separator: " ").joined(separator: " ")
    }

    /// 1 − расстояние Левенштейна к длине большей строки.
    static func similarity(_ a: String, _ b: String) -> Double {
        let x = Array(a), y = Array(b)
        guard !x.isEmpty, !y.isEmpty else { return x.isEmpty && y.isEmpty ? 1 : 0 }
        var prev = Array(0...y.count)
        for i in 1...x.count {
            var cur = [i] + [Int](repeating: 0, count: y.count)
            for j in 1...y.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
            }
            prev = cur
        }
        return 1 - Double(prev[y.count]) / Double(max(x.count, y.count))
    }
}

/// Сглаживает кадры с рамкой в события `.speaker`: рамка, мелькнувшая на одном кадре, события не даёт.
/// Событие ставится на время первого кадра серии — так задержка не растёт от подтверждения.
///
/// Три разных «нет данных»: `waiting` — кадр ещё не готов (прошлый разбирается дольше такта), серию не рвёт;
/// `.unknown` — кадр не снялся или рамка не опознана, серию рвёт; кадр с другим именем — тоже не подтверждение
/// текущего. Текущий говорящий держится, пока его подтверждают кадры, и снимается через `unknownFor` без них.
public struct SpeakerFrameTracker {
    public enum Sight: Equatable, Sendable {
        case speaker(String)   // рамка вокруг этого участника
        case nobody            // полоса видна, рамки нет (или рамка вокруг владельца: его речь даёт свой микрофон)
        case unknown           // кадра нет или он не разобрался
    }

    /// Столько кадров подряд должен показывать одно и то же, чтобы сменить говорящего.
    public static var confirm = 2
    /// Подтверждают друг друга только соседние кадры: между ними не больше этого. Иначе серия начинается заново —
    /// кадры с разрывом в полминуты (первый вызов Vision, зависший захват) не приписывают разрыв говорящему.
    public static var maxGap = 1.5
    /// Ни один кадр не показывал текущего говорящего дольше этого — больше его не знаем.
    public static var unknownFor = 5.0

    public private(set) var current: String?
    private var candidate: String??
    private var since = 0.0
    private var lastCandidate = 0.0
    private var count = 0
    private var confirmedAt: Double?   // последний кадр, который показал текущего говорящего

    public init() {}

    public mutating func observe(_ sight: Sight, at t: Double) -> TimedEvent? {
        let value: String?
        switch sight {
        case .unknown:
            candidate = nil   // серия прервалась
            return age(at: t)
        case .nobody: value = nil
        case .speaker(let n): value = n
        }
        if value == current {
            candidate = nil
            confirmedAt = t
            return nil
        }
        if candidate == .some(value), t - lastCandidate <= Self.maxGap {
            count += 1
        } else {
            candidate = .some(value); since = t; count = 1
        }
        lastCandidate = t
        guard count >= Self.confirm else { return age(at: t) }
        current = value
        confirmedAt = t
        candidate = nil
        return TimedEvent(t: since, event: .speaker(value))
    }

    /// Такт без кадра: прошлый ещё снимается или разбирается. Серию не рвёт — от устаревшей серии защищает maxGap.
    public mutating func waiting(at t: Double) -> TimedEvent? { age(at: t) }

    /// Кадры больше не снимаем (показ кончился): метку снимаем сразу.
    public mutating func stop(at t: Double) -> TimedEvent? {
        defer { self = SpeakerFrameTracker() }
        return current == nil ? nil : TimedEvent(t: t, event: .speaker(nil))
    }

    private mutating func age(at t: Double) -> TimedEvent? {
        guard current != nil, let seen = confirmedAt, t - seen >= Self.unknownFor else { return nil }
        current = nil
        confirmedAt = nil
        return TimedEvent(t: seen, event: .speaker(nil))
    }
}

/// Имя, прочитанное под рамкой, на несколько секунд: OCR дороже поиска рамки. Кэш только держит уже подтверждённого
/// говорящего, сменить говорящего может лишь свежее чтение: за эти секунды плитки могли переставиться, и повтор
/// из кэша засчитался бы вторым кадром серии.
public struct SpeakerReadCache: Sendable {
    public static var lifetime = 3.0
    /// Рамка на том же месте, с точностью до стольких точек.
    public static var tolerance: CGFloat = 4

    private struct Entry: Sendable { var key: CGRect; var name: String; var at: Double }
    private var entry: Entry?

    public init() {}

    /// Что прочиталось под рамкой `key`; nil (не опознали) кэш очищает.
    public mutating func remember(_ name: String?, at key: CGRect, time t: Double) {
        entry = name.map { Entry(key: key, name: $0, at: t) }
    }

    /// Имя для рамки на месте `key`, если оно и есть подтверждённый говорящий `confirmed`.
    public func name(at key: CGRect, time t: Double, confirmed: String?) -> String? {
        guard let e = entry, let confirmed, e.name == confirmed, t - e.at < Self.lifetime,
              abs(e.key.minX - key.minX) <= Self.tolerance, abs(e.key.minY - key.minY) <= Self.tolerance,
              abs(e.key.width - key.width) <= Self.tolerance, abs(e.key.height - key.height) <= Self.tolerance else { return nil }
        return e.name
    }
}
