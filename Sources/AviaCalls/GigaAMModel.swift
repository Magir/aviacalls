import Foundation

/// GigaAM v4 (голова e2e: пунктуация, регистр, цифры) в формате sherpa-onnx. Четыре файла с Hugging Face
/// на зафиксированном коммите: архив из релиза k2-fsa перезаливают под тем же именем, и сумма перестала бы сходиться.
enum GigaAMModel {
    static let downloadSize = "250 МБ"
    private static let source = "https://huggingface.co/csukuangfj/sherpa-onnx-nemo-transducer-punct-giga-am-v4-ru-en-2026-11-28/resolve/963201ca6ea635f0c37efa8b1d1ab62f9b47cdb1/"
    static let package = ModelPackage(folderName: "gigaam-v4", files: [
        ("tokens.txt", 9982, "4af4f59269ff664ea6a55838b12fa0cb5e07bd5e019202b4d38b3fbc9275e923"),
        ("decoder.onnx", 4600143, "af4b2b18119edd8886f7f1707e425fdf6d33b04fecee10694946c097b75073d2"),
        ("joiner.onnx", 2712927, "5dd00da87105cefba92ee239a04d6e1fdb8b22c3e8240223aa435da732828aee"),
        ("encoder.int8.onnx", 240077125, "fb46dc31e87e4984dae9a2505dceb2cb9bf7b45dc12992dd09425dc0a773ce9d"),
    ].map { ModelPackage.File(url: URL(string: source + $0.0)!, name: $0.0, size: $0.1, sha256: $0.2) })

    static var folder: URL { package.folder }
    static func file(_ name: String) -> URL { package.file(name) }
    static var isInstalled: Bool { package.isInstalled }
    static func install(progress: @escaping @Sendable (Double) -> Void) async throws { try await package.install(progress: progress) }
    static func remove() throws { try package.remove() }
    /// Недокачанное после выхода посреди загрузки: до 250 МБ, которые иначе лежат до следующей установки.
    static func removeLeftovers() { package.removeLeftovers() }
}
