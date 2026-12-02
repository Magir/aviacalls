# Выбор модели на Mac: Whisper или GigaAM v4 — план реализации

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** в режиме «На Mac» можно выбрать Whisper large-v3-turbo или GigaAM v4, каждую модель поставить и удалить отдельно.

**Architecture:** GigaAM v4 крутится в процессе через C API sherpa-onnx 2.0.3. Библиотеки качает скрипт сборки в `Vendor/`, они попадают в `Contents/Frameworks`. Второй распознаватель `GigaAMTranscriber` повторяет контракт `Transcriber`: дорожка → `[Word]`. Выбор модели хранится в `TranscriptionSettings.localModel`, состояние установки — отдельно для каждой модели в `RecorderController`.

**Tech Stack:** Swift 6 (языковой режим 5), SwiftPM, sherpa-onnx C API, Swift Testing, WhisperKit `AudioProcessor` для чтения звука.

**Spec:** `docs/superpowers/specs/2026-11-30-gigaam-model-choice-design.md`

## Global Constraints

- macOS 14.4+, сборка только arm64, как сейчас.
- sherpa-onnx ровно 2.0.3: `https://github.com/k2-fsa/sherpa-onnx/releases/download/v2.0.3/sherpa-onnx-v2.0.3-osx-arm64-shared-no-tts-lib.tar.bz2`, SHA-256 `fb8854a17d2abd0704217da577a555a6b4b949f509f54f6e5386ded7c74b8818`. Из архива нужны `lib/libsherpa-onnx-c-api.dylib` и `lib/libonnxruntime.dylib`.
- Модель: Hugging Face `csukuangfj/sherpa-onnx-nemo-transducer-punct-giga-am-v4-ru-en-2026-11-28`, коммит `963201ca6ea635f0c37efa8b1d1ab62f9b47cdb1`, URL вида `https://huggingface.co/<repo>/resolve/<commit>/<file>`:
  - `encoder.int8.onnx` — 240077125 байт, `fb46dc31e87e4984dae9a2505dceb2cb9bf7b45dc12992dd09425dc0a773ce9d`
  - `decoder.onnx` — 4600143 байт, `af4b2b18119edd8886f7f1707e425fdf6d33b04fecee10694946c097b75073d2`
  - `joiner.onnx` — 2712927 байт, `5dd00da87105cefba92ee239a04d6e1fdb8b22c3e8240223aa435da732828aee`
  - `tokens.txt` — 9982 байта, `4af4f59269ff664ea6a55838b12fa0cb5e07bd5e019202b4d38b3fbc9275e923`
- Папка модели: `~/Library/Application Support/AviaCalls/models/gigaam-v4/`, метка `.installed`. Размер в интерфейсе — «250 МБ».
- Ключ настроек `localModel`: `whisper` или `gigaam`. Нет значения или мусор → `whisper`.
- По умолчанию Whisper, сама по себе ни одна модель не качается. Python и torch не нужны.
- Бинарники в git не кладём: `Vendor/` в `.gitignore`. Заголовок `c-api.h` — исходник, его коммитим. *(отличие от спеки: там скрипт качал и заголовок)*
- Интерфейс по-русски, на «ты», с «ё», в стиле текущих подписей.
- Запись в `CHANGELOG.md`, `## [Unreleased]` → `### Added`: «Расшифровка на Mac моделью GigaAM v4: модель выбирается в настройках, каждую модель можно поставить и удалить отдельно».

## Review Focus

1. **Смена модели во время расшифровки.** Задачу отменяют и ставят заново уже с новой моделью. В `segments.json` одной встречи слова только одной модели. Проверка — Task 5, шаг 6.
2. **Оборванная или битая загрузка GigaAM.** Метка `.installed` не появляется, статус `failed`, «Повторить установку» ставит модель с нуля. Проверка — Task 3, шаг 4.
3. **Обновление со старой версии.** Ключа `localModel` нет → Whisper. Уже поставленный Whisper виден как установленный, ничего не качается. Проверка — Task 2 (`LocalModel(setting:)`) и Task 5, шаг 6.
4. **Мак без собранного sherpa-onnx.** `.app` стартует у коллеги, потому что dylib лежат в `Contents/Frameworks`. Проверка — Task 1, шаг 5.
5. **Тихая дорожка** (микрофон замьючен всю встречу). GigaAM возвращает `[]` и даже не грузит модель. Проверка — Task 4, шаг 5.

