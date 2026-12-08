#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

fail() {
    echo "LINT ERROR: $1" >&2
    exit 1
}

# 1. No remote SwiftPM dependencies
if grep -Eq '\.package\s*\(' Package.swift; then
    fail "Package.swift must not declare external Swift package dependencies."
fi

# 2. Enforce macOS 14+ deployment target and Swift 5 language mode
grep -q '\.macOS(\.v14)' Package.swift || fail "Package.swift must require .macOS(.v14)."
grep -q 'swiftLanguageModes: \[\.v5\]' Package.swift || fail "Package.swift must enforce swiftLanguageModes: [.v5]."

# 3. Safe file deletion: RawLabApp must use trashItem, never FileManager.removeItem
if grep -rnE 'removeItem\s*\(' Sources/RawLabApp >/dev/null 2>&1; then
    grep -rnE 'removeItem\s*\(' Sources/RawLabApp >&2
    fail "Sources/RawLabApp must not call removeItem(; use FileManager.default.trashItem instead."
fi

# 4. Core & Engine layers must remain UI-framework free (no SwiftUI / AppKit)
if grep -rnE '^\s*import\s+(SwiftUI|AppKit)\b' Sources/RawCore Sources/EditEngine Sources/VideoEngine >/dev/null 2>&1; then
    grep -rnE '^\s*import\s+(SwiftUI|AppKit)\b' Sources/RawCore Sources/EditEngine Sources/VideoEngine >&2
    fail "Sources/RawCore, Sources/EditEngine and Sources/VideoEngine must not import SwiftUI or AppKit."
fi

# 5. DevelopPanels must remain pure UI controls (no CLibRaw or FileManager I/O)
if grep -rnE '^\s*import\s+CLibRaw\b|\bFileManager\b' Sources/DevelopPanels >/dev/null 2>&1; then
    grep -rnE '^\s*import\s+CLibRaw\b|\bFileManager\b' Sources/DevelopPanels >&2
    fail "Sources/DevelopPanels must not import CLibRaw or access FileManager directly."
fi

# 6. Info.plist bundle & document-type invariants
for key in CFBundleIdentifier LSMinimumSystemVersion '<string>cr3</string>'; do
    grep -q "$key" Resources/Info.plist || fail "Resources/Info.plist is missing required entry: $key"
done

# 7. SPM executable GUI activation policy
grep -q 'setActivationPolicy(\.regular)' Sources/RawLabApp/RawLabApp.swift || \
    fail "Sources/RawLabApp/RawLabApp.swift must call NSApplication.shared.setActivationPolicy(.regular)."

# 8. Contract prose must stay pruned (compile-time ContractEnforcementTests replaces docs/CONTRACT.md)
if [ -f docs/CONTRACT.md ]; then
    fail "docs/CONTRACT.md must not exist; enforce public contracts in Tests/IntegrationTests/ContractEnforcementTests.swift."
fi

# 9. Every modal sheet flag declared in AppState.swift must be guarded in KeyboardHandler.swift
while IFS= read -r flag; do
    [ -z "$flag" ] && continue
    grep -q "$flag" Sources/RawLabApp/Views/KeyboardHandler.swift || \
        fail "Modal sheet flag '$flag' in AppState.swift must be guarded in KeyboardHandler.swift."
done < <(grep -oE 'is[A-Za-z0-9_]+Presented' Sources/RawLabApp/State/AppState.swift | sort -u)

# 10. No force-try (`try!`) in RawCore, EditEngine or VideoEngine
if grep -rnE '\btry!' Sources/RawCore Sources/EditEngine Sources/VideoEngine >/dev/null 2>&1; then
    grep -rnE '\btry!' Sources/RawCore Sources/EditEngine Sources/VideoEngine >&2
    fail "Sources/RawCore, Sources/EditEngine and Sources/VideoEngine must not use force-try (try!)."
fi

# 11. Video zero-copy red line: the render/playback loop must never touch CPU images, CPU pixel
#     readback, or 8-bit render formats.
VIDEO_HOT_PATH=(Sources/VideoEngine/Render Sources/VideoEngine/Playback)
ZERO_COPY_PATTERN='\b(CGImage|NSImage|CIImage|CVPixelBufferLockBaseAddress|copyCGImage)\b|getBytes\s*\(|\.(rgba8Unorm|bgra8Unorm)(_srgb)?\b'
if grep -rnE "$ZERO_COPY_PATTERN" "${VIDEO_HOT_PATH[@]}" >/dev/null 2>&1; then
    grep -rnE "$ZERO_COPY_PATTERN" "${VIDEO_HOT_PATH[@]}" >&2
    fail "Video render/playback hot path must stay zero-copy and >= 10-bit (no CGImage/NSImage/CIImage, CPU readback or 8-bit formats)."
fi

# 12. No forced casts or force-try anywhere in the video stack (engine + app video views)
VIDEO_STACK=(Sources/VideoEngine Sources/RawLabApp/Views/Video)
if grep -rnE '\bas!|\btry!' "${VIDEO_STACK[@]}" >/dev/null 2>&1; then
    grep -rnE '\bas!|\btry!' "${VIDEO_STACK[@]}" >&2
    fail "Video stack must not use forced casts (as!) or force-try (try!)."
fi

echo "lint.sh: all architectural and safety checks passed."
