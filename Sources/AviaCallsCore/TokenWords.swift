import Foundation

/// Слова из токенов GigaAM (sentencepiece): «▁» в начале токена открывает новое слово.
/// sherpa-onnx отдаёт этот «▁» уже пробелом, поэтому начало слова — любой из двух.
public enum TokenWords {
    /// `times` — начало каждого токена от начала куска, `end` — длина куска. Конец слова — начало следующего.
    /// `logProbs` — логарифм вероятности каждого токена. Уверенность слова `p` — вероятность всех его токенов с буквами
    /// вместе: знаки препинания модель ставит неуверенно и у настоящих слов. Без `logProbs` уверенности нет (`p == nil`).
    public static func words(tokens: [String], times: [Float], logProbs: [Float] = [], end: Double) -> [Word] {
        var pieces: [(start: Double, text: String, logP: Float)] = []
        for (i, (token, time)) in zip(tokens, times).enumerated() {
            let opens = token.hasPrefix("▁") || token.hasPrefix(" ")
            let text = opens ? String(token.dropFirst()) : token
            let logP = i < logProbs.count && text.contains(where: { $0.isLetter || $0.isNumber }) ? logProbs[i] : 0
            // «—» и открывающая «"» в словаре тоже с пробелом: открывают своё слово, к предыдущему не липнут
            if pieces.isEmpty || opens {
                pieces.append((Double(time), text, logP))
            } else {
                pieces[pieces.count - 1].text += text
                pieces[pieces.count - 1].logP += logP
            }
        }
        // «▁» отдельным токеном открывает слово, буквы приходят следующими; пустые обрывки не нужны
        pieces = pieces.filter { !$0.text.isEmpty }
        return pieces.indices.map { i in
            Word(start: pieces[i].start, end: i + 1 < pieces.count ? pieces[i + 1].start : end, text: pieces[i].text,
                 p: logProbs.isEmpty ? nil : exp(pieces[i].logP))
        }
    }
}
