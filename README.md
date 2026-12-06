# RawLab

RawLab is a native macOS (14+) Lightroom-style RAW photo editor MVP written in Swift and SwiftUI, targeting Canon EOS R6-family `.CR3` files as well as other RAW formats (`.cr2`, `.dng`, `.nef`, `.arw`, `.raf`, `.orf`, `.rw2`) and standard image formats (`.jpg`, `.heic`, `.tiff`, `.png`).

## Requirements

- macOS 14.0+ (Sonoma or newer)
- Swift 6 toolchain (Xcode 16+ or Command Line Tools)
- [LibRaw](https://www.libraw.org/) (`brew install libraw`) for extended 16-bit native `.CR3` decoding (e.g. Canon EOS R6 V)
- Zero Swift third-party packages (uses SwiftUI, AppKit, CoreImage, ImageIO, Metal, UniformTypeIdentifiers, plus system `libraw_r`)

## Build & Run

### Debug Build & Run (SwiftPM)

```bash
swift build --disable-sandbox
swift run --disable-sandbox RawLab
```

### Build `.app` Bundle (`dist/RawLab.app`)

```bash
./scripts/build_app.sh
open dist/RawLab.app
```

The script compiles a release binary, assembles `dist/RawLab.app` with `Resources/Info.plist` (`com.weiweng.rawlab`), and ad-hoc codesigns the bundle.

### Run Tests

```bash
swift test --disable-sandbox
```

To run the integration test against a real `.CR3` file:

```bash
RAWLAB_SAMPLE_CR3=/path/to/sample.CR3 swift test --disable-sandbox --filter IntegrationTests
```

## Architecture

- `Sources/RawCore` — RAW decoding via `CIRAWFilter`, ISO-BMFF `.CR3` container preview extractor, EXIF/TIFF metadata parsing, and thumbnail generation.
- `Sources/EditEngine` — Non-destructive CoreImage / Metal edit pipeline (`EditSettings`, `EditPipeline`), RGB/luminance histogram calculator, JSON sidecar persistence (`.rawlab.json`), built-in presets, and full-quality multi-format exporter.
- `Sources/DevelopPanels` — Dark Lightroom-inspired right-hand Develop controls (Histogram, Basic, Tone Curve, Color/HSL, Detail, Optics & Effects, Crop & Rotate, and Presets).
- `Sources/RawLabApp` — Main macOS application shell with Library grid, Develop canvas & crop overlay, filmstrip, per-photo undo/redo, copy/paste settings, dedicated Data Folder prompt on first import (`Sidecars/` + `Cache/`), sidecar auto-save, and batch Export sheet.

## Data Folder & Non-Destructive Sidecars

On first import (or drag-and-drop), RawLab prompts you to create or select a dedicated **RawLab Data Folder** (default `~/Pictures/RawLab Data`). RawLab stores all `.rawlab.json` edit sidecars inside `<Data Folder>/Sidecars/` and temporary caches inside `<Data Folder>/Cache/`, leaving your imported photo folders untouched. You can switch or reveal this folder anytime via **File → Change Data Folder…**, **File → Reveal Data Folder in Finder**, or the folder pill in the top bar.

## Keyboard Shortcuts

- `G` — Switch to **Library**
- `D` — Switch to **Develop**
- `←` / `→` — Previous / Next photo
- `0`–`5` — Set star rating (0–5)
- `P` / `X` / `U` — Pick / Reject / Unflag
- `Z` — Toggle Fit / 100% zoom (in Develop)
- Trackpad pinch / two-finger double-tap / two-finger scroll — Continuous zoom (cursor-anchored), smart-zoom Fit/100%, and pan when zoomed in (or `Cmd+=` / `Cmd+-` / `Cmd+0`)
- `\` — Toggle Before / After (in Develop)
- `Cmd+]` / `Cmd+[` — Rotate 90° clockwise / counter-clockwise
- `Delete` / `Cmd+Delete` — Delete selected photos (choose **Remove from Library** or **Move to Trash**; also **Delete Rejected** in Library toolbar / Photo menu and right-click context menu)
- `Cmd+O` — Import folder or photos (also supports drag-and-drop onto the window)
- `Cmd+Z` / `Cmd+Shift+Z` — Undo / Redo (per photo)
- `Cmd+Shift+C` / `Cmd+Shift+V` — Copy / Paste edit settings
- `Cmd+Shift+R` — Reset all settings
- `Cmd+Shift+E` — Export selected photos