---

### Task 1: sherpa-onnx в сборке

**Files:**
- Create: `scripts/fetch-sherpa-onnx.sh`, `Sources/CSherpaOnnx/module.modulemap`, `Sources/CSherpaOnnx/c-api.h`
- Modify: `Package.swift`, `Makefile`, `.gitignore`, `.github/workflows/build.yml`, `.github/workflows/release.yml`

**Interfaces:**
- Produces: Swift-модуль `CSherpaOnnx` (C API sherpa-onnx, линкуется с `sherpa-onnx-c-api`), доступен только таргету `AviaCalls`. Файлы `Vendor/sherpa-onnx/lib/libsherpa-onnx-c-api.dylib` и `Vendor/sherpa-onnx/lib/libonnxruntime.dylib`.

- [ ] **Step 1: Скрипт `scripts/fetch-sherpa-onnx.sh`**

`set -euo pipefail`, работает из корня репозитория. Если оба dylib уже лежат в `Vendor/sherpa-onnx/lib/`, ничего не делает. Иначе качает архив из Global Constraints во временную папку, сверяет SHA-256 через `shasum -a 256 -c` (при расхождении падает с понятной ошибкой), распаковывает и кладёт два dylib в `Vendor/sherpa-onnx/lib/`. Добавить `Vendor/` в `.gitignore`.

- [ ] **Step 2: C-модуль**

`Sources/CSherpaOnnx/c-api.h` — копия `sherpa-onnx/c-api/c-api.h` с тега `v2.0.3`: `gh api 'repos/k2-fsa/sherpa-onnx/contents/sherpa-onnx/c-api/c-api.h?ref=v2.0.3' --jq .content | base64 -d`. Первой строкой — комментарий с источником и лицензией Apache-2.0.

```
module CSherpaOnnx [system] {
  header "c-api.h"
  link "sherpa-onnx-c-api"
  export *
}
```

В `Package.swift`: `.systemLibrary(name: "CSherpaOnnx", path: "Sources/CSherpaOnnx")`, зависимость таргета `AviaCalls`. Путь к `Vendor/sherpa-onnx/lib` вычислить абсолютным от `#filePath`. Таргету `AviaCalls` добавить `-L <vendor>`, а в debug ещё rpath `-Xlinker -rpath -Xlinker <vendor>` (`.when(configuration: .debug)`), чтобы голый `.build/debug/AviaCalls` запускался. Существующий rpath `@executable_path/../Frameworks` остаётся.

- [ ] **Step 3: Makefile и CI**

Цель `vendor: ; scripts/fetch-sherpa-onnx.sh`, от неё зависят `app` и `test`. В `app` перед `codesign` скопировать оба dylib в `$(APP)/Contents/Frameworks/`. В `build.yml` перед `swift test` и в `release.yml` перед сборкой добавить шаг `scripts/fetch-sherpa-onnx.sh`.

- [ ] **Step 4: Проверочный импорт**

В `Sources/AviaCalls/main.swift` временно добавить `import CSherpaOnnx` и `_ = SherpaOnnxGetVersionStr()` (функция есть в `c-api.h`; если имя другое, взять любую функцию версии оттуда). Task 4 заменит это настоящим использованием, перед коммитом Task 4 строку удалить.

- [ ] **Step 5: Проверить сборку, подпись и запуск**

Run: `rm -rf Vendor && make test && make app && ls build/AviaCalls.app/Contents/Frameworks && otool -L build/AviaCalls.app/Contents/MacOS/AviaCalls | grep -E 'sherpa|onnx' && codesign --verify --deep --strict build/AviaCalls.app && echo OK`
Expected: тесты зелёные. В Frameworks лежат `Sparkle.framework`, `libsherpa-onnx-c-api.dylib`, `libonnxruntime.dylib`. otool показывает `@rpath/libsherpa-onnx-c-api.dylib`, в конце `OK`.
Run: `build/AviaCalls.app/Contents/MacOS/AviaCalls --update-test; echo exit=$?`
Expected: никакого `dyld: Library not loaded`. Любой ответ про обновления или «нет адреса ленты» значит, что бинарник загрузился.

- [ ] **Step 6: Commit**

```bash
git add scripts/fetch-sherpa-onnx.sh Sources/CSherpaOnnx Package.swift Makefile .gitignore .github/workflows Sources/AviaCalls/main.swift
git commit -m "сборка: sherpa-onnx 2.0.3 для локальной GigaAM"
```

