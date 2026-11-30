/// Слова из токенов GigaAM (sentencepiece): «▁» в начале токена открывает новое слово.
/// sherpa-onnx отдаёт этот «▁» уже пробелом, поэтому начало слова — любой из двух.
public enum TokenWords {
    /// `times` — начало каждого токена от начала куска, `end` — длина куска. Конец слова — начало следующего.
    /// Уверенности нет (`p == nil`): пороги HallucinationGate подобраны под Whisper.
    public static func words(tokens: [String], times: [Float], end: Double) -> [Word] {
        var pieces: [(start: Double, text: String)] = []
        for (token, time) in zip(tokens, times) {
            let opens = token.hasPrefix("▁") || token.hasPrefix(" ")
            let text = opens ? String(token.dropFirst()) : token
            // «—» и открывающая «"» в словаре тоже с пробелом: открывают своё слово, к предыдущему не липнут
            if pieces.isEmpty || opens {
                pieces.append((Double(time), text))
            } else {
                pieces[pieces.count - 1].text += text
            }
        }
        // «▁» отдельным токеном открывает слово, буквы приходят следующими; пустые обрывки не нужны
        pieces = pieces.filter { !$0.text.isEmpty }
        return pieces.indices.map { i in
            Word(start: pieces[i].start, end: i + 1 < pieces.count ? pieces[i + 1].start : end, text: pieces[i].text)
        }
    }
}
