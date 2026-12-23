#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_NAME="KKMK2Controller"
BUNDLE_DIR="${ROOT_DIR}/build/${APP_NAME}.app"
CONTENTS_DIR="${BUNDLE_DIR}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"

SCRATCH_ARGS=()
if [[ -n "${SWIFTPM_SCRATCH_PATH:-}" ]]; then
    SCRATCH_ARGS+=(--scratch-path "${SWIFTPM_SCRATCH_PATH}")
fi
if [[ -n "${SWIFTPM_CACHE_DIR:-}" ]]; then
    mkdir -p "${SWIFTPM_CACHE_DIR}"
    export CLANG_MODULE_CACHE_PATH="${SWIFTPM_CACHE_DIR}/clang"
    export SWIFT_MODULE_CACHE_PATH="${SWIFTPM_CACHE_DIR}/swift"
    SCRATCH_ARGS+=(--disable-sandbox --cache-path "${SWIFTPM_CACHE_DIR}/pm" --config-path "${SWIFTPM_CACHE_DIR}/cfg" --security-path "${SWIFTPM_CACHE_DIR}/sec")
fi

echo "==> Building arm64 slice for ${APP_NAME}..."
cd "${ROOT_DIR}"
swift build "${SCRATCH_ARGS[@]}" -c release --arch arm64

echo "==> Building x86_64 slice for ${APP_NAME}..."
swift build "${SCRATCH_ARGS[@]}" -c release --arch x86_64

ARM64_BIN="$(swift build "${SCRATCH_ARGS[@]}" -c release --arch arm64 --show-bin-path)/${APP_NAME}"
X86_64_BIN="$(swift build "${SCRATCH_ARGS[@]}" -c release --arch x86_64 --show-bin-path)/${APP_NAME}"

if [[ ! -f "${ARM64_BIN}" ]]; then
    echo "Error: arm64 binary not found at ${ARM64_BIN}" >&2
    exit 1
fi
if [[ ! -f "${X86_64_BIN}" ]]; then
    echo "Error: x86_64 binary not found at ${X86_64_BIN}" >&2
    exit 1
fi

echo "==> Packaging standalone Universal .app bundle at ${BUNDLE_DIR}..."
rm -rf "${BUNDLE_DIR}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"

lipo -create -output "${MACOS_DIR}/${APP_NAME}" "${ARM64_BIN}" "${X86_64_BIN}"
chmod +x "${MACOS_DIR}/${APP_NAME}"
cp "${ROOT_DIR}/Info.plist" "${CONTENTS_DIR}/Info.plist"
if [[ -f "${ROOT_DIR}/Resources/AppIcon.icns" ]]; then
    cp "${ROOT_DIR}/Resources/AppIcon.icns" "${RESOURCES_DIR}/AppIcon.icns"
fi
printf "APPL????" > "${CONTENTS_DIR}/PkgInfo"

echo "==> Applying ad-hoc code signature with Entitlements.plist..."
codesign --force --deep --sign - --entitlements "${ROOT_DIR}/Entitlements.plist" "${BUNDLE_DIR}"

echo "==> Verifying Universal Binary architectures:"
lipo -info "${MACOS_DIR}/${APP_NAME}"

echo "==> Done! Launch with:"
echo "    open \"${BUNDLE_DIR}\""
