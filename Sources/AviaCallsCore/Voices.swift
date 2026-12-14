import Foundation

/// Отрезок речи одного голоса в дорожке Zoom. Время — шкала встречи, как у слов в segments.json.
public struct VoiceSegment: Codable, Equatable, Sendable {
    public var start: Double
    public var end: Double
    public var voice: Int   // номер голоса на всю встречу
    public init(start: Double, end: Double, voice: Int) { self.start = start; self.end = end; self.voice = voice }
}

/// voices.json: голоса дорожки Zoom после диаризации. Имён здесь нет: их раздаёт VoiceNaming при каждой сборке
/// транскрипта, чтобы пороги привязки можно было менять без повторной диаризации.
public struct VoiceDiarization: Codable, Equatable, Sendable {
    /// Растёт, когда меняется сама диаризация: файл старой версии пересчитывается.
    public static let currentVersion = 1
    public var version: Int
    public var segments: [VoiceSegment]
    public init(version: Int = VoiceDiarization.currentVersion, segments: [VoiceSegment]) { self.version = version; self.segments = segments }
}

/// voices.failed.json: диаризация этой встречи не удалась. Без метки она повторялась бы при каждой пересборке
/// транскрипта, каждый раз минуты на CPU. Пробуем снова, только если с тех пор поменялись код или модели.
public struct VoiceFailure: Codable, Equatable, Sendable {
    public var version: Int     // VoiceDiarization.currentVersion
    public var app: String      // сборка приложения, см. build(version:executableModified:)
    public var at: Date
    public var reason: String
    public init(version: Int = VoiceDiarization.currentVersion, app: String, at: Date, reason: String) {
        self.version = version; self.app = app; self.at = at; self.reason = reason
    }

    /// Какой сборкой приложения записана неудача. Одной версии мало: у самосборки (`make app` без APP_VERSION,
    /// `swift build`) она не меняется, и встреча после одной неудачи не диаризовалась бы никогда. Поэтому к версии
    /// добавляем время изменения исполняемого файла: оно новое у каждой сборки и у каждого обновления.
    public static func build(version: String?, executableModified: Date?) -> String {
        let stamp = executableModified.map { String(Int($0.timeIntervalSince1970)) } ?? "?"
        return "\(version ?? "dev") \(stamp)"
    }

    /// Пробовать ли снова: пересобрано или обновлено приложение, сменился формат диаризации или модели переставили после неудачи.
    public func allowsRetry(app current: String, modelsInstalledAt: Date?) -> Bool {
        version != VoiceDiarization.currentVersion || app != current || (modelsInstalledAt.map { $0 > at } ?? false)
    }
}

/// Отрезок с именем, которое получил его голос; nil — голос не привязался.
public struct VoiceSpan: Equatable, Sendable {
    public var start: Double
    public var end: Double
    public var name: String?
    public init(start: Double, end: Double, name: String?) { self.start = start; self.end = end; self.name = name }
}

/// Склейка голосов из кусков записи. Длинную запись диаризуем кусками, чтобы не держать в памяти гигабайты;
/// в каждом куске свои номера голосов, и один человек в разных кусках получает разные номера.
/// Склеиваем по эмбеддингам: средняя связь, косинусное расстояние.
public enum VoiceClustering {
    /// Номер общего голоса для каждого входного эмбеддинга. Номера идут по порядку первого появления.
    /// `cannotLink` — пары, которые склеивать нельзя (разные голоса внутри одного куска).
    public static func merge(_ embeddings: [[Float]], threshold: Double, cannotLink: Set<[Int]> = []) -> [Int] {
        let n = embeddings.count
        guard n > 0 else { return [] }
        let unit = embeddings.map(normalized)
        var d = [[Double]](repeating: [Double](repeating: 0, count: n), count: n)
        for i in 0..<n { for j in (i + 1)..<max(i + 1, n) { let x = distance(unit[i], unit[j]); d[i][j] = x; d[j][i] = x } }

        var clusters: [[Int]] = (0..<n).map { [$0] }
        while clusters.count > 1 {
            var best: (a: Int, b: Int, d: Double)?
            for a in 0..<clusters.count {
                for b in (a + 1)..<clusters.count {
                    if clusters[a].contains(where: { i in clusters[b].contains { cannotLink.contains([min(i, $0), max(i, $0)]) } }) { continue }
                    var sum = 0.0
                    for i in clusters[a] { for j in clusters[b] { sum += d[i][j] } }
                    let avg = sum / Double(clusters[a].count * clusters[b].count)
                    if avg <= threshold, best.map({ avg < $0.d }) ?? true { best = (a, b, avg) }
                }
            }
            guard let best else { break }
            clusters[best.a] += clusters[best.b]
            clusters.remove(at: best.b)
        }
        var label = [Int](repeating: 0, count: n)
        for (k, members) in clusters.sorted(by: { $0.min()! < $1.min()! }).enumerated() { for i in members { label[i] = k } }
        return label
    }

