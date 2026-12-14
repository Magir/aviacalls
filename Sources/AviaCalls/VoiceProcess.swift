import Foundation

/// Диаризация в отдельном процессе (`AviaCalls --diarize <папка>`): sherpa-onnx работает в нативном коде, и его падение
/// или нехватка памяти в процессе приложения уронили бы запись идущей встречи. Дочерний процесс просто завершится
/// с ошибкой, а встреча соберётся по микрофонам.
enum VoiceProcess {
    struct Failed: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }

    static func run(dir: URL, timeout: Double) async throws {
        guard let executable = Bundle.main.executableURL else { throw Failed(reason: "не найден исполняемый файл приложения") }
        let process = Process()
        process.executableURL = executable
        process.arguments = ["--diarize", dir.path]
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = errors
        let started = Date()
        // читаем по ходу: заполненный канал остановил бы дочерний процесс до таймаута
        let output = Output()
        errors.fileHandleForReading.readabilityHandler = { output.append($0.availableData) }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                process.terminationHandler = { p in
                    errors.fileHandleForReading.readabilityHandler = nil
                    output.append(errors.fileHandleForReading.readDataToEndOfFile())
                    NSLog("VoiceProcess: %@", output.text.trimmingCharacters(in: .whitespacesAndNewlines))
                    if p.terminationReason == .exit && p.terminationStatus == 0 {
                        c.resume()
                    } else {
                        c.resume(throwing: Failed(reason: "диаризация завершилась с кодом \(p.terminationStatus) за \(Int(Date().timeIntervalSince(started))) с"))
                    }
                }
                do { try process.run() } catch { c.resume(throwing: error); return }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak process] in
                    if process?.isRunning == true { NSLog("VoiceProcess: не уложилась в %.0f с, останавливаю", timeout); process?.terminate() }
                }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }

    private final class Output: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        func append(_ d: Data) { lock.lock(); data.append(d); lock.unlock() }
        var text: String { lock.lock(); defer { lock.unlock() }; return String(decoding: data.suffix(16_384), as: UTF8.self) }
    }
}
