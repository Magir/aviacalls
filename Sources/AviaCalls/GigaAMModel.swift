import CryptoKit
import Foundation

/// GigaAM v4 (голова e2e: пунктуация, регистр, цифры) в формате sherpa-onnx. Четыре файла с Hugging Face
/// на зафиксированном коммите: архив из релиза k2-fsa перезаливают под тем же именем, и сумма перестала бы сходиться.
enum GigaAMModel {
    static let downloadSize = "250 МБ"
    private static let source = "https://huggingface.co/csukuangfj/sherpa-onnx-nemo-transducer-punct-giga-am-v4-ru-en-2026-11-28/resolve/963201ca6ea635f0c37efa8b1d1ab62f9b47cdb1/"
    private static let files: [(name: String, size: Int64, sha256: String)] = [
        ("tokens.txt", 9982, "4af4f59269ff664ea6a55838b12fa0cb5e07bd5e019202b4d38b3fbc9275e923"),
        ("decoder.onnx", 4600143, "af4b2b18119edd8886f7f1707e425fdf6d33b04fecee10694946c097b75073d2"),
        ("joiner.onnx", 2712927, "5dd00da87105cefba92ee239a04d6e1fdb8b22c3e8240223aa435da732828aee"),
        ("encoder.int8.onnx", 240077125, "fb46dc31e87e4984dae9a2505dceb2cb9bf7b45dc12992dd09425dc0a773ce9d"),
    ]

    static var folder: URL { WhisperModel.base.appendingPathComponent("models/gigaam-v4") }
    static func file(_ name: String) -> URL { folder.appendingPathComponent(name) }
    private static var marker: URL { folder.appendingPathComponent(".installed") }
    private static var staging: URL { folder.deletingLastPathComponent().appendingPathComponent("gigaam-v4.partial") }

    /// Метка ставится, только когда все файлы скачаны и суммы сошлись.
    static var isInstalled: Bool { FileManager.default.fileExists(atPath: marker.path) }

    /// Качает во временную папку и переносит на место целиком: оборванная загрузка не оставляет полуустановленную модель.
    /// `progress`: доля скачанных байт 0…1.
    static func install(progress: @escaping @Sendable (Double) -> Void) async throws {
        let fm = FileManager.default
        removeLeftovers()   // хвост прошлой оборванной загрузки
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        let total = Double(files.reduce(0) { $0 + $1.size })
        var done: Int64 = 0
        var percent = -1   // URLSession сообщает о каждом куске; наружу — только смену процента
        for file in files {
            let target = staging.appendingPathComponent(file.name)
            let before = done
            try await FileDownload.run(URL(string: source + file.name)!, to: target) { bytes in
                let now = Int(Double(before + bytes) / total * 100)
                guard now != percent else { return }
                percent = now
                progress(Double(now) / 100)
            }
            guard try sha256(target) == file.sha256 else { throw Corrupted(name: file.name) }
            done += file.size
        }
        try? fm.removeItem(at: folder)
        try fm.moveItem(at: staging, to: folder)
        try Data().write(to: marker)
        progress(1)
    }

    static func remove() throws {
        removeLeftovers()
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        try FileManager.default.removeItem(at: folder)
    }

    /// Недокачанное после выхода посреди загрузки: до 250 МБ, которые иначе лежат до следующей установки.
    static func removeLeftovers() { try? FileManager.default.removeItem(at: staging) }

    private static func sha256(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty { hash.update(data: data) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    struct Corrupted: LocalizedError {
        let name: String
        var errorDescription: String? { "файл \(name) скачался с ошибкой, повтори установку" }
    }
}

/// Один файл через URLSession с прогрессом по байтам: async-вариант download прогресс не сообщает.
private final class FileDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destination: URL
    private let onBytes: (Int64) -> Void
    private var continuation: CheckedContinuation<Void, Error>?
    private var failure: Error?

    private init(destination: URL, onBytes: @escaping (Int64) -> Void) {
        self.destination = destination
        self.onBytes = onBytes
    }

    static func run(_ url: URL, to destination: URL, onBytes: @escaping (Int64) -> Void) async throws {
        let delegate = FileDownload(destination: destination, onBytes: onBytes)
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.downloadTask(with: url)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                delegate.continuation = c
                task.resume()
            }
        } onCancel: { task.cancel() }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite _: Int64) {
        onBytes(totalBytesWritten)
    }

    /// Временный файл живёт только до выхода из этого метода: переносим сразу.
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, http.statusCode != 200 {
            failure = URLError(.badServerResponse, userInfo: [NSLocalizedDescriptionKey: "\(destination.lastPathComponent): HTTP \(http.statusCode)"])
            return
        }
        do { try FileManager.default.moveItem(at: location, to: destination) } catch { failure = error }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = error ?? failure { continuation?.resume(throwing: error) } else { continuation?.resume() }
        continuation = nil
    }
}
