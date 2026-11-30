import AviaCallsCore
import Foundation

/// Файлы каждой модели на диске: название, размер, установка и удаление.
extension LocalModel {
    var title: String {
        switch self {
        case .whisper: "Whisper large-v3-turbo"
        case .gigaam: "GigaAM v4"
        }
    }

    var downloadSize: String {
        switch self {
        case .whisper: WhisperModel.downloadSize
        case .gigaam: GigaAMModel.downloadSize
        }
    }

    var isInstalled: Bool {
        switch self {
        case .whisper: WhisperModel.isInstalled
        case .gigaam: GigaAMModel.isInstalled
        }
    }

    func install(progress: @escaping @Sendable (Double) -> Void) async throws {
        switch self {
        case .whisper: try await WhisperModel.install(progress: progress)
        case .gigaam: try await GigaAMModel.install(progress: progress)
        }
    }

    func remove() throws {
        switch self {
        case .whisper: try WhisperModel.remove()
        case .gigaam: try GigaAMModel.remove()
        }
    }
}
