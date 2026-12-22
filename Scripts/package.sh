#!/usr/bin/env bash
# Builds DaylOk and assembles a runnable macOS application bundle.
#
# There is no Xcode on this machine, so the bundle is assembled by hand from
# the SwiftPM product: binary, Info.plist, icon, and an ad-hoc signature (which
# UserNotifications requires in order to deliver anything).
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-release}"
APP_NAME="DaylOk"
BUNDLE_ID="com.daylok.app"
VERSION="1.1.0"
BUILD="7"
DEST="build/${APP_NAME}.app"

echo "▸ Building (${CONFIG})…"
swift build -c "${CONFIG}" --product "${APP_NAME}"
BINARY="$(swift build -c "${CONFIG}" --show-bin-path)/${APP_NAME}"

echo "▸ Assembling ${DEST}…"
rm -rf "${DEST}"
mkdir -p "${DEST}/Contents/MacOS" "${DEST}/Contents/Resources"
cp "${BINARY}" "${DEST}/Contents/MacOS/${APP_NAME}"
cp Resources/DaylOk.icns "${DEST}/Contents/Resources/DaylOk.icns"

cat > "${DEST}/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key><string>${APP_NAME}</string>
    <key>CFBundleExecutable</key><string>${APP_NAME}</string>
    <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
    <key>CFBundleVersion</key><string>${BUILD}</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleIconFile</key><string>DaylOk</string>
    <key>LSMinimumSystemVersion</key><string>15.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSSupportsAutomaticTermination</key><true/>
    <key>NSHumanReadableCopyright</key><string>Personal work management for macOS.</string>
    <key>NSUserNotificationAlertStyle</key><string>alert</string>
    <key>LSUIElement</key><false/>
</dict>
</plist>
PLIST

printf 'APPL????' > "${DEST}/Contents/PkgInfo"

echo "▸ Signing (ad-hoc)…"
codesign --force --deep --sign - "${DEST}" >/dev/null 2>&1 || {
    echo "  ! Ad-hoc signing failed; notifications may not be delivered." >&2
}

echo "▸ Done: ${DEST}"
du -sh "${DEST}"