    static func normalized(_ v: [Float]) -> [Double] {
        let norm = v.reduce(0.0) { $0 + Double($1) * Double($1) }.squareRoot()
        return norm > 0 ? v.map { Double($0) / norm } : v.map(Double.init)
    }

    static func distance(_ a: [Double], _ b: [Double]) -> Double {
        max(0, 1 - zip(a, b).reduce(0.0) { $0 + $1.0 * $1.1 })
    }
}

/// Раздаёт голосам имена по микрофонам за всю встречу. В отдельный момент открытые микрофоны двух людей не говорят,
/// кто из них звучит. Но за час набираются сотни отрицательных фактов: голос звучит, пока у Анны микрофон выключен,
/// значит, это не Анна. Голос получает имя того, у кого микрофон был открыт почти всё время, пока этот голос звучал.
public enum VoiceNaming {
    /// Доля речи голоса при открытом микрофоне участника, начиная с которой участник — кандидат.
    public static var minShare = 0.95
    /// Состояние микрофона участника должно быть известно хотя бы на такой доле речи голоса: иначе судить не по чему.
    public static var minKnown = 0.5
    /// Голос короче этого (в сумме за встречу) не именуем: мало фактов.
    public static var minSpeech = 3.0
    /// Голос получает имя фонового микрофона, только если у всех остальных доля не выше этой: голос часто звучит,
    /// когда у них микрофон закрыт. Иначе это, скорее всего, склейка фонового с кем-то ещё, и имя было бы ложным.
    public static var maxOtherShareForBackground = 0.5
    /// Метка говорящего от Zoom решает спор кандидатов, если покрывает хотя бы такую долю речи голоса…
    public static var minLabelCoverage = 0.2
    /// …и у одного кандидата из неё не меньше этой доли.
    public static var minLabelShare = 0.6
    /// Голос, который заметно звучал внутри мьюта участника, не его, какой бы высокой ни была доля. Доля прощает 5% речи,
    /// а у человека, который почти не мьютится, эти 5% — весь его мьют: склейка двух голосов получала его имя.
    /// Края мьюта не считаем: там состояние микрофона запаздывает за опросом, а границы речи — за диаризацией.
    public static var mutedMargin = 2.0
    /// Сколько речи внутри мьюта участника хватает, чтобы голос был не его: секунд, но не меньше доли речи голоса.
    public static var maxMutedSpeech = 5.0
    public static var maxMutedShare = 0.02

    public enum Reason: String, Sendable { case mic, background, label }

    public struct Result: Equatable, Sendable {
        public var name: String?
        public var reason: Reason?
        public var speech: Double                // секунд речи голоса
        public var shares: [String: Double]      // доля речи при открытом микрофоне, где состояние известно достаточно
        public var labels: [String: Double]      // секунд речи под меткой говорящего Zoom
        public var muted: [String: Double] = [:] // секунд речи, пока участник в мьюте или не на встрече (без краёв)
    }

