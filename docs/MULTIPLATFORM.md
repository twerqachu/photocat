# Multiplatform Support & Build Guide

PhotoCat splits cleanly into two layers:

- **`CPhotoCatCore`** (`Sources/CPhotoCatCore/`): pure C11 library (zero C++ in core code) handling RAW decoding, color management, non-destructive editing, two-phase masks, Auto Multi-Layer zone solver, single-RAW Smart HDR Fusion (Mertens Laplacian Pyramid), lens profiles, XMP sidecars, vectorscope, and SQLite3 catalog storage. Builds and passes smoke tests natively on **macOS**, **Linux**, and **Windows**.
- **`PhotoCatApp`** (`Sources/PhotoCatApp/`): native macOS SwiftUI + AppKit studio interface with Metal GPU compute shaders, CoreML/ONNX Runtime AI, and native `llama.cpp` + `libmtmd` VLM integration.

## Platform Matrix

| Platform | Target | Build System | GPU / AI Backend | Artifact |
|---|---|---|---|---|
| **macOS 14+ (arm64)** | Full `PhotoCat.app` + `CPhotoCatCore` | SwiftPM (`Package.swift`) | Metal (16 compute kernels) + CoreML/ONNX + `llama.cpp` Metal | `PhotoCat-<ver>-macos-arm64.dmg` / `.zip` |
| **macOS 14+ (x86_64)** | Full `PhotoCat.app` + `CPhotoCatCore` | SwiftPM (`HOMEBREW_PREFIX=/usr/local`) | Metal + ONNX Runtime CPU | Build from source |
| **Linux (x86_64)** | `libphotocat_core.a` + `photocat_core_smoke` | CMake + Ninja (`CMakeLists.txt`) | Portable multi-threaded C11 (`pthread`) | `CPhotoCatCore-<ver>-linux-x86_64.tar.gz` |
| **Windows (x64, MSYS2 UCRT64)** | `libphotocat_core.a` + `photocat_core_smoke.exe` | CMake + Ninja (`CMakeLists.txt`) | Portable multi-threaded C11 (`pthread`) | `CPhotoCatCore-<ver>-windows-x64.zip` |

## Building on Each Platform

### macOS (Apple Silicon or Intel)

```bash
brew install libraw little-cms2 libpng libtiff jpeg-turbo libheif webp onnxruntime llama.cpp

swift build
swift test

# Portable app bundle with bundled Homebrew dylibs (no external brew deps needed at runtime)
./scripts/build_app.sh --open --bundle-dylibs
open build/PhotoCat.app
```

> `Package.swift` resolves `HOMEBREW_PREFIX` automatically (`/opt/homebrew` on Apple Silicon, `/usr/local` on Intel).

### Linux (Ubuntu / Debian)

```bash
sudo apt-get update
sudo apt-get install -y --no-install-recommends \
  cmake ninja-build pkg-config \
  libraw-dev liblcms2-dev libpng-dev libtiff-dev \
  libjpeg-turbo8-dev libwebp-dev libheif-dev \
  libsqlite3-dev zlib1g-dev

cmake -S . -B build-linux -G Ninja -DCMAKE_BUILD_TYPE=Release
cmake --build build-linux
ctest --test-dir build-linux --output-on-failure
```

### Windows (MSYS2 UCRT64)

```bash
pacman -S --needed \
  mingw-w64-ucrt-x86_64-gcc \
  mingw-w64-ucrt-x86_64-cmake \
  mingw-w64-ucrt-x86_64-ninja \
  mingw-w64-ucrt-x86_64-pkgconf \
  mingw-w64-ucrt-x86_64-libraw \
  mingw-w64-ucrt-x86_64-lcms2 \
  mingw-w64-ucrt-x86_64-libpng \
  mingw-w64-ucrt-x86_64-libtiff \
  mingw-w64-ucrt-x86_64-libjpeg-turbo \
  mingw-w64-ucrt-x86_64-libwebp \
  mingw-w64-ucrt-x86_64-libheif \
  mingw-w64-ucrt-x86_64-sqlite3 \
  mingw-w64-ucrt-x86_64-dlfcn

cmake -S . -B build-win -G Ninja -DCMAKE_BUILD_TYPE=Release
cmake --build build-win
ctest --test-dir build-win --output-on-failure
```

## Embedding `CPhotoCatCore` in C / C++ / Rust / Python

Portable CMake builds link `Sources/CPhotoCatCore/portable/{pc_gpu_stub,pc_ai_stub,pc_vlm_stub}.c` automatically when Metal/ONNX/VLM are disabled.

```c
#include "photocat_core.h"

pc_image_t *src = NULL, *dst = NULL;
if (pc_image_load("sample.arw", 2400, 0, &src) == PC_OK) {
    pc_edit_params_t params;
    pc_edit_params_default(&params);
    params.enabled_tools |= PC_TOOL_DEVELOP | PC_TOOL_CALIBRATION;
    params.exposure = 0.35f;
    params.highlights = -28.0f;
    params.cal_blue_hue = -12.0f;

    if (pc_process_image(src, &params, 1, &dst) == PC_OK) {
        pc_export_options_t opt = { PC_EXPORT_JPEG, 92, 8, PC_RESIZE_NONE, 0, PC_CS_SRGB };
        pc_image_export(dst, "out.jpg", &opt);
        pc_image_free(dst);
    }
    pc_image_free(src);
}
```

## Release Artifacts & Checksums

Pushing a SemVer tag (`git tag v1.0.0 && git push origin v1.0.0`) triggers `.github/workflows/release.yml`:

- `PhotoCat-<version>-macos-arm64.dmg` — signed ad-hoc app image with bundled dylibs
- `PhotoCat-<version>-macos-arm64.zip` — compressed `PhotoCat.app`
- `CPhotoCatCore-<version>-linux-x86_64.tar.gz` — `libphotocat_core.a`, `photocat_core.h`, smoke test
- `CPhotoCatCore-<version>-windows-x64.zip` — `libphotocat_core.a`, `photocat_core.h`, `photocat_core_smoke.exe`
- `SHA256SUMS.txt` — SHA-256 verification checksums for every file
