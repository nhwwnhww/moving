# Moving

Native macOS (14+) RAW photo & 10-bit video editor (formerly **RawLab**) built with Swift, SwiftUI, CoreImage, and Metal. Requires `brew install libraw`.

## Overview

Moving unifies a Lightroom-style RAW photography workflow and a Premiere Pro + DaVinci Resolve-style 10-bit video editing/grading pipeline under a single project catalog (`Photo | Video` global mode switch in the top toolbar).

### Brand & Project Compatibility
- **App Identity**: Display name and top-left brand updated from `RawLab` to **Moving**.
- **Catalog Backward Compatibility**: New workspaces default to `Moving Data`, while existing `RawLab Data` directories remain readable and restorable without breaking legacy projects.

### Photo Mode
- **Library & Develop**: Non-destructive Lightroom-style RAW photo workflow powered by LibRaw + extended-linear CoreImage (`RGBAh`).
- **AI & Optical Tools**: Vision/CoreImage AI Smart Masking, Adobe LCP/Lensfun GPU lens correction, progressive preview pyramid, History Undo/Redo, and `Cmd+A` Select All.

### Video Mode (Canon EOS R6 V / 10-bit 4:2:2 HEVC + C-Log 3 Optimized)
- **Video Library**: Filters video assets automatically, displays codec/resolution/FPS metadata badges, supports mouse **Hover Scrub** previewing and `Cmd+A` Select All.
- **Develop Workbench (`Edit | Color | Export`)**:
  - **Edit**: Left Media Bin (sorted by capture timestamp with Hover Scrub and drag-to-timeline), center 10-bit zero-copy Metal Aspect-Fit viewport, right **Color Management** (Input/Output Color Space Transform for Canon Log 3 / Cinema Gamut + `.cube` 3D LUT), interactive non-destructive **Crop** (`Original`, `16:9`, `9:16`, `4:3`, `1:1`, `2.35:1`, `Free` via `C` / `Return` / `Esc`), and **Clip Info**.
  - **Color**: Full-width canvas (Media Bin hidden), real-time GPU **Waveform** (`Luma`, `RGB Overlay`, `RGB Parade`), DaVinci-style **Primary Wheels** (`Lift`, `Gamma`, `Gain` + master luminance, double-click reset), and **Basic** grading controls (`Exposure`, `Contrast`, `Highlights`, `Shadows`, `Temp`, `Tint`, `Saturation`).
  - **Export**: Dedicated Export workbench with a minimalist playback scrubber and 10-bit hardware-accelerated timeline export (`AVAssetReader` + Metal grading + `AVAssetWriter` / VideoToolbox) supporting **HEVC 10-bit (H.265)** and **Apple ProRes 422**, resolution/FPS presets, and `Rec.709` / `Display P3` color metadata.
- **Timeline & Interaction**:
  - Premiere-style **V1 / A1** dual-track sequence backed by `AVMutableComposition`.
  - `Space` & `J / K / L` shuttle playback, `I / O` In/Out points, `Delete` to remove selected clips from the timeline without deleting Media Bin originals, `Cmd+Z` / `Cmd+Shift+Z` Undo/Redo, and draggable `ResizableDivider` splitters persisted via `@AppStorage`.
  - Shared `VideoViewportGeometry` Aspect-Fit presentation with immediate `CAMetalLayer` size sync and pure-black (`#000000`) letterbox/pillarbox framing across window/tab/splitter resizes.

## Commands
- Build: `swift build --disable-sandbox`
- Test: `swift test --disable-sandbox`
- Lint: `./scripts/lint.sh`
- Bundle: `./scripts/build_app.sh`

## Domain Invariants (Not Enforceable by Compiler/Lint)
- **LibRaw black level**: LibRaw 0.22.3 reports `black = 0` for Canon EOS R6 V; `LibRawDecoder` measures the optical black border (`~512`) and applies Canon Standard exposure headroom + filmic tone curve in extended linear sRGB before `EditPipeline`.
- **Extended-linear CoreImage pipeline**: `RenderContext.shared` uses `extendedLinearSRGB` (`RGBAh`). Preserve unclipped linear headroom across `EditPipeline` stages; identity settings (`EditSettings.default`) must remain a no-op.
- **Zero-copy 10-bit Video Metal pipeline**: Keep `Sources/VideoEngine/Render` & `Playback` free of CPU pixel copies (`CGImage`/`NSImage`/`CIImage`/`CVPixelBufferLockBaseAddress`) and 8-bit downgrades; maintain `.rgba16Float` grading targets, 16-byte alignment for `GradingUniforms`, and shared `VideoViewportGeometry` Aspect-Fit math between `VideoMetalRenderer` and `VideoCropOverlayView`.
- **Catalog & sidecar isolation**: Persist project state in `<Data Folder>/catalog.json` (`Moving Data` or legacy `RawLab Data`) + `Cache/thumbnails/` using original file references & security-scoped bookmarks (never copy original RAWs/videos or write sidecars into media folders).
- **Safe deletion & UI threading**: Delete via `FileManager.default.trashItem`; keep decode/render off `@MainActor`.
