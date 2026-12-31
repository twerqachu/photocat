<div align="center">

<img src="docs/images/logo.png" alt="PhotoCat" width="156" />

# PhotoCat

**Native, local-first photo catalog and non-destructive RAW editor powered by a portable C11 + Metal GPU core.**

[![CI](https://github.com/twerqachu/photocat/actions/workflows/ci.yml/badge.svg)](https://github.com/twerqachu/photocat/actions/workflows/ci.yml)
[![Release](https://github.com/twerqachu/photocat/actions/workflows/release.yml/badge.svg)](https://github.com/twerqachu/photocat/releases)
[![Metal GPU](https://img.shields.io/badge/GPU-Metal%2016%20Kernels-E8A84A)](docs/MULTIPLATFORM.md)
<br />
[![macOS 14+](https://img.shields.io/badge/macOS-14%2B%20Apple%20Silicon%20%2F%20Intel-111318?logo=apple&logoColor=white)](docs/MULTIPLATFORM.md)
[![Linux C11](https://img.shields.io/badge/Linux-x86__64%20C11%20Core-111318?logo=linux&logoColor=white)](docs/MULTIPLATFORM.md)
[![Windows C11](https://img.shields.io/badge/Windows-x64%20MSYS2%20UCRT64-111318?logo=windows&logoColor=0078D4)](docs/MULTIPLATFORM.md)

</div>

<p align="center">
  <img src="docs/images/edit-studio.jpg" alt="PhotoCat Edit Studio" width="100%" />
</p>

---

## Why PhotoCat

PhotoCat combines Lightroom-class color tools, Capture One-style ergonomics, and local offline AI inside a fast native codebase — **zero Python runtime, zero cloud lock-in, zero subscriptions**.

- **Non-Destructive C11 Pipeline**: 16-bit linear LibRaw decoding (`.ARW`, `.CR2`, `.CR3`, `.NEF`, `.DNG`, `.RAF`, `.ORF`, `.RW2`, `.PEF`), ICC color management (`LittleCMS2`), HEIC/AVIF/WebP/TIFF/PNG/JPEG I/O, and 16 Metal compute kernels (`~4.2×` faster than multi-threaded CPU).
- **Two-Phase Masking Engine, Auto Layers & Smart HDR**: Stack up to **10 masks** per frame — Brush, Linear, Radial, Luminance Range (with edge-aware base luma), Color Range, **AI Subject** (`VNGenerateForegroundInstanceMaskRequest`), top-connected **AI Sky**, and **AI Depth** (`Depth Anything V2 Small`). Exposure, Highlights, Shadows, Temperature, and Tint run in **Linear Stage 1.5** before filmic rolloff (real RAW highlight recovery & clean shadow lift); Contrast, Whites, Blacks, Dehaze, Structure, Sharpen, Denoise, Saturation, and Vibrance run in **Display Stage 2** on Metal GPU. Includes guided-filter edge refinement (halo-free), **Auto Multi-Layer** (`Sky`, `Subject`, `Background`, `Shadows`, `Highlights`, `Light Sculpt`), and single-RAW **Smart HDR Fusion** (Mertens Laplacian Pyramid Exposure Fusion).
- **Color, Calibration & Scopes**: Camera Calibration (`Shadow Tint` + RGB Primaries Hue/Sat), **Point Color** (4 selective HSL slots with eyedropper), **BT.709 circular Vectorscope** with 123° skin-tone I-line (`Hist | Scope`), 5-point RGB/R/G/B Tone Curves, 8-band HSL, Split Toning, and `.cube` 3D LUT tetrahedral interpolation.
- **Local Offline AI**: **AI Retouch** (AdaInt / SepLUT / RSFNet), **AI Lens Blur / Bokeh** (Depth Anything V2 + golden-angle disk bokeh + foreground leak protection), **GenErase** (`LaMa ONNX`), **AI Denoise** (`SCUNet-PSNR ONNX`), **AI Super Resolution** (`Real-ESRGAN x4v3 ONNX` `2×`/`4×`), **GeoCLIP** offline geolocation, **LAION Aesthetic V2** scoring, and a native C11 **Qwen3.5-4B** VLM multi-layer director via `llama.cpp` + `libmtmd` + Metal (emits per-zone masks and `hdr_fusion` from zone telemetry).
- **Pro Catalog & Interop**: SQLite3 WAL catalog, **Virtual Copies** (`UNIQUE(path, copy_name)`), **XMP Sidecars** (pure C11 read/write compatible with Lightroom & Capture One), **Auto Lens Profiles** (built-in table + C11 `lensfun` XML scanner), **HDR / EDR** display (`wantsExtendedDynamicRangeContent`) & `HEIC HDR` export, daily rolling backups.
- **Built for Speed**: Capture One-style **Speed Edit** (`E/W/T/K/S/V/H/D` + canvas drag), unified hardware `keyCode` shortcuts (works across keyboard layouts), instant `⌘`-hold shortcut overlay, `⌘C`/`⌘V` batch style paste, and haptic feedback.

---

## Landscape Showcase

All screenshots below are rendered with **4 real Sony 61MP landscape frames** (zero people) inside an isolated temporary catalog via `PHOTOCAT_GENERATE_SCREENSHOTS=1`.

### Catalog Grid, AI Smart Collections & Virtual Copies

<p align="center">
  <img src="docs/images/catalog-grid.png" alt="PhotoCat Catalog Grid" width="100%" />
</p>

*4 landscape frames (`shasta_alpenglow.jpg`, `trestle_bridge.jpg`, `burney_falls.jpg`, `shasta_blue.jpg`) + 1 Virtual Copy (`B&W Edit` sharing the source file with independent edits), edited thumbnails, ratings, Pick flags, AI Smart sidebar, and live histogram.*

### Live C11 / Metal / ONNX Pipeline Outputs

<p align="center">
  <img src="docs/images/pipeline-showcase.jpg" alt="PhotoCat Pipeline Showcase" width="100%" />
</p>

| Quadrant | Photo | Engine Output |
|---|---|---|
| **Top-Left** | `shasta_alpenglow.jpg` | Before / After Split — Develop + **Smart HDR Fusion** + Golden Hour + Camera Calibration |
| **Top-Right** | `trestle_bridge.jpg` | **AI Lens Blur** + live `Depth Anything V2 Small` depth map inset |
| **Bottom-Left** | `burney_falls.jpg` | **Local Masking Engine & Auto Layers** — Linear Stage 1.5 + Guided Edges + red overlay |
| **Bottom-Right** | `shasta_blue.jpg` | **Point Color** selective sky shift + live **BT.709 Vectorscope** (123° skin I-line) |

---

## Multiplatform Architecture

`CPhotoCatCore` is a standalone, portable C11 engine with zero platform lock-in. On macOS it pairs with SwiftUI/AppKit, Metal GPU shaders, ONNX Runtime, and `llama.cpp`. On Linux and Windows it compiles cleanly via CMake with portable multi-threaded C11 fallbacks.

```mermaid
flowchart TB
    CORE["CPhotoCatCore (Portable C11)\nLibRaw · LittleCMS2 · SQLite3 · Masks · Lens · XMP · Vectorscope"]
    MAC["macOS 14+ (arm64 / x86_64)\nPhotoCatApp (SwiftUI/AppKit)\nMetal GPU · CoreML/ONNX · llama.cpp VLM"]
    LIN["Linux (x86_64)\nlibphotocat_core.a\nCMake + Ninja + pthread"]
    WIN["Windows (x64 · MSYS2 UCRT64)\nlibphotocat_core.a\nCMake + Ninja + pthread"]

    CORE --> MAC
    CORE --> LIN
    CORE --> WIN
```

| Platform | Target | Status |
|---|---|---|
| **macOS 14+ (Apple Silicon)** | Full `PhotoCat.app` + Metal GPU + ONNX + VLM | [![CI](https://github.com/twerqachu/photocat/actions/workflows/ci.yml/badge.svg)](https://github.com/twerqachu/photocat/actions/workflows/ci.yml) |
| **macOS 14+ (Intel)** | Full `PhotoCat.app` (`HOMEBREW_PREFIX=/usr/local`) | Source build |
| **Linux (x86_64)** | `CPhotoCatCore` static library + smoke suite | Tested in CI |
| **Windows (x64 · MSYS2)** | `CPhotoCatCore` static library + smoke suite | Tested in CI |

See **[docs/MULTIPLATFORM.md](docs/MULTIPLATFORM.md)** for full build and embedding instructions.

---

## Performance (Apple M2 Pro)

Measured directly via `swift test` in this repository:

| Benchmark | Result |
|---|---|
| `2200×1467` heavy pipeline (Metal GPU vs CPU) | **`115.5 ms`** GPU vs `490.9 ms` CPU (**`4.25×`** speedup) |
| `860px` heavy 10-tool preview | **`31.1 ms`** |
| `860px` Develop-only preview | **`5.7 ms`** |
| AI Retouch cached mask re-blend (8 models) | **`7.3 – 9.2 ms`** |
| 61MP Sony `.ARW` zoom ROI process | **`3.6 – 14.4 ms`** |
| `Depth Anything V2` + `Real-ESRGAN` + `SCUNet` + `LaMa` suite | **`5.8 s`** end-to-end |

---

## Quick Start

### Prebuilt Releases

Download ad-hoc signed binaries and checksums from [GitHub Releases](https://github.com/twerqachu/photocat/releases):
- `PhotoCat-<version>-macos-arm64.dmg` / `.zip` (bundled dylibs, no Homebrew needed at runtime). Needs **macOS 15+**: the bundled Homebrew libraries are built on macOS 15. On macOS 14, build from source.
- `CPhotoCatCore-<version>-linux-x86_64.tar.gz`
- `CPhotoCatCore-<version>-windows-x64.zip`

The app is not notarised by Apple, so macOS blocks the first launch: open **System Settings → Privacy & Security** and press **Open Anyway**.

AI model weights are **not** in the download; features without their model stay off. [MODELS.md](MODELS.md) lists each file, its source and the folder to put it in. Licences of the bundled libraries are in `PhotoCat.app/Contents/Resources/ThirdPartyLicenses`.

### Build on macOS

```bash
brew install libraw little-cms2 libpng libtiff jpeg-turbo libheif webp onnxruntime llama.cpp

swift build
swift test

# Self-contained portable app bundle (excludes non-commercial models)
./scripts/build_app.sh --open --bundle-dylibs
open build/PhotoCat.app
```

### Build `CPhotoCatCore` on Linux / Windows

```bash
cmake -S . -B build-core -G Ninja -DCMAKE_BUILD_TYPE=Release
cmake --build build-core
ctest --test-dir build-core --output-on-failure
```

---

## Keyboard Shortcuts & Speed Edit

Hold **`⌘`** inside the app to highlight shortcuts directly on the toolbar and panels.

| Key | Action | Key | Action |
|---|---|---|---|
| `⌘1` / `⌘2` | Catalog / Edit workspace | `P` / `X` / `U` / `F` | Pick / Reject / Clear Flag / Favorite |
| `⌘I` / `⇧⌘I` | Import Photos / Folder | `0` – `5` | Star Rating |
| `⌘E` | Export (`JPEG` / `PNG` / `TIFF` / `WebP` / `HEIC HDR`) | `←` / `→` | Previous / Next Photo |
| `⌘Z` / `⇧⌘Z` | Undo / Redo | `\` | Before / After Split Curtain |
| `⌘C` / `⌘V` | Copy / Paste Style (multi-select supported) | `J` | Highlight / Shadow Clipping Overlay |
| `⌘'` | Create Virtual Copy | `⌘A` | Select All Photos |

**Speed Edit (hold key + drag horizontally on canvas):**
`E` Exposure · `W` Temperature · `T` Tint · `K` Contrast · `S` Saturation · `V` Vibrance · `H` Highlights · `D` Shadows

---

## CI & Automated Releases

- **[`.github/workflows/ci.yml`](.github/workflows/ci.yml)**: Runs on every push/PR to `main` across **macOS 15 (arm64)** (`swift build`, `swift test`, portable `--bundle-dylibs` verification), **Linux (x86_64)** (CMake + `ctest`), and **Windows (x64 MSYS2 UCRT64)** (CMake + `ctest`).
- **[`.github/workflows/release.yml`](.github/workflows/release.yml)**: Push any SemVer tag to ship multiplatform artifacts with SHA-256 checksums:

```bash
git tag v1.0.0
git push origin v1.0.0
```

---

## Documentation

- **[MODELS.md](MODELS.md)** — AI model catalogue, runtime paths, and licence matrix (`--open` build policy)
- **[docs/MULTIPLATFORM.md](docs/MULTIPLATFORM.md)** — macOS / Linux / Windows build & C embedding guide
- **[TODO.md](TODO.md)** — Competitive analysis and roadmap (Sony Wi-Fi FTP → UGREEN NAS → Google Drive / Photos sync plugins, Sky Replacement AI, Retina proxy upgrade)