---

### Task 2: Чистые функции в ядре

**Files:**
- Create: `Sources/AviaCallsCore/LocalModel.swift`, `Sources/AviaCallsCore/TokenWords.swift`
- Modify: `Sources/AviaCallsCore/CloudTranscriptionTrack.swift` (расширение `TranscriptionAudioChunk`)
- Test: `Tests/AviaCallsCoreTests/LocalModelTests.swift`, `Tests/AviaCallsCoreTests/TokenWordsTests.swift`

**Interfaces:**
- Produces:
  - `public enum LocalModel: String, CaseIterable, Sendable { case whisper, gigaam }` и `public init(setting: String?)`: неизвестное значение и `nil` → `.whisper`.
  - `public enum TokenWords { public static func words(tokens: [String], times: [Float], end: Double) -> [Word] }`: время от начала куска, `p == nil`.
  - `extension TranscriptionAudioChunk { public static func owning(_ chunks: [(start: Double, end: Double)]) -> [TranscriptionAudioChunk] }`: на стыке перекрывающихся соседей граница принадлежности — середина перекрытия. У первого куска `ownedStart = start`, у последнего `ownedEnd = end`. Без перекрытия граница — конец предыдущего куска.

- [ ] **Step 1: Падающие тесты**

```swift
struct LocalModelTests {
    @Test func defaultsToWhisper() {
        #expect(LocalModel(setting: nil) == .whisper)
        #expect(LocalModel(setting: "что-то") == .whisper)
        #expect(LocalModel(setting: "gigaam") == .gigaam)
    }
}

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
    @Test func punctuationAfterSpaceSticksToPreviousWord() {
        #expect(TokenWords.words(tokens: ["▁да", "▁,", "▁нет"], times: [0, 0.3, 0.5], end: 1).map(\.text) == ["да,", "нет"])
    }
    @Test func emptyInput() { #expect(TokenWords.words(tokens: [], times: [], end: 1).isEmpty) }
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
```

`OwningChunksTests` положить в `TokenWordsTests.swift`.

- [ ] **Step 2: Убедиться, что падают**

Run: `swift test --filter 'LocalModelTests|TokenWordsTests|OwningChunksTests'`
Expected: ошибки компиляции, `LocalModel` / `TokenWords` / `owning` не найдены.

- [ ] **Step 3: Реализовать**

Правила `TokenWords`: токен с префиксом `▁` открывает новое слово (сам `▁` срезается). Если после среза токен состоит только из знаков препинания и уже есть предыдущее слово, он приклеивается к этому слову. Пустые слова не выдаются. `start` слова — время токена, который его открыл. `end` — `start` следующего слова, у последнего `end`.

- [ ] **Step 4: Тесты зелёные**

Run: `make test`
Expected: PASS, остальные тесты тоже зелёные.

- [ ] **Step 5: Commit**

```bash
git add Sources/AviaCallsCore Tests/AviaCallsCoreTests
git commit -m "ядро: слова из токенов GigaAM, куски речи без дублей на стыках"
```

---

### Task 3: Установка GigaAM v4

**Files:**
- Create: `Sources/AviaCalls/GigaAMModel.swift`, `Sources/AviaCalls/LocalModelFiles.swift`

**Interfaces:**
- Consumes: `LocalModel` (Task 2).
- Produces:
  - `enum GigaAMModel` с тем же набором, что у `WhisperModel`: `static var folder: URL`, `static var isInstalled: Bool`, `static let downloadSize = "250 МБ"`, `static func install(progress: @escaping @Sendable (Double) -> Void) async throws`, `static func remove() throws`, плюс `static func file(_ name: String) -> URL`.
  - `extension LocalModel` в `LocalModelFiles.swift`: `var title: String` («Whisper large-v3-turbo», «GigaAM v4»), `var downloadSize: String`, `var isInstalled: Bool`, `func install(progress:) async throws`, `func remove() throws`. Внутри switch на `WhisperModel` или `GigaAMModel`.

- [ ] **Step 1: Реализовать `GigaAMModel`**

`folder` = `WhisperModel.base/models/gigaam-v4`. `install` качает 4 файла из Global Constraints во временную папку рядом с `folder` через `URLSession` `download`, прогресс — доля байт по суммарному размеру 247399177. У каждого файла сверяет SHA-256 через `CryptoKit.SHA256` и при расхождении бросает ошибку с именем файла. Если всё сошлось, атомарно переносит папку на место `folder` и пишет `.installed`. При любой ошибке временную папку удаляет. `remove` удаляет `folder` целиком.