    /// Имена голосов. Свой голос в дорожке Zoom не звучит, поэтому `myName` не кандидат.
    public static func names(_ segments: [VoiceSegment], timeline: [TimedEvent], myName: String, end: Double) -> [Int: Result] {
        let mics = MicReplay(timeline)
        let background = Attributor.backgroundMics(timeline, until: end, excluding: myName)
        let people = mics.people.subtracting([myName])
        var results: [Int: Result] = [:]
        for (voice, own) in Dictionary(grouping: segments, by: \.voice) {
            let speech = own.reduce(0) { $0 + max(0, $1.end - $1.start) }
            var on: [String: Double] = [:], known: [String: Double] = [:], labels: [String: Double] = [:], muted: [String: Double] = [:]
            for s in own {
                for p in people {
                    let (o, k) = mics.overlap(p, s.start, s.end)
                    on[p, default: 0] += o
                    known[p, default: 0] += k
                    let m = mics.muted(p, s.start, s.end, margin: mutedMargin)
                    if m > 0 { muted[p, default: 0] += m }
                }
                for (n, t) in mics.labels(s.start, s.end) where n != myName { labels[n, default: 0] += t }
            }
            var shares: [String: Double] = [:]
            for p in people where (known[p] ?? 0) >= minKnown * speech && (known[p] ?? 0) > 0 { shares[p] = (on[p] ?? 0) / known[p]! }
            var result = Result(name: nil, reason: nil, speech: speech, shares: shares, labels: labels, muted: muted)
            let notThem = Set(muted.filter { $0.value >= max(maxMutedSpeech, maxMutedShare * speech) }.keys)
            if speech >= minSpeech {
                // фоновый микрофон открыт всегда и ничего не доказывает: он кандидат, только если других нет
                let eligible = shares.filter { $0.value >= minShare && !notThem.contains($0.key) }.keys
                let deliberate = eligible.filter { !background.contains($0) }
                let pool = deliberate.isEmpty ? Array(eligible) : deliberate
                let others = shares.filter { !background.contains($0.key) }.values.max() ?? 0
                if pool.count == 1, !deliberate.isEmpty || others <= maxOtherShareForBackground {
                    result.name = pool[0]
                    result.reason = deliberate.isEmpty ? .background : .mic
                } else {
                    // Спорят несколько, по микрофонам не видно никого или единственный кандидат фоновый, но голос похож
                    // на склейку с кем-то ещё: решает метка Zoom, если она есть. Не видно никого — кандидаты все, чей
                    // микрофон не известен достаточно, чтобы их исключить. Склейка — фоновый и те, у кого доля выше порога.
                    let suspects = shares.filter { !background.contains($0.key) && $0.value > maxOtherShareForBackground }.keys
                    let open = (pool.isEmpty ? people.filter { shares[$0] == nil }
                        : pool.count == 1 ? Set(pool).union(suspects) : Set(pool)).subtracting(notThem)
                    let labelled = labels.values.reduce(0, +)
                    if labelled >= minLabelCoverage * speech,
                       let best = labels.filter({ open.contains($0.key) }).max(by: { ($0.value, $1.key) < ($1.value, $0.key) }),
                       best.value >= minLabelShare * labelled {
                        result.name = best.key
                        result.reason = .label
                    }
                }
            }
            results[voice] = result
        }
        return results
    }

    /// Отрезки голосов с именами — вход для Attributor.
    public static func spans(_ segments: [VoiceSegment], names: [Int: Result]) -> [VoiceSpan] {
        segments.map { VoiceSpan(start: $0.start, end: $0.end, name: names[$0.voice]?.name) }.sorted { $0.start < $1.start }
    }
}

/// Состояние микрофонов и метки говорящего как кусочно-постоянные функции времени, с теми же поправками
/// на запаздывание опроса, что в Attributor.
struct MicReplay {
    enum State { case on, off, unknown, absent }
    private var pieces: [String: [(t0: Double, t1: Double, state: State)]] = [:]
    private var speaker: [(t0: Double, t1: Double, name: String)] = []
    var people: Set<String> { Set(pieces.keys) }

