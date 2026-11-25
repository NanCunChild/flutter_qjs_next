// swift-tools-version: 5.9
import PackageDescription
import Foundation

// Keep this in the manifest: Flutter's primary Apple build uses SwiftPM and
// does not evaluate the CocoaPods specification.
let customCodecHeader: String? = {
    guard let rawPath = ProcessInfo.processInfo.environment["FLUTTER_QJS_CUSTOM_CODEC_HEADER"],
          !rawPath.isEmpty else {
        return nil
    }
    let packageDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    let path = URL(fileURLWithPath: rawPath, relativeTo: packageDirectory).standardizedFileURL.path
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
          !isDirectory.boolValue else {
        fatalError("FLUTTER_QJS_CUSTOM_CODEC_HEADER must name an existing file: \(path)")
    }
    guard path.rangeOfCharacter(from: CharacterSet(charactersIn: "\";\r\n")) == nil else {
        fatalError("FLUTTER_QJS_CUSTOM_CODEC_HEADER contains unsupported characters")
    }
    return "\"\(path)\""
}()
let customCodecCSettings: [CSetting] = customCodecHeader.map {
    [.define("QJS_CUSTOM_CODEC_HEADER", to: $0)]
} ?? []
let customCodecCxxSettings: [CXXSetting] = customCodecHeader.map {
    [.define("QJS_CUSTOM_CODEC_HEADER", to: $0)]
} ?? []

let package = Package(
    name: "flutter_qjs_next",
    platforms: [
        .macOS("10.14"),
    ],
    products: [
        .library(name: "flutter-qjs-next", targets: ["flutter_qjs_next"])
    ],
    dependencies: [
        .package(name: "FlutterFramework", path: "../FlutterFramework"),
    ],
    targets: [
        .target(
            name: "flutter_qjs_next",
            dependencies: [
                .product(name: "FlutterFramework", package: "FlutterFramework"),
            ],
            path: "Sources/flutter_qjs_next",
            exclude: [
                // Avoid macOS case-insensitive FS: VERSION collides with C++ <version>
                "quickjs/VERSION.txt",
            ],
            publicHeadersPath: "include",
            cSettings: [
                .headerSearchPath("."),
                .headerSearchPath("quickjs"),
                .define("CONFIG_VERSION", to: "\"2026-06-04\""),
                .define("DUMP_LEAKS", to: "1", .when(configuration: .debug)),
            ] + customCodecCSettings,
            cxxSettings: [
                .headerSearchPath("."),
                .headerSearchPath("quickjs"),
                .define("CONFIG_VERSION", to: "\"2026-06-04\""),
                .define("DUMP_LEAKS", to: "1", .when(configuration: .debug)),
            ] + customCodecCxxSettings,
            linkerSettings: [
                .linkedLibrary("c++"),
            ]
        )
    ],
    cxxLanguageStandard: .cxx17
)