- [ ] **Step 2: Реализовать `extension LocalModel`**

Switch из Interfaces, без новой логики.

- [ ] **Step 3: Проверить установку**

Добавить в `main.swift` временный флаг `--install-gigaam`: ставит модель с печатью долей и завершает процесс. Перед коммитом убрать.
Run: `swift build && .build/debug/AviaCalls --install-gigaam 2>&1 | tail -3; ls -la ~/Library/Application\ Support/AviaCalls/models/gigaam-v4/`
Expected: доли растут до 1. В папке 4 файла с размерами из Global Constraints и `.installed`.

- [ ] **Step 4: Проверить обрыв и битый файл (Review Focus 2)**

Run: удалить папку, запустить установку из шага 3, прибить процесс (Ctrl-C) примерно на 30%.
Expected: `.installed` нет, `GigaAMModel.isInstalled == false`, временной папки рядом не осталось или её сносит следующий запуск. Повторный запуск ставит модель с нуля.
Run: временно испортить одну сумму в коде, установить, вернуть сумму.
Expected: ошибка с именем файла, `.installed` нет.

- [ ] **Step 5: Commit**

Убрать временный `--install-gigaam` из `main.swift`.
```bash
git add Sources/AviaCalls/GigaAMModel.swift Sources/AviaCalls/LocalModelFiles.swift Sources/AviaCalls/main.swift
git commit -m "модель: установка и удаление GigaAM v4 с Hugging Face"
```

---

### Task 4: Распознаватель GigaAM и выбор модели в пайплайне и CLI

**Files:**
- Create: `Sources/AviaCalls/SherpaRecognizer.swift`, `Sources/AviaCalls/GigaAMTranscriber.swift`
- Modify: `Sources/AviaCalls/Transcriber.swift`, `Sources/AviaCalls/Pipeline.swift:7`, `Sources/AviaCalls/CLI.swift:33-58`, `Sources/AviaCalls/TranscriptionConfiguration.swift`, `Sources/AviaCalls/main.swift` (убрать проверочный импорт из Task 1)

**Interfaces:**
- Consumes: `CSherpaOnnx` (Task 1), `TokenWords.words`, `TranscriptionAudioChunk.owning`, `LocalModel` (Task 2), `GigaAMModel.file(_:)`, `LocalModel.isInstalled/install` (Task 3).
- Produces:
  - `protocol LocalTranscriber: Actor { func words(audio: URL, offset: Double, levels: [Float]) async throws -> [Word]; func unload() }`. `Transcriber` (Whisper) и `GigaAMTranscriber` его реализуют.
  - `Pipeline.process(dir: URL, transcriber: any LocalTranscriber, configuration: TranscriptionConfiguration = .local)`.
  - `final class SherpaRecognizer` с `init(folder: URL) throws` (бросает, если `SherpaOnnxCreateOfflineRecognizer` вернул nil) и `func recognize(_ clips: [[Float]]) -> [(tokens: [String], times: [Float])]`. `deinit` уничтожает recognizer.

- [ ] **Step 1: `SherpaRecognizer`**

Конфиг обнулить целиком, потом заполнить: `feat_config.sample_rate = 16000`, `feat_config.feature_dim = 64`, `model_config.transducer.{encoder,decoder,joiner}` — пути из `GigaAMModel.file`, `model_config.tokens`, `num_threads = 4`, `provider = "cpu"`, `decoding_method = "greedy_search"`. Строки держать живыми на время вызова `Create`. `model_type` сначала оставить пустым. `recognize` создаёт по стриму на клип, `SherpaOnnxAcceptWaveformOffline(stream, 16000, ptr, n)`, декодирует их одним `SherpaOnnxDecodeMultipleOfflineStreams`, из каждого результата забирает `tokens_arr` и `timestamps` (`count` штук) и всё освобождает.

- [ ] **Step 2: Дымовой тест на примере из модели**

Run: скачать `test_wavs/example.wav` из репозитория модели (тот же коммит) в scratchpad. Добавить в `main.swift` временный флаг `--sherpa-smoke <wav>`: распознать файл одним клипом через `SherpaRecognizer` и напечатать токены, времена и `TokenWords.words(...).map(\.text).joined(separator: " ")`. Перед коммитом флаг убрать.
Expected: русская фраза с пунктуацией, `timestamps` не nil и растут. Если recognizer не создаётся или текст мусорный, выставить `model_type = "nemo_transducer"` и повторить. Значение, которое сработало, записать комментарием в `SherpaRecognizer`.

