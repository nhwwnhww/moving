#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${REPO_ROOT}"

echo "Building RawLab (release)..."
swift build --disable-sandbox -c release --scratch-path .build-release

BIN_PATH="$(swift build --disable-sandbox -c release --scratch-path .build-release --show-bin-path)/RawLab"
if [[ ! -x "${BIN_PATH}" ]]; then
    echo "Error: built binary not found at ${BIN_PATH}" >&2
    exit 1
fi

APP_DIR="${REPO_ROOT}/dist/RawLab.app"
CONTENTS_DIR="${APP_DIR}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"

rm -rf "${APP_DIR}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"

cp "${BIN_PATH}" "${MACOS_DIR}/RawLab"
cp "${REPO_ROOT}/Resources/Info.plist" "${CONTENTS_DIR}/Info.plist"

echo "Codesigning ${APP_DIR}..."
codesign --force --deep -s - "${APP_DIR}"
codesign -v "${APP_DIR}"

echo "Built and signed ${APP_DIR}"
