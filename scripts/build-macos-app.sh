#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
APPLE_PKG_DIR="${REPO_ROOT}/clients/apple"

# Output strictly outside source/ under local/dist/
WORKSPACE_LOCAL_ROOT="${WORKSPACE_LOCAL_ROOT:-${REPO_ROOT}/../local}"
DIST_DIR="${WORKSPACE_LOCAL_ROOT}/dist"
APP_BUNDLE="${DIST_DIR}/AgentHarness.app"
BUILD_CONFIG="debug"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --release)
      BUILD_CONFIG="release"
      shift
      ;;
    --debug)
      BUILD_CONFIG="debug"
      shift
      ;;
    --output)
      APP_BUNDLE="$2"
      shift 2
      ;;
    *)
      echo "Unknown option: $1" >&2
      echo "Usage: $0 [--debug|--release] [--output /path/to/AgentHarness.app]" >&2
      exit 2
      ;;
  esac
done

CLANG_CACHE="${WORKSPACE_LOCAL_ROOT}/clang-module-cache"
SWIFTPM_CACHE="${WORKSPACE_LOCAL_ROOT}/swiftpm-cache"
SWIFTPM_SCRATCH="${WORKSPACE_LOCAL_ROOT}/swiftpm-scratch/macos-app-bundle"
mkdir -p "${CLANG_CACHE}" "${SWIFTPM_CACHE}" "${SWIFTPM_SCRATCH}" "$(dirname "${APP_BUNDLE}")"

EXTRA_FLAGS=()
if [[ -n "${SWIFTPM_EXTRA_FLAGS:-}" ]]; then
  # shellcheck disable=SC2206
  EXTRA_FLAGS=(${SWIFTPM_EXTRA_FLAGS})
fi

echo "Building HarnessMacApp (${BUILD_CONFIG})..."
CLANG_MODULE_CACHE_PATH="${CLANG_CACHE}" swift build \
  --package-path "${APPLE_PKG_DIR}" \
  -c "${BUILD_CONFIG}" \
  --product HarnessMacApp \
  --cache-path "${SWIFTPM_CACHE}" \
  --scratch-path "${SWIFTPM_SCRATCH}" \
  "${EXTRA_FLAGS[@]}"

BIN_DIR="$(CLANG_MODULE_CACHE_PATH="${CLANG_CACHE}" swift build \
  --package-path "${APPLE_PKG_DIR}" \
  -c "${BUILD_CONFIG}" \
  --show-bin-path \
  --cache-path "${SWIFTPM_CACHE}" \
  --scratch-path "${SWIFTPM_SCRATCH}" \
  "${EXTRA_FLAGS[@]}")"

BINARY_PATH="${BIN_DIR}/HarnessMacApp"
if [[ ! -x "${BINARY_PATH}" ]]; then
  echo "Expected executable not found at ${BINARY_PATH}" >&2
  exit 1
fi

echo "Assembling ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/Resources" "${APP_BUNDLE}/Contents/Helpers"
cp "${BINARY_PATH}" "${APP_BUNDLE}/Contents/MacOS/HarnessMacApp"
chmod +x "${APP_BUNDLE}/Contents/MacOS/HarnessMacApp"

# Build and embed local Rust harness-runtime daemon if runtime/ exists.
if [[ -f "${REPO_ROOT}/runtime/Cargo.toml" ]] && command -v cargo >/dev/null 2>&1; then
  CARGO_TARGET="${WORKSPACE_LOCAL_ROOT}/cargo-target"
  mkdir -p "${CARGO_TARGET}"
  echo "Building harness-runtime (release, offline)..."
  CARGO_TARGET_DIR="${CARGO_TARGET}" cargo build \
    --manifest-path "${REPO_ROOT}/runtime/Cargo.toml" \
    --release --offline \
    --bin harness-runtime
  RUNTIME_BIN="${CARGO_TARGET}/release/harness-runtime"
  if [[ -x "${RUNTIME_BIN}" ]]; then
    cp "${RUNTIME_BIN}" "${APP_BUNDLE}/Contents/Helpers/harness-runtime"
    chmod +x "${APP_BUNDLE}/Contents/Helpers/harness-runtime"
    echo "Embedded helper: ${APP_BUNDLE}/Contents/Helpers/harness-runtime"
  fi
fi

cat > "${APP_BUNDLE}/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>HarnessMacApp</string>
    <key>CFBundleIdentifier</key>
    <string>local.abya.agent-harness.dev</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>NSLocalNetworkUsageDescription</key>
    <string>Connect with your confirmed iPhone over encrypted private Wi-Fi for live abya companion sessions.</string>
    <key>CFBundleName</key>
    <string>AgentHarness</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
PLIST

echo "Ad-hoc signing ${APP_BUNDLE}..."
codesign --force --deep --sign - "${APP_BUNDLE}"

echo "Built and signed: ${APP_BUNDLE}"
