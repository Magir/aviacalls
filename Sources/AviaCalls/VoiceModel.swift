import Foundation

/// Модели различения голосов в дорожке Zoom (диаризация) в формате sherpa-onnx, с Hugging Face на зафиксированных коммитах:
/// - сегментация pyannote segmentation-3.0, лицензия MIT;
/// - эмбеддинги голоса WeSpeaker ResNet34-LM, обучена на VoxCeleb, лицензия CC BY 4.0.
enum VoiceModel {
    static let downloadSize = "32 МБ"
    static let package = ModelPackage(folderName: "voices", files: [
        ModelPackage.File(url: URL(string: "https://huggingface.co/csukuangfj/sherpa-onnx-pyannote-segmentation-3-0/resolve/9403a6902bb58e3d5ae8c7e77c3422de279db2e0/model.onnx")!,
                          name: "segmentation.onnx", size: 5992913,
                          sha256: "220ad67ca923bef2fa91f2390c786097bf305bceb5e261d4af67b38e938e1079"),
        ModelPackage.File(url: URL(string: "https://huggingface.co/csukuangfj/speaker-embedding-models/resolve/7829dca2f727a909e19d85983779c16db91a8f98/wespeaker_en_voxceleb_resnet34_LM.onnx")!,
                          name: "embedding.onnx", size: 26530589,
                          sha256: "ce2c5db3fb2c438f1d58de35577c951bc27ea0d41ef74968de4a480a1a59e39b"),
    ])

    static var isInstalled: Bool { package.isInstalled }
    static var segmentation: URL { package.file("segmentation.onnx") }
    static var embedding: URL { package.file("embedding.onnx") }
}