    init(_ timeline: [TimedEvent]) {
        let events = timeline.enumerated().map { i, e -> (Int, TimedEvent) in
            switch e.event {
            case .mic(_, on: .some(true)): return (i, TimedEvent(t: e.t - Attributor.unmuteLead, event: e.event))
            case .speaker: return (i, TimedEvent(t: e.t - Attributor.speakerLead, event: e.event))
            default: return (i, e)
            }
        }.sorted { ($0.1.t, $0.0) < ($1.1.t, $1.0) }.map(\.1)
        var state: [String: (State, Double)] = [:]
        var label: (String, Double)?
        func set(_ n: String, _ s: State, _ t: Double) {
            let (cur, since) = state[n] ?? (.absent, -Double.infinity)
            guard cur != s else { return }
            pieces[n, default: []].append((since, t, cur))
            state[n] = (s, t)
        }
        for e in events {
            switch e.event {
            case .joined(let n): if (state[n]?.0 ?? .absent) == .absent { set(n, .unknown, e.t) }
            case .left(let n): set(n, .absent, e.t)
            case .mic(let n, let on): set(n, on.map { $0 ? .on : .off } ?? .unknown, e.t)
            case .speaker(let n):
                if let (cur, since) = label { speaker.append((since, e.t, cur)) }
                label = n.map { ($0, e.t) }
            case .title, .me, .myMic: break
            }
        }
        for (n, (s, since)) in state { pieces[n, default: []].append((since, .infinity, s)) }
        if let (cur, since) = label { speaker.append((since, .infinity, cur)) }
    }

    /// Сколько секунд отрезка микрофон открыт и сколько секунд его состояние известно. Отсутствие на встрече —
    /// известное «не говорит»; неизвестно — участник на встрече, но его плитки не видно.
    func overlap(_ name: String, _ a: Double, _ b: Double) -> (on: Double, known: Double) {
        var on = 0.0, known = 0.0
        for p in pieces[name] ?? [] where p.t1 > a && p.t0 < b {
            let x = min(b, p.t1) - max(a, p.t0)
            switch p.state {
            case .on: on += x; known += x
            case .off, .absent: known += x
            case .unknown: break
            }
        }
        return (on, known)
    }

    /// Сколько секунд отрезка участник точно молчал: микрофон выключен или его нет на встрече. От каждого такого
    /// интервала отрезаем `margin` с обоих краёв.
    func muted(_ name: String, _ a: Double, _ b: Double, margin: Double) -> Double {
        var x = 0.0
        for p in pieces[name] ?? [] where p.state == .off || p.state == .absent {
            x += max(0, min(b, p.t1 - margin) - max(a, p.t0 + margin))
        }
        return x
    }

    /// Секунды отрезка под меткой говорящего, по именам.
    func labels(_ a: Double, _ b: Double) -> [String: Double] {
        var out: [String: Double] = [:]
        for p in speaker where p.t1 > a && p.t0 < b { out[p.name, default: 0] += min(b, p.t1) - max(a, p.t0) }
        return out
    }
}

/// Поиск голоса под словом.
struct VoiceIndex {
    /// Слово вне отрезков голосов берёт ближайший, если зазор не больше этого: границы слов у распознавателя
    /// и границы речи у диаризации расходятся на десятые доли секунды.
    static let maxGap = 0.5
    private let spans: [VoiceSpan]

    init(_ spans: [VoiceSpan]) { self.spans = spans.sorted { $0.start < $1.start } }

    /// Имя голоса, который дольше всех звучит под словом; nil — голоса нет или он без имени.
    func name(_ word: Word) -> String? {
        guard !spans.isEmpty else { return nil }
        var best: (overlap: Double, gap: Double, name: String?)?
        // отрезки отсортированы по началу; с конца ищем первый, который начинается до конца слова
        var lo = 0, hi = spans.count
        while lo < hi { let m = (lo + hi) / 2; if spans[m].start <= word.end + Self.maxGap { lo = m + 1 } else { hi = m } }
        for s in spans[..<lo] where s.end >= word.start - Self.maxGap {
            let overlap = min(s.end, word.end) - max(s.start, word.start)
            let gap = max(0, -overlap)
            let candidate = (max(0, overlap), gap, s.name)
            if let b = best {
                if candidate.0 > b.overlap || (candidate.0 == b.overlap && candidate.1 < b.gap) { best = candidate }
            } else { best = candidate }
        }
        return best?.name
    }
}
