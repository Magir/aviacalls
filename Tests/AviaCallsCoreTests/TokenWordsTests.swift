import Testing
@testable import AviaCallsCore

struct TokenWordsTests {
    @Test func joinsPiecesIntoWords() {
        let w = TokenWords.words(tokens: ["▁При", "вет", ",", "▁как", "▁дела", "?"], times: [0.0, 0.2, 0.4, 0.6, 0.9, 1.2], end: 2.0)
        #expect(w.map(\.text) == ["Привет,", "как", "дела?"])
        #expect(w.map { ($0.start * 100).rounded() } == [0, 60, 90])   // Float → Double, сравниваем в сотых
        #expect(w.map { ($0.end * 100).rounded() } == [60, 90, 200])
        #expect(w.allSatisfy { $0.p == nil })
    }

    @Test func bareSpacePieceStartsWord() {
        #expect(TokenWords.words(tokens: ["▁", "Ю", "ра"], times: [0.1, 0.2, 0.3], end: 1).map(\.text) == ["Юра"])
    }

    /// В словаре GigaAM v4 с пробелом начинаются только «—» и открывающая «"»: они не липнут к предыдущему слову.
    @Test func dashStandsAlone() {
        #expect(TokenWords.words(tokens: [" Москва", " —", " столица", "."], times: [0, 0.5, 0.6, 1.0], end: 2).map(\.text)
                == ["Москва", "—", "столица."])
    }

    @Test func openingQuoteStartsWord() {
        #expect(TokenWords.words(tokens: [" Он", " сказал", " \"", "при", "вет", "\"", "."], times: [0, 0.3, 0.6, 0.6, 0.7, 0.9, 0.9], end: 2).map(\.text)
                == ["Он", "сказал", "\"привет\"."])
    }

    /// sherpa-onnx отдаёт начало слова пробелом, а не «▁»: так выглядел реальный вывод на example.wav.
    @Test func sherpaSpacePrefixStartsWord() {
        let w = TokenWords.words(tokens: [" Н", "и", "чьих", " не", ",", " ", "лу", "ко"], times: [0.12, 0.16, 0.24, 0.6, 0.7, 9.52, 9.52, 9.64], end: 11)
        #expect(w.map(\.text) == ["Ничьих", "не,", "луко"])
        #expect(w.map { ($0.start * 100).rounded() } == [12, 60, 952])
    }

    /// Уверенность слова — вероятность всех его токенов с буквами вместе, точка на неё не влияет.
    /// Числа из звонка 2026-12-01: выдуманное на шуме «Okay» — O −2,0 и kay −0,75, настоящее «Да» — −0,05.
    @Test func wordProbabilityFromTokenLogProbs() {
        let w = TokenWords.words(tokens: [" O", "kay", ".", " Да", " —"], times: [0, 0.1, 0.2, 0.5, 0.8],
                                 logProbs: [-2.0, -0.75, -0.3, -0.05, -0.4], end: 1)
        #expect(w.map(\.text) == ["Okay.", "Да", "—"])
        #expect(w.map { ($0.p! * 1000).rounded() } == [64, 951, 1000])
    }

    @Test func emptyInput() {
        #expect(TokenWords.words(tokens: [], times: [], end: 1).isEmpty)
    }
}

struct OwningChunksTests {
    @Test func overlapSplitsAtMidpoint() {
        let c = TranscriptionAudioChunk.owning([(0, 25.4), (24.6, 40)])
        #expect(c[0].ownedStart == 0 && abs(c[0].ownedEnd - 25) < 1e-9)
        #expect(abs(c[1].ownedStart - 25) < 1e-9 && c[1].ownedEnd == 40)
    }

    @Test func wordInOverlapKeptOnce() {
        let c = TranscriptionAudioChunk.owning([(0, 25.4), (24.6, 40)])
        let a = c[0].place([Word(start: 24.8, end: 25.1, text: "слово")], offset: 0)   // середина 24.95 → первый
        let b = c[1].place([Word(start: 0.2, end: 0.5, text: "слово")], offset: 0)     // середина 24.95 → не второй
        #expect(a.count + b.count == 1)
    }
}
