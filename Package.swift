// swift-tools-version: 5.10
import Foundation
import PackageDescription

let fm = FileManager.default
let brewPrefix: String = {
    if let env = ProcessInfo.processInfo.environment["HOMEBREW_PREFIX"], !env.isEmpty {
        return env
    }
    return fm.fileExists(atPath: "/opt/homebrew/opt") ? "/opt/homebrew" : "/usr/local"
}()

let package = Package(
    name: "PhotoCat",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "CPhotoCatCore", targets: ["CPhotoCatCore"]),
        .executable(name: "PhotoCatApp", targets: ["PhotoCatApp"])
    ],
    targets: [
        .target(
            name: "CPhotoCatCore",
            path: "Sources/CPhotoCatCore",
            exclude: ["portable"],
            publicHeadersPath: "include",
            cSettings: [
                .unsafeFlags([
                    "-std=c11",
                    "-O3",
                    "-fno-math-errno",
                    "-fno-trapping-math",
                    "-Wall",
                    "-Wextra",
                    "-Wno-unused-parameter",
                    "-I\(brewPrefix)/opt/libraw/include",
                    "-I\(brewPrefix)/opt/little-cms2/include",
                    "-I\(brewPrefix)/opt/libpng/include",
                    "-I\(brewPrefix)/opt/libtiff/include",
                    "-I\(brewPrefix)/opt/jpeg-turbo/include",
                    "-I\(brewPrefix)/opt/libheif/include",
                    "-I\(brewPrefix)/opt/webp/include",
                    "-I\(brewPrefix)/opt/onnxruntime/include/onnxruntime",
                    "-I\(brewPrefix)/opt/llama.cpp/include",
                    "-I\(brewPrefix)/opt/ggml/include"
                ])
            ],
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedLibrary("m"),
                .linkedLibrary("c++"),
                .linkedFramework("ImageIO"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreFoundation"),
                .linkedFramework("Foundation"),
                .linkedFramework("Metal"),
                .linkedFramework("MetalPerformanceShaders"),
                .unsafeFlags([
                    "-L\(brewPrefix)/opt/libraw/lib", "-lraw_r",
                    "-L\(brewPrefix)/opt/little-cms2/lib", "-llcms2",
                    "-L\(brewPrefix)/opt/libpng/lib", "-lpng16",
                    "-L\(brewPrefix)/opt/libtiff/lib", "-ltiff",
                    "-L\(brewPrefix)/opt/jpeg-turbo/lib", "-ljpeg",
                    "-L\(brewPrefix)/opt/webp/lib", "-lwebp", "-lwebpmux", "-lz",
                    "-L\(brewPrefix)/opt/onnxruntime/lib", "-lonnxruntime",
                    "-L\(brewPrefix)/opt/llama.cpp/lib", "-lllama", "-lmtmd",
                    "-L\(brewPrefix)/opt/ggml/lib", "-lggml", "-lggml-base",
                    "-Xlinker", "-rpath", "-Xlinker", "\(brewPrefix)/opt/webp/lib",
                    "-Xlinker", "-rpath", "-Xlinker", "\(brewPrefix)/opt/onnxruntime/lib",
                    "-Xlinker", "-rpath", "-Xlinker", "\(brewPrefix)/opt/llama.cpp/lib",
                    "-Xlinker", "-rpath", "-Xlinker", "\(brewPrefix)/opt/ggml/lib",
                    "-Xlinker", "-rpath", "-Xlinker", "\(brewPrefix)/lib"
                ])
            ]
        ),
        .executableTarget(
            name: "PhotoCatApp",
            dependencies: ["CPhotoCatCore"],
            path: "Sources/PhotoCatApp"
        ),
        .testTarget(
            name: "PhotoCatCoreTests",
            dependencies: ["CPhotoCatCore"],
            path: "Tests/PhotoCatCoreTests"
        ),
        .testTarget(
            name: "PhotoCatSystemTests",
            dependencies: ["CPhotoCatCore", "PhotoCatApp"],
            path: "Tests/PhotoCatSystemTests"
        )
    ]
)
