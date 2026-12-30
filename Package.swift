// swift-tools-version: 5.10
import PackageDescription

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
                    "-I/opt/homebrew/opt/libraw/include",
                    "-I/opt/homebrew/opt/little-cms2/include",
                    "-I/opt/homebrew/opt/libpng/include",
                    "-I/opt/homebrew/opt/libtiff/include",
                    "-I/opt/homebrew/opt/jpeg-turbo/include",
                    "-I/opt/homebrew/opt/libheif/include",
                    "-I/opt/homebrew/opt/webp/include",
                    "-I/opt/homebrew/opt/onnxruntime/include/onnxruntime",
                    "-I/opt/homebrew/opt/llama.cpp/include",
                    "-I/opt/homebrew/opt/ggml/include"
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
                    "-L/opt/homebrew/opt/libraw/lib", "-lraw_r",
                    "-L/opt/homebrew/opt/little-cms2/lib", "-llcms2",
                    "-L/opt/homebrew/opt/libpng/lib", "-lpng16",
                    "-L/opt/homebrew/opt/libtiff/lib", "-ltiff",
                    "-L/opt/homebrew/opt/jpeg-turbo/lib", "-ljpeg",
                    "-L/opt/homebrew/opt/webp/lib", "-lwebp", "-lwebpmux", "-lz",
                    "-L/opt/homebrew/opt/onnxruntime/lib", "-lonnxruntime",
                    "-L/opt/homebrew/opt/llama.cpp/lib", "-lllama", "-lmtmd",
                    "-L/opt/homebrew/opt/ggml/lib", "-lggml", "-lggml-base",
                    "-Xlinker", "-rpath", "-Xlinker", "/opt/homebrew/opt/webp/lib",
                    "-Xlinker", "-rpath", "-Xlinker", "/opt/homebrew/opt/onnxruntime/lib",
                    "-Xlinker", "-rpath", "-Xlinker", "/opt/homebrew/opt/llama.cpp/lib",
                    "-Xlinker", "-rpath", "-Xlinker", "/opt/homebrew/opt/ggml/lib",
                    "-Xlinker", "-rpath", "-Xlinker", "/opt/homebrew/lib"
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
