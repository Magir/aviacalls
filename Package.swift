// swift-tools-version:6.0
import Foundation
import PackageDescription

// Библиотеки sherpa-onnx (локальная GigaAM) качает scripts/fetch-sherpa-onnx.sh, в .app их кладёт Makefile.
let sherpaLib = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Vendor/sherpa-onnx/lib").path

let package = Package(
    name: "AviaCalls",
    platforms: [.macOS("14.4")],
    dependencies: [
        .package(url: "https://github.com/argmaxinc/WhisperKit.git", from: "0.9.0"),
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.8.1"),
    ],
    targets: [
        .target(name: "AviaCallsCore", swiftSettings: [.swiftLanguageMode(.v5)]),
        .systemLibrary(name: "CSherpaOnnx", path: "Sources/CSherpaOnnx"),
        .executableTarget(name: "AviaCalls",
                          dependencies: ["AviaCallsCore", "CSherpaOnnx", .product(name: "WhisperKit", package: "WhisperKit"), .product(name: "Sparkle", package: "Sparkle")],
                          swiftSettings: [.swiftLanguageMode(.v5)],
                          // Sparkle.framework и dylib sherpa-onnx лежат внутри .app, см. Makefile;
                          // голый debug-бинарник находит sherpa-onnx в Vendor
                          linkerSettings: [.unsafeFlags(["-L", sherpaLib, "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
                                           .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", sherpaLib], .when(configuration: .debug))]),
        .testTarget(name: "AviaCallsCoreTests", dependencies: ["AviaCallsCore"],
                    resources: [.copy("Fixtures")], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