- [ ] **Step 3: `GigaAMTranscriber`**

`actor GigaAMTranscriber: LocalTranscriber`:
1. `guard GigaAMModel.isInstalled else { throw ModelMissing() }`.
2. `SilenceGate.loudestWindow(levels, seconds: 30) == nil` → `[]`, recognizer при этом не создаётся.
3. `let chunks = TranscriptionAudioChunk.owning(SilenceGate.speechChunks(levels, maxLength: 25))`.
4. Звук куска — `AudioProcessor.convertBufferToArray(buffer: AudioProcessor.loadAudio(fromPath:startTime:endTime:))`, как в `Transcriber`.
5. Распознаём пачками по 8 клипов, между пачками `Task.checkCancellation()`.
6. Слова: `chunk.place(TokenWords.words(tokens:times:end: chunk.end - chunk.start), offset: offset)`, на выходе отсортированы по `start`.

Recognizer создаётся лениво, `unload()` его обнуляет. Добавить `extension Transcriber: LocalTranscriber {}`, у `Transcriber.unload` сигнатура уже подходит.

- [ ] **Step 4: Конфигурация, пайплайн, CLI**

В `TranscriptionConfiguration` поле `var localModel: LocalModel = .whisper`. `Pipeline.process` принимает `any LocalTranscriber`. В `CLI.transcribe`: `let local = LocalModel(setting: UserDefaults.standard.string(forKey: "localModel"))`. Если слов в кеше нет и режим локальный, а модель не стоит — `print("ставлю модель \(local.title) (\(local.downloadSize))…")` и `try await local.install { _ in }`. Транскрайбер: `local == .gigaam ? GigaAMTranscriber() : Transcriber()`. Убрать проверочный импорт из `main.swift`.

- [ ] **Step 5: Проверить на встречах (Review Focus 5, качество и скорость)**

Run: копия папки встречи без `segments.json`, `transcript*` и `recording.m4a`, как в A/B: `meeting.json`, `timeline.jsonl`, `mic.m4a`, `zoom.m4a` из `~/Documents/Meetings/2026-11-13 10-30 Возможности Клода- Айя х Ваня` в scratchpad, затем `swift build -c release && .build/release/AviaCalls --transcribe <копия> -localModel gigaam`.
Expected: `transcript.md` с пунктуацией. Мягкий WER против Fireflies (колонка «всё») не выше 22,4%, Python v4 дал 20,4%. Считать A/B-скриптом из scratchpad сессии: `gigaam/.venv/bin/python -I compare.py <копия> out/klod.v3.json ff/klod.txt "Ivan Boitsov" --lenient`. Скрипт берёт `segments.json` из папки встречи как «whisper», так что колонка `whisper` здесь — это вывод приложения на GigaAM, а вторую колонку игнорируем. Если scratchpad пропал, эталон — Fireflies `01M79ZQR9XQC1WN1BG3HYBK53T`, считать через jiwer. Нормализация: нижний регистр, ё → е, без знаков препинания, дефис режет слово, без «ну/вот/типа/там/значит/короче» и междометий, повторы подряд схлопнуть, «млн/миллионов», «тыс/тысяч», «руб/рублей» и числительные до десяти привести к одному виду, края без совпадений с эталоном отрезать. Если WER выше 22,4%, крутить `maxLength` и `pad` в шаге 3.
Run: то же для копии `2026-11-30 10-01 Ваня - Юра 1-1`, засечь `time`.
Expected: цифру записать для PR. Whisper там занял 85 с. Если GigaAM заметно медленнее, попробовать `provider = "coreml"` и оставить быстрый вариант. Скорость не блокирует.
Run: найти встречу с почти пустым `mic.m4a` (`Pipeline` пишет в лог «речи N%») или сделать копию с тишиной: `ffmpeg -f lavfi -i anullsrc=r=16000:cl=mono -t 60 mic.m4a`, и прогнать.
Expected: без падения, слов с дорожки `mic` 0.

- [ ] **Step 6: Commit**

```bash
git add Sources/AviaCalls
git commit -m "расшифровка: GigaAM v4 через sherpa-onnx, выбор модели в CLI"
```

