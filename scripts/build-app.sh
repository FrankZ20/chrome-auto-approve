#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="ChromeAutoApprove"
BUNDLE_ID="${BUNDLE_ID:-dev.chromeautoapprove.app}"
INSTALL_DIR="${INSTALL_DIR:-/Applications}"
APP_BUNDLE="$INSTALL_DIR/${APP_NAME}.app"
BUILD_DIR="${ROOT_DIR}/.build/swiftc-release"
LAUNCH_AFTER_BUILD="${LAUNCH_AFTER_BUILD:-0}"

echo "==> Building ${APP_NAME} (Swift 6 release via swiftc)..."
mkdir -p "$BUILD_DIR"

swiftc -swift-version 6 -O \
  -parse-as-library \
  -emit-module \
  -emit-library \
  -module-name ChromeAutoApproveCore \
  -Xlinker -install_name -Xlinker "@executable_path/../Frameworks/libChromeAutoApproveCore.dylib" \
  -o "${BUILD_DIR}/libChromeAutoApproveCore.dylib" \
  "${ROOT_DIR}"/Sources/ChromeAutoApproveCore/*.swift

swiftc -swift-version 6 -O \
  -I "${BUILD_DIR}" \
  -L "${BUILD_DIR}" \
  -lChromeAutoApproveCore \
  -framework AppKit \
  -framework ApplicationServices \
  -framework UserNotifications \
  -o "${BUILD_DIR}/${APP_NAME}" \
  "${ROOT_DIR}"/Sources/ChromeAutoApprove/*.swift

echo "==> Packaging ${APP_BUNDLE}..."
mkdir -p "$INSTALL_DIR"
mkdir -p "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/Frameworks" "${APP_BUNDLE}/Contents/Resources"

cp -f "${BUILD_DIR}/${APP_NAME}" "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
cp -f "${BUILD_DIR}/libChromeAutoApproveCore.dylib" "${APP_BUNDLE}/Contents/Frameworks/libChromeAutoApproveCore.dylib"
chmod +x "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"

if [[ -f "${ROOT_DIR}/assets/AppIcon.icns" ]]; then
  cp -f "${ROOT_DIR}/assets/AppIcon.icns" "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"
elif [[ -f "${ROOT_DIR}/assets/AppIcon-source.png" ]]; then
  "${ROOT_DIR}/scripts/generate-icns.sh" "${ROOT_DIR}/assets/AppIcon-source.png" "${ROOT_DIR}/assets/AppIcon.icns"
  cp -f "${ROOT_DIR}/assets/AppIcon.icns" "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"
fi

cat > "${APP_BUNDLE}/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key>
  <string>${APP_NAME}</string>
  <key>CFBundleDisplayName</key>
  <string>Chrome Auto Approve</string>
  <key>CFBundleIdentifier</key>
  <string>${BUNDLE_ID}</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>CFBundleShortVersionString</key>
  <string>0.1.0</string>
  <key>CFBundleExecutable</key>
  <string>${APP_NAME}</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>LSMinimumSystemVersion</key>
  <string>13.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
PLIST

SIGN_IDENTITY="${CODESIGN_IDENTITY:--}"
echo "==> Signing ${APP_BUNDLE} (identity: ${SIGN_IDENTITY})..."
codesign --force --sign "$SIGN_IDENTITY" "${APP_BUNDLE}/Contents/Frameworks/libChromeAutoApproveCore.dylib"
codesign --force --deep --sign "$SIGN_IDENTITY" "${APP_BUNDLE}"

echo "==> Done: ${APP_BUNDLE}"
echo "提示：首次运行后请在「系统设置 -> 隐私与安全性 -> 辅助功能」中勾选 ChromeAutoApprove。"
echo "命令行状态检查：\"${APP_BUNDLE}/Contents/MacOS/${APP_NAME}\" --status"

if [[ "$LAUNCH_AFTER_BUILD" == "1" ]]; then
  echo "==> Restarting ${APP_NAME}..."
  pkill -x "$APP_NAME" >/dev/null 2>&1 || true
  sleep 0.3
  open "$APP_BUNDLE"
fi
