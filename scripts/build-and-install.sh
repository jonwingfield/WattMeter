#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
BUILD_DIR="${ROOT_DIR}/.build/release-bundle"
APP_BUNDLE="${BUILD_DIR}/WattMeter.app"
INSTALL_PATH="/Applications/WattMeter.app"
MODULE_CACHE="/tmp/wattmeter-module-cache"

mkdir -p "${BUILD_DIR}" "${MODULE_CACHE}"

echo "Building WattMeter (arm64 release)..."
swiftc \
  -O \
  -target arm64-apple-macos14.0 \
  -module-cache-path "${MODULE_CACHE}" \
  -framework AppKit \
  -framework SwiftUI \
  -framework IOKit \
  -framework ServiceManagement \
  "${ROOT_DIR}/Sources/WattMeter/SMCClient.swift" \
  "${ROOT_DIR}/Sources/WattMeter/BatteryTelemetry.swift" \
  "${ROOT_DIR}/Sources/WattMeter/BatteryHistoryStore.swift" \
  "${ROOT_DIR}/Sources/WattMeter/AppEnergyMonitor.swift" \
  "${ROOT_DIR}/Sources/WattMeter/PowerReading.swift" \
  "${ROOT_DIR}/Sources/WattMeter/PowerMonitor.swift" \
  "${ROOT_DIR}/Sources/WattMeter/PopoverView.swift" \
  "${ROOT_DIR}/Sources/WattMeter/AppDelegate.swift" \
  "${ROOT_DIR}/Sources/WattMeter/main.swift" \
  -o "${BUILD_DIR}/WattMeter"

echo "Generating AppIcon.icns..."
ICON_GEN_BIN="${BUILD_DIR}/generate-icon"
swiftc \
  -O \
  -module-cache-path "${MODULE_CACHE}" \
  -framework AppKit \
  "${ROOT_DIR}/scripts/generate-icon.swift" \
  -o "${ICON_GEN_BIN}"
"${ICON_GEN_BIN}" "${BUILD_DIR}/AppIcon.icns"

echo "Packaging WattMeter.app..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/Resources"
cp "${BUILD_DIR}/WattMeter" "${APP_BUNDLE}/Contents/MacOS/WattMeter"
cp "${ROOT_DIR}/Resources/Info.plist" "${APP_BUNDLE}/Contents/Info.plist"
cp "${BUILD_DIR}/AppIcon.icns" "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"
chmod +x "${APP_BUNDLE}/Contents/MacOS/WattMeter"

codesign --force --deep --sign - "${APP_BUNDLE}"

if [[ "${1:-}" == "--build-only" ]]; then
  echo "Built bundle at ${APP_BUNDLE}"
  exit 0
fi

echo "Installing to ${INSTALL_PATH}..."
pkill -x WattMeter 2>/dev/null || true
rm -rf "${INSTALL_PATH}"
cp -R "${APP_BUNDLE}" "${INSTALL_PATH}"
codesign --force --deep --sign - "${INSTALL_PATH}"

echo "Launching ${INSTALL_PATH}..."
open "${INSTALL_PATH}"
echo "Done."
