# RawLab

Native macOS (14+) RAW photo editor in Swift/SwiftUI. Requires `brew install libraw`.

## Commands
- Build: `swift build --disable-sandbox`
- Test: `swift test --disable-sandbox`
- Lint: `./scripts/lint.sh`
- Bundle: `./scripts/build_app.sh`

## Domain Invariants (Not Enforceable by Compiler/Lint)
- **LibRaw black level**: LibRaw 0.22.3 reports `black = 0` for Canon EOS R6 V; `LibRawDecoder` measures the optical black border (`~512`) and applies Canon Standard exposure headroom + filmic tone curve in extended linear sRGB before `EditPipeline`.
- **Extended-linear CoreImage pipeline**: `RenderContext.shared` uses `extendedLinearSRGB` (`RGBAh`). Preserve unclipped linear headroom across `EditPipeline` stages; identity settings (`EditSettings.default`) must remain a no-op.
- **Catalog & sidecar isolation**: Persist project state in `<Data Folder>/catalog.json` + `Cache/thumbnails/` using original file references & security-scoped bookmarks (never copy original RAWs or write sidecars into photo folders).
- **Safe deletion & UI threading**: Delete via `FileManager.default.trashItem`; keep decode/render off `@MainActor`.
