import CryptoKit
import Foundation

/// Модель из нескольких файлов, скачанных по зафиксированным адресам и проверенных по SHA-256.
/// Качает во временную папку и переносит на место целиком: оборванная загрузка не оставляет полуустановленную модель.
struct ModelPackage: Sendable {
    struct File: Sendable {
        let url: URL
        let name: String   // имя на диске
        let size: Int64
        let sha256: String
    }

    let folderName: String
    let files: [File]

    var folder: URL { WhisperModel.base.appendingPathComponent("models/\(folderName)") }
    func file(_ name: String) -> URL { folder.appendingPathComponent(name) }
    private var marker: URL { folder.appendingPathComponent(".installed") }
    private var staging: URL { folder.deletingLastPathComponent().appendingPathComponent("\(folderName).partial") }

    /// Метка ставится, только когда все файлы скачаны и суммы сошлись.
    var isInstalled: Bool { FileManager.default.fileExists(atPath: marker.path) }
    /// Когда модель поставили: по этой дате диаризация, упавшая раньше, пробует снова.
    var installedAt: Date? { (try? FileManager.default.attributesOfItem(atPath: marker.path))?[.modificationDate] as? Date }

    /// `progress`: доля скачанных байт 0…1.
    func install(progress: @escaping @Sendable (Double) -> Void) async throws {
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
            try await FileDownload.run(file.url, to: target) { bytes in
                let now = Int(Double(before + bytes) / total * 100)
                guard now != percent else { return }
                percent = now
                progress(Double(now) / 100)
            }
            guard try Self.sha256(target) == file.sha256 else { throw Corrupted(name: file.name) }
            done += file.size
        }
        try? fm.removeItem(at: folder)
        try fm.moveItem(at: staging, to: folder)
        try Data().write(to: marker)
        progress(1)
    }

    func remove() throws {
        removeLeftovers()
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        try FileManager.default.removeItem(at: folder)
    }

    /// Недокачанное после выхода посреди загрузки, которое иначе лежит до следующей установки.
    func removeLeftovers() { try? FileManager.default.removeItem(at: staging) }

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
