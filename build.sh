#!/usr/bin/env bash
set -euo pipefail

APP_NAME="ProtsApp"
BUNDLE_ID="com.protsapp.desktop"
VERSION="1.0.0"
BUILD_NUMBER="1"
MIN_MACOS="14.0"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

echo "==> Building ${APP_NAME} (release)..."
swift build -c release ${SWIFT_BUILD_FLAGS:-}

BIN_DIR="$(swift build -c release ${SWIFT_BUILD_FLAGS:-} --show-bin-path)"
EXECUTABLE_PATH="${BIN_DIR}/${APP_NAME}"

if [[ ! -x "${EXECUTABLE_PATH}" ]]; then
    echo "Error: Compiled executable not found at ${EXECUTABLE_PATH}" >&2
    exit 1
fi

APP_BUNDLE="${SCRIPT_DIR}/${APP_NAME}.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"

echo "==> Assembling ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"

cp "${EXECUTABLE_PATH}" "${MACOS_DIR}/${APP_NAME}"
chmod +x "${MACOS_DIR}/${APP_NAME}"

if [[ -f "${SCRIPT_DIR}/Resources/AppIcon.icns" ]]; then
    cp "${SCRIPT_DIR}/Resources/AppIcon.icns" "${RESOURCES_DIR}/AppIcon.icns"
fi

cat > "${CONTENTS_DIR}/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>ProtsApp uses your microphone for WhatsApp voice messages and calls.</string>
    <key>NSCameraUsageDescription</key>
    <string>ProtsApp uses your camera for WhatsApp video calls and photo capture.</string>
    <key>NSFaceIDUsageDescription</key>
    <string>ProtsApp uses biometric authentication to unlock your WhatsApp privacy shield.</string>
    <key>LSMinimumSystemVersion</key>
    <string>${MIN_MACOS}</string>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
EOF

echo "==> Validating Info.plist..."
plutil -lint "${CONTENTS_DIR}/Info.plist"

SIGN_IDENTITY="${CODESIGN_IDENTITY:-}"
if [[ -z "${SIGN_IDENTITY}" ]]; then
    if security find-identity -v -p codesigning 2>/dev/null | grep -q '"ProtsApp Local Dev"'; then
        SIGN_IDENTITY="ProtsApp Local Dev"
    elif security find-identity -v -p codesigning 2>/dev/null | grep -q 'Developer ID Application:'; then
        SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | grep 'Developer ID Application:' | head -n 1 | sed -E 's/.*"([^"]+)".*/\1/')"
    elif security find-identity -v -p codesigning 2>/dev/null | grep -q 'Apple Development:'; then
        SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | grep 'Apple Development:' | head -n 1 | sed -E 's/.*"([^"]+)".*/\1/')"
    else
        SIGN_IDENTITY="-"
    fi
fi

if [[ "${SIGN_IDENTITY}" == "-" ]]; then
    echo "==> Ad-hoc signing ${APP_BUNDLE} (no stable codesigning identity found)..."
    echo "    Tip: Create a self-signed Code Signing cert named 'ProtsApp Local Dev' in Keychain Access"
    echo "    so rebuilds preserve WebCrypto Keychain & TCC permissions."
else
    echo "==> Signing ${APP_BUNDLE} with stable identity: ${SIGN_IDENTITY}..."
fi

codesign --force --deep --sign "${SIGN_IDENTITY}" "${APP_BUNDLE}"

echo "==> Verifying code signature..."
codesign --verify --deep --strict "${APP_BUNDLE}"

echo "==> Binary architecture:"
file "${MACOS_DIR}/${APP_NAME}"

echo "==> Done: ${APP_BUNDLE}"