---

### Task 5: Настройки, очередь, меню и changelog

**Files:**
- Modify: `Sources/AviaCalls/TranscriptionSettings.swift`, `Sources/AviaCalls/RecorderController.swift`, `Sources/AviaCalls/SettingsView.swift:63-95,296-332`, `Sources/AviaCalls/AviaCallsApp.swift:108-118`, `Sources/AviaCalls/MeetingsView.swift:155-168`, `CHANGELOG.md`

**Interfaces:**
- Consumes: всё из Tasks 2–4.
- Produces:
  - `TranscriptionSettings.localModel: LocalModel` (`@Published`, `didSet` пишет `localModel` в defaults и зовёт `onChange`).
  - `RecorderController.models: [LocalModel: ModelState]` (`@Published private(set)`), `var model: ModelState` — состояние выбранной модели, на него опираются меню и баннер. `installModel(_ m: LocalModel)`, `removeModel(_ m: LocalModel)`.

- [ ] **Step 1: Настройка**

`localModel` в `TranscriptionSettings` по образцу `mode`, начальное значение `LocalModel(setting: defaults.string(forKey: "localModel"))`.

- [ ] **Step 2: `RecorderController`**

- `models` заполняется при старте по `isInstalled` каждой модели. `model` возвращает `models[transcription.localModel] ?? .missing`. `transcriptionReady`, `canTranscribe` и `guard` в `transcribe(_:)` при этом работают без правок.
- `installModel(_:)` и `removeModel(_:)` — нынешняя логика, но с `LocalModel.install/remove` и `models[m]`. После установки `transcribePending()` вызывается, только если `m == transcription.localModel`. Удаление выгружает нужный транскрайбер.
- Поля `transcriber = Transcriber()` и `gigaam = GigaAMTranscriber()`. `TranscriptionJob` запоминает `localModel` при постановке. `drainTranscriptions` передаёт в `Pipeline.process` транскрайбер, соответствующий `job.localModel`.
- В `transcription.onChange`: если `localModel` сменился (отслеживать как `lastTranscriptionMode`), вызвать `cancelTranscriptions()`, `unload()` у транскрайбера другой модели, потом `transcribePending()`. При переходе в OpenRouter выгружать обе модели.

- [ ] **Step 3: Экран настроек**

В секции «Расшифровка» при `mode == .local` под текстом добавить `Picker("Модель", selection: $transcription.localModel)` с `ForEach(LocalModel.allCases)` и `Text($0.title)`. `ModelSection` переименовать в «Модели распознавания на Mac». Внутри по строке на модель, `ForEach(LocalModel.allCases)`: название и размер слева, справа нынешний switch по `recorder.models[m]` с `installModel(m)` и `removeModel(m)`. Подпись внизу секции:

«Whisper понимает 99 языков. GigaAM v4 — русский и английский. Без выбранной модели встречи в режиме «На Mac» записываются и ждут установки.»

- [ ] **Step 4: Меню и баннер**

В `AviaCallsApp.swift:108-118` и `MeetingsView.swift:155-168` уже используется `recorder.model`, то есть выбранная модель. Кнопка баннера: `Button("Скачать \(recorder.transcription.localModel.title) (\(recorder.transcription.localModel.downloadSize))") { recorder.installModel(recorder.transcription.localModel) }`.

- [ ] **Step 5: Changelog**

В `CHANGELOG.md`, `## [Unreleased]`, `### Added` — строка из Global Constraints.

- [ ] **Step 6: Ручная проверка (Review Focus 1 и 3)**

Run: `defaults delete ru.magir.aviacalls localModel; make app && open build/AviaCalls.app`
Expected: в настройках выбран Whisper. Whisper установлен, если стоял, GigaAM не установлена, ничего не качается.
Run: в настройках поставить GigaAM, выбрать её, запустить «Расшифровать на Mac» у встречи без `segments.json` (копия в папке встреч). Пока идёт расшифровка, переключить модель на Whisper.
Expected: расшифровка перезапускается и доходит до конца. Пока она идёт, кнопки «Удалить модель» неактивны. В готовом `segments.json` слова одной модели: у Whisper заполнено `p`, у GigaAM `p` нет.
Run: `make test`
Expected: PASS.

- [ ] **Step 7: Commit**

```bash
git add Sources/AviaCalls CHANGELOG.md
git commit -m "настройки: выбор модели на Mac, установка и удаление обеих"
```
