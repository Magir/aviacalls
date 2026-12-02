import AviaCallsCore
import Combine
import Foundation

@MainActor
final class TranscriptionSettings: ObservableObject {
    @Published var mode: TranscriptionMode {
        didSet {
            guard mode != oldValue else { return }
            defaults.set(mode.rawValue, forKey: "transcriptionMode")
            onChange?()
        }
    }
    /// Модель для режима «На Mac». У кого Whisper уже скачан, после обновления остаётся он; новым — GigaAM.
    @Published var localModel: LocalModel {
        didSet {
            guard localModel != oldValue else { return }
            defaults.set(localModel.rawValue, forKey: "localModel")
            onChange?()
        }
    }
    @Published var model: String {
        didSet {
            guard model != oldValue else { return }
            defaults.set(model, forKey: "openRouterTranscriptionModel")
            onChange?()
        }
    }
    /// Пуст, пока каталог OpenRouter не загрузился.
    @Published private(set) var catalog: [OpenRouterTranscriptionModel] = []
    var onChange: (() -> Void)?
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        mode = defaults.string(forKey: "transcriptionMode").flatMap(TranscriptionMode.init(rawValue:)) ?? .local
        let stored = defaults.string(forKey: "localModel")
        let local = LocalModel(setting: stored, whisperInstalled: WhisperModel.isInstalled)
        // выбор по умолчанию запоминаем сразу: потом поставят вторую модель — он не перескочит
        if stored != local.rawValue { defaults.set(local.rawValue, forKey: "localModel") }
        localModel = local
        model = defaults.string(forKey: "openRouterTranscriptionModel")
            .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            ?? OpenRouterTranscriber.defaultModel
    }

    var modelOptions: [OpenRouterTranscriptionModel] {
        OpenRouterTranscriptionModel.options(catalog, selected: effectiveModel)
    }

    func loadCatalog() async {
        guard catalog.isEmpty, let (data, _) = try? await URLSession.shared.data(from: OpenRouterTranscriptionModel.catalog) else { return }
        catalog = (try? OpenRouterTranscriptionModel.decode(data)) ?? []
    }

    /// Пустое поле возвращает модель по умолчанию, не оставляя запись без расшифровки.
    var effectiveModel: String {
        let value = model.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? OpenRouterTranscriber.defaultModel : value
    }
}
