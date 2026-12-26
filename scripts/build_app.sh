#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="TokenUsageMonitor"
DIST_DIR="${PROJECT_DIR}/dist"
APP_BUNDLE="${DIST_DIR}/${APP_NAME}.app"
USER_APPS_DIR="${HOME}/Applications"

echo "==> [1/4] 准备 .app 包目录结构..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${APP_BUNDLE}/Contents/MacOS"
mkdir -p "${APP_BUNDLE}/Contents/Resources"

echo "==> [2/4] 使用原生 Swift 编译器构建 Apple Silicon (arm64) 可执行文件..."
swiftc \
  -O \
  -parse-as-library \
  -swift-version 5 \
  -target arm64-apple-macosx14.0 \
  -lsqlite3 \
  "${PROJECT_DIR}"/Sources/*.swift \
  -o "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"

echo "==> [3/4] 打包图标、Info.plist 与默认单价配置..."
cp "${PROJECT_DIR}/Resources/Info.plist" "${APP_BUNDLE}/Contents/Info.plist"
cp "${PROJECT_DIR}/Resources/AppIcon.icns" "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"
cp "${PROJECT_DIR}/Resources/pricing.json" "${APP_BUNDLE}/Contents/Resources/pricing.json"

# Ad-hoc codesign so macOS Gatekeeper / LaunchServices runs cleanly locally
codesign --force --deep --sign - "${APP_BUNDLE}"

echo "==> [4/4] 同步安装至 ~/Applications/${APP_NAME}.app..."
mkdir -p "${USER_APPS_DIR}"
rm -rf "${USER_APPS_DIR}/${APP_NAME}.app"
cp -R "${APP_BUNDLE}" "${USER_APPS_DIR}/${APP_NAME}.app"

echo "构建完成:"
echo "  - 工程产物: ${APP_BUNDLE}"
echo "  - 应用目录: ${USER_APPS_DIR}/${APP_NAME}.app"
