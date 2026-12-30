# PhotoCat

Native macOS Luminar Neo / Lightroom-style photo catalog and non-destructive RAW editor.

## Architecture

- **`CPhotoCatCore` (`Sources/CPhotoCatCore`)**: Pure C11 engine (zero C++).
  - Multi-threaded row-parallel pixel pipeline (`pthread`) with O(W·H) sliding-window separable blurs.
  - Open-source image libraries:
    - **LibRaw (`libraw_r`)**: RAW decoding (`.CR2`, `.CR3`, `.NEF`, `.ARW`, `.DNG`, `.RAF`, `.ORF`, `.RW2`, `.PEF`, etc.), embedded thumbnail extraction, EXIF metadata.
    - **libjpeg (`jpeg-turbo`)**, **libpng**, **libtiff**, **libheif** (HEIC/HEIF/AVIF), **libwebp**.
    - **LittleCMS2 (`lcms2`)**: ICC profile normalization to sRGB on import and conversion to sRGB / Display P3 / Adobe RGB on export.
    - **SQLite3**: Persistent catalog (`photos`, `albums`, `album_photos`, `presets`) with WAL mode and thumbnail caching.
  - Luminar Neo-class tools: Develop (+ 5-point RGB/R/G/B Tone Curves), Enhance (Accent, Sky Enhancer), Crop & Rotate, Structure, Color (+ 8-band HSL & Remove Color Cast), Black & White (8-channel mixer), Details (Small/Medium/Large + Sharpen), Denoise, Vignette (+ Inner Light), Relight, Atmosphere (Fog/Layered Fog/Mist/Haze), Golden Hour, Dramatic, Mystical & Glow (Orton effect), Mood (6 built-in 3D LUTs + `.cube` import with tetrahedral interpolation), Split Toning, Film Grain.
  - 24 built-in presets across 6 collections (`Essentials`, `Landscape`, `Cinematic`, `Film`, `Monochrome`, `Portrait`), custom preset saving, scene-based preset recommendation (`For Photo`), and `.pcpreset` JSON import/export.
- **`PhotoCatApp` (`Sources/PhotoCatApp`)**: Native macOS SwiftUI + AppKit dark studio UI (`Catalog | Presets | Edit` workflow, live preset thumbnails, Amount slider, interactive Before/After split, Crop overlay, Undo/Redo, Copy/Paste adjustments, Filmstrip, Export sheet, and Drag & Drop import).

## Requirements (macOS Apple Silicon / Homebrew)

```bash
brew install libraw little-cms2 libpng libtiff jpeg-turbo libheif webp sqlite
```

## Build, Test, Run

```bash
swift build
swift test
./scripts/build_app.sh
open build/PhotoCat.app
```

You can also click **Load Demo Photos** on the empty Catalog screen to generate 3 sample images immediately.

## Models and licences

Model files are not in this repository. [MODELS.md](MODELS.md) lists each one with its source and licence.
`./scripts/build_app.sh --open` builds the app without the files that forbid commercial use.

## Catalog backups

PhotoCat copies its catalog once a day and before every bulk clear or removal, and keeps the last 10 copies
in `~/Library/Application Support/PhotoCat/backups` (File > Show Catalog Backups). To restore one, quit the app,
delete `catalog.sqlite3-wal` and `catalog.sqlite3-shm`, and put the copy in place of `catalog.sqlite3`.

## Shortcuts

- `⌘I` / `⇧⌘I`: Import Photos / Folder
- `⌘E`: Export
- `⌘F`: Search and filter
- `⌘1` / `⌘2` / `⌘3`: Catalog / Presets / Edit
- `\`: Toggle Before / After Split Curtain
- `J`: Toggle Clipping Overlay
- `P` / `X` / `U` / `F`: Pick / Reject / Clear Flag / Favorite
- `0`–`5`: Star Rating
- `←` / `→`: Previous / Next Photo
- `⌘Z` / `⇧⌘Z`: Undo / Redo
- `⇧⌘C` / `⇧⌘V` / `⇧⌘R`: Copy / Paste / Reset Adjustments
