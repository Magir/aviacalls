import AviaCallsCore
import SwiftUI

/// Окно со списком встреч: слева встречи, справа участники, кнопки и расшифровка выбранной.
struct MeetingsView: View {
    @ObservedObject var recorder: RecorderController
    @ObservedObject var updater: AppUpdater
    @State private var meetings: [MeetingSummary] = []
    @State private var selection: URL?
    @State private var query = ""
    /// Найденное по последнему завершённому поиску. Пока новый поиск идёт, показываем прежнее, а не пустоту.
    @State private var results: (query: String, hits: [MeetingLibrary.SearchHit])?
    @State private var searchSnapshot: MeetingLibrary.SearchSnapshot?
    @State private var loaded = false
    @State private var isPreparingSearch = false

    /// Что показываем слева: все встречи или только те, где нашёлся запрос.
    private var shown: [MeetingSummary] {
        guard !trimmedQuery.isEmpty, let results else { return meetings }
        return results.hits.map(\.meeting)
    }
    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespaces) }
    /// Всё, после чего список надо перечитать: запрос, изменения на диске, начало и конец записи.
    private struct RefreshKey: Equatable { let query: String, version: Int, recording: Bool }

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                TextField("Поиск по всем встречам", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .padding(8)
                if isPreparingSearch {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Готовлю поиск…").font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.bottom, 6)
                }
                List(shown, selection: $selection) { meeting in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(meeting.title).font(.headline).lineLimit(1)
                        Text(Self.when(meeting)).font(.subheadline).foregroundStyle(.secondary)
                        let people = MeetingLibrary.participantsLine(meeting.participants)
                        if !people.isEmpty { Text(people).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                        if !trimmedQuery.isEmpty, let hit = results?.hits.first(where: { $0.meeting.id == meeting.id }) {
                            Text(hit.lines.isEmpty ? "Совпадение в названии или участниках" : "Совпадений в тексте: \(hit.lines.count)")
                                .font(.caption).foregroundStyle(.tint)
                        }
                    }
                    .padding(.vertical, 3)
                }
                .overlay {
                    if meetings.isEmpty { if loaded { Text("Записанных встреч пока нет").foregroundStyle(.secondary) } }
                    else if shown.isEmpty { Text("Ничего не нашлось").foregroundStyle(.secondary) }
                }
                Divider()
                HStack {
                    Text("AviaCalls \(updater.version)").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if let version = updater.available {
                        Button("Обновить до \(version)") { updater.install() }.controlSize(.small)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
            }
            .navigationSplitViewColumnWidth(min: 240, ideal: 300)
        } detail: {
            VStack(spacing: 0) {
                if !recorder.transcriptionReady { ModelBanner(recorder: recorder) }
                if let meeting = shown.first(where: { $0.id == selection }) {
                    // запрос из общего поиска подсвечивает строки и внутри встречи, пока не введён свой
                    MeetingDetail(meeting: meeting, recorder: recorder, globalQuery: query, onDeleted: removeDeleted)
                        .id(meeting.dir)
                } else {
                    Text("Выбери встречу слева").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .task(id: RefreshKey(query: trimmedQuery, version: recorder.libraryVersion, recording: recorder.recording)) { await refresh() }
    }

    private func refresh() async {
        let root = RecorderController.root, q = trimmedQuery
        guard !q.isEmpty else {
            results = nil
            isPreparingSearch = false
            let list = await offMain { MeetingLibrary.load(root: root) }
            guard !Task.isCancelled else { return }
            (meetings, loaded) = (list, true)
            selectFirstShownIfNeeded()
            return
        }
        // не ищем на каждый символ: новый символ отменит эту задачу во время паузы
        guard (try? await Task.sleep(for: .milliseconds(200))) != nil else { return }
        var snapshot = searchSnapshot
        if let current = snapshot, !(await offMain { current.isCurrent(root: root) }) { snapshot = nil }
        if snapshot == nil {
            isPreparingSearch = true
            snapshot = await offMain { try? MeetingLibrary.searchSnapshot(root: root) }
        }
        guard !Task.isCancelled, let snapshot else { return }
        let hits = await offMain { snapshot.search(query: q) }
        guard !Task.isCancelled else { return }
        searchSnapshot = snapshot
        (meetings, loaded) = (snapshot.meetings, true)
        results = (q, hits)
        isPreparingSearch = false
        selectFirstShownIfNeeded()
    }

    /// Встреча удалена: убираем её из списка сразу, не дожидаясь перечитывания диска, и выбираем соседнюю,
    /// чтобы пустышки можно было удалять одну за другой.
    private func removeDeleted(_ dir: URL) {
        let before = shown
        let index = before.firstIndex { $0.dir.meetingKey == dir.meetingKey }
        meetings.removeAll { $0.dir.meetingKey == dir.meetingKey }
        if let current = results {
            results = (current.query, current.hits.filter { $0.meeting.dir.meetingKey != dir.meetingKey })
        }
        searchSnapshot = nil
        let after = shown
        selection = index.flatMap { after.isEmpty ? nil : after[min($0, after.count - 1)].id }
    }

    private func selectFirstShownIfNeeded() {
        if selection == nil || !shown.contains(where: { $0.id == selection }) { selection = shown.first?.id }
    }

    /// «2 октября 2026, 23:25 · 4 мин»
    static func when(_ meeting: MeetingSummary) -> String {
        let date = meeting.start.formatted(.dateTime.day().month(.wide).year().hour().minute())
        guard let end = meeting.end else { return date }
        return "\(date) · \(max(1, Int(end.timeIntervalSince(meeting.start) / 60))) мин"
    }
}

/// Чтение диска — не в главном потоке. Отмена задачи окна отменяет и фоновую работу.
private func offMain<T: Sendable>(_ work: @escaping @Sendable () async -> T) async -> T {
    let task = Task.detached(priority: .userInitiated, operation: work)
    return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
}

private struct ModelBanner: View {
    @ObservedObject var recorder: RecorderController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        HStack {
            Image(systemName: "exclamationmark.triangle")
            if recorder.transcription.mode == .openRouter {
                Text("Для расшифровки через OpenRouter нужен API-ключ. Встречи записываются, но пока не расшифровываются.")
                Spacer()
                Button("Открыть настройки") { openWindow(id: "settings") }
            } else {
                switch recorder.model {
                case .missing, .failed:
                    Text("Модель распознавания речи не установлена. Встречи записываются, но не расшифровываются.")
                    Spacer()
                    let local = recorder.transcription.localModel
                    Button("Скачать \(local.title) (\(local.downloadSize))") { recorder.installModel(local) }
                case .downloading(let fraction):
                    ProgressView(value: fraction) { Text("Качаю модель распознавания: \(Int(fraction * 100))%") }
                case .preparing:
                    ProgressView().controlSize(.small)
                    Text("Готовлю модель к работе, это пара минут")
                    Spacer()
                case .ready:
                    EmptyView()
                }
            }
        }
        .padding(10)
        .background(.yellow.opacity(0.15))
    }
}

private struct MeetingDetail: View {
    let meeting: MeetingSummary
    @ObservedObject var recorder: RecorderController
    var globalQuery = ""
    var onDeleted: (URL) -> Void = { _ in }
    @State private var lines: [TranscriptLine] = []
    @State private var copied = false
    @State private var localQuery = ""
    @State private var showOriginal = false
    @State private var correctedURL: URL?
    @State private var transcriptionCost: PostprocessingCost?
    @State private var hasSavedWords = false
    @Environment(\.openWindow) private var openWindow

    private var transcriptURL: URL {
        (!showOriginal ? correctedURL : nil) ?? meeting.dir.appendingPathComponent("transcript.md")
    }
    private var screensURL: URL { meeting.dir.appendingPathComponent("screens") }
    private var hasScreens: Bool { ((try? FileManager.default.contentsOfDirectory(atPath: screensURL.path))?.isEmpty == false) }
    /// Свой поиск по встрече главнее общего.
    private var effectiveQuery: String { localQuery.isEmpty ? globalQuery : localQuery }
    private var visibleLines: [TranscriptLine] { MeetingLibrary.filter(lines, query: effectiveQuery) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                // удаление отдельно от ряда кнопок: оно необратимо, а ряд и без него едва помещается
                HStack(alignment: .firstTextBaseline) {
                    Text(meeting.title).font(.title2).bold().textSelection(.enabled)
                    Spacer()
                    DeleteMeetingButton(meeting: meeting, recorder: recorder, postprocessing: recorder.postprocessing, onDeleted: onDeleted)
                }
                Text(MeetingsView.when(meeting)).foregroundStyle(.secondary)
                if !meeting.participants.isEmpty {
                    Text(meeting.participants.joined(separator: ", ")).font(.callout).textSelection(.enabled)
                }
                HStack {
                    Button("Открыть расшифровку") { NSWorkspace.shared.open(transcriptURL) }.disabled(!meeting.hasTranscript)
                    Button("Открыть запись") { openRecording() }.disabled(!meeting.hasAudio)
                    Button("Открыть скриншоты") { NSWorkspace.shared.open(screensURL) }.disabled(!hasScreens)
                    // в Finder видны отдельные дорожки, кадры и служебные файлы встречи
                    Button("Открыть папку") { NSWorkspace.shared.open(meeting.dir) }
                    Button(copied ? "Скопировано" : "Скопировать путь к папке") { copyPath() }
                }
                .padding(.top, 4)
                if let transcriptionCost {
                    Text("Расшифровка: \(transcriptionCost.label)")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .help("Стоимость всех попыток расшифровки через OpenRouter. Улучшение текста учитывается отдельно.")
                }
                if meeting.hasTranscript {
                    PostprocessingActions(dir: meeting.dir, controller: recorder.postprocessing,
                                          settings: recorder.postprocessing.settings, transcribing: recorder.isTranscribing(meeting.dir), cost: meeting.postprocessingCost)
                    if correctedURL != nil {
                        Picker("Версия", selection: $showOriginal) {
                            Text("Отредактированная").tag(false)
                            Text("Исходная").tag(true)
                        }
                        .pickerStyle(.segmented).frame(maxWidth: 320)
                    }
                }
                if !lines.isEmpty {
                    HStack {
                        TextField("Поиск в этой встрече", text: $localQuery).textFieldStyle(.roundedBorder).frame(maxWidth: 360)
                        if !effectiveQuery.isEmpty {
                            Text("\(visibleLines.count) из \(lines.count) реплик").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.top, 4)
                }
            }
            .padding()
            Divider()
            transcript
        }
        .task(id: "\(meeting.dir.path) \(meeting.hasTranscript) \(recorder.libraryVersion) \(showOriginal)") { await load() }
    }

    @ViewBuilder private var transcript: some View {
        if !lines.isEmpty {
            // ponytail: строки выделяются по одной; выделить весь текст разом — через «Открыть расшифровку»
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(visibleLines) { line in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(line.speaker)  ").bold() + Text(line.time).font(.caption).foregroundStyle(.secondary)
                            if line.speaker == "(экран)", let image = NSImage(contentsOf: meeting.dir.appendingPathComponent(line.text)) {
                                Image(nsImage: image).resizable().scaledToFit().frame(maxHeight: 260).cornerRadius(4)
                                    .onTapGesture { NSWorkspace.shared.open(meeting.dir.appendingPathComponent(line.text)) }
                            } else {
                                Text(Self.highlighted(line.text, effectiveQuery)).textSelection(.enabled)
                            }
                        }
                    }
                    if visibleLines.isEmpty { Text("В этой встрече ничего не нашлось").foregroundStyle(.secondary) }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            VStack(spacing: 10) {
                if recorder.isTranscribing(meeting.dir) {
                    ProgressView()
                    Text("Расшифровываю…").foregroundStyle(.secondary)
                } else if meeting.hasTranscript {
                    Text("На встрече никто ничего не сказал").foregroundStyle(.secondary)
                } else if meeting.hasAudio || hasSavedWords {
                    Text("Расшифровки пока нет").foregroundStyle(.secondary)
                    Button(hasSavedWords ? "Собрать расшифровку" : (recorder.transcription.mode == .openRouter ? "Расшифровать через OpenRouter" : "Расшифровать на Mac")) {
                        recorder.transcribe(meeting.dir)
                    }
                    .disabled(!recorder.canTranscribe(meeting.dir))
                    if hasSavedWords {
                        Text("Распознанный текст уже сохранён. Аудио не отправляется повторно.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if recorder.transcription.mode == .openRouter {
                        Text("Аудиозапись будет отправлена в OpenRouter и провайдеру модели. Обработка платная.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 420)
                    }
                    Button("Настройки…") { openWindow(id: "settings") }
                } else {
                    Text("В папке нет ни записи, ни расшифровки").foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func load() async {
        let dir = meeting.dir
        let loadOriginal = showOriginal
        let transcript = await offMain { () -> (url: URL?, lines: [TranscriptLine], cost: PostprocessingCost?, hasSavedWords: Bool) in
            let store = MeetingStore(existing: dir)
            let correctedURL = TranscriptCorrection.currentURL(in: dir)
            let url = (!loadOriginal ? correctedURL : nil) ?? dir.appendingPathComponent("transcript.md")
            return (correctedURL, MeetingLibrary.lines((try? String(contentsOf: url, encoding: .utf8)) ?? ""),
                    store.loadTranscriptionCost(), store.loadWords() != nil)
        }
        guard !Task.isCancelled else { return }
        correctedURL = transcript.url
        lines = transcript.lines
        transcriptionCost = transcript.cost
        hasSavedWords = transcript.hasSavedWords
        copied = false
    }

    /// Найденное подсвечено жёлтым; сравнение без учёта регистра и ё.
    static func highlighted(_ text: String, _ query: String) -> AttributedString {
        var result = AttributedString(text)
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return result }
        var from = text.startIndex
        // diacriticInsensitive уравнивает ё и е
        while let r = text.range(of: q, options: [.caseInsensitive, .diacriticInsensitive], range: from..<text.endIndex),
              let lower = AttributedString.Index(r.lowerBound, within: result), let upper = AttributedString.Index(r.upperBound, within: result) {
            result[lower..<upper].backgroundColor = .yellow.opacity(0.5)
            from = r.upperBound
        }
        return result
    }

    /// Общий файл с обоими голосами собирается после расшифровки; для старых встреч собираем по нажатию.
    private func openRecording() {
        let mixed = meeting.dir.appendingPathComponent("recording.m4a")
        if FileManager.default.fileExists(atPath: mixed.path) {
            NSWorkspace.shared.open(mixed)
        } else {
            let dir = meeting.dir
            Task {
                let url = (try? await Pipeline.mix(dir: dir)) ?? MeetingStore(existing: dir).audioURL("zoom")
                NSWorkspace.shared.open(url)
            }
        }
    }

    private func copyPath() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(MeetingLibrary.shellPath(meeting.dir.path), forType: .string)
        copied = true
    }
}

/// «Удалить…» с подтверждением. Отдельный вид: блокировку снимает и очередь улучшения текста,
/// а на её изменения окно встречи само не перерисовывается.
private struct DeleteMeetingButton: View {
    let meeting: MeetingSummary
    @ObservedObject var recorder: RecorderController
    @ObservedObject var postprocessing: PostprocessingController
    let onDeleted: (URL) -> Void
    @State private var confirming = false
    @State private var failure: String?

    var body: some View {
        let blocker = recorder.deletionBlocker(meeting.dir)
        Button("Удалить…", role: .destructive) { confirming = true }
            .disabled(blocker != nil)
            .help(blocker ?? "Удалить встречу с записью, расшифровкой и снимками")
            .confirmationDialog("Удалить встречу?", isPresented: $confirming, titleVisibility: .visible) {
                Button("Удалить", role: .destructive) { delete() }
                Button("Отмена", role: .cancel) {}
            } message: {
                Text("«\(meeting.title)» удалится вместе с записью, расшифровкой и снимками экрана\(exportNote). Это нельзя отменить.")
            }
            .alert("Встреча не удалилась", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(failure ?? "")
            }
    }

    /// Копию в папке выгрузки (например, инбоксе Obsidian) тоже удаляем, поэтому предупреждаем о ней.
    private var exportNote: String {
        TranscriptExporter.directory(from: UserDefaults.standard.string(forKey: "transcriptExportDir")) == nil
            ? "" : ", а также копия расшифровки в папке выгрузки"
    }

    private func delete() {
        do {
            try recorder.deleteMeeting(meeting.dir)
            onDeleted(meeting.dir)
        } catch {
            failure = error.localizedDescription
        }
    }
}

private struct PostprocessingActions: View {
    let dir: URL
    @ObservedObject var controller: PostprocessingController
    @ObservedObject var settings: PostprocessingSettings
    let transcribing: Bool
    let cost: PostprocessingCost?
    @Environment(\.openWindow) private var openWindow
    @State private var confirming = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Button("Улучшить текст…") { confirming = true }
                    .disabled(!settings.isConfigured || transcribing || controller.isBusy(dir))
                Button("Настройки…") { openWindow(id: "settings") }
                if controller.isBusy(dir) { ProgressView().controlSize(.small) }
            }
            switch controller.status(dir) {
            case .queued: Text("Обработка в очереди").foregroundStyle(.secondary)
            case .processing: Text("Обрабатываю через OpenRouter…").foregroundStyle(.secondary)
            case .done: Text("Отредактированная версия готова. Проверь исправленные имена и названия.").foregroundStyle(.secondary)
            case .failed(let message): Text(message).foregroundStyle(.red).textSelection(.enabled)
            case nil: EmptyView()
            }
            if let cost = controller.cost(dir) ?? cost {
                Text("Улучшение текста: \(cost.label)")
                    .foregroundStyle(.secondary)
                    .help("Стоимость всех попыток улучшения текста через OpenRouter.")
            }
        }
        .font(.callout)
        .confirmationDialog("Обработать встречу через OpenRouter?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Отправить и обработать") { controller.enqueue(dir) }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Текст реплик и подключённый словарь будут переданы OpenRouter и провайдеру модели \(settings.effectiveModel). Запросы оплачиваются с твоего счёта. Исходная расшифровка останется на месте.")
        }
    }
}
