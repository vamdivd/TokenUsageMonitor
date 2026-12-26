#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="TokenUsageMonitor"
VERSION="1.6.3"
DIST_DIR="${PROJECT_DIR}/dist"
BUILD_TMP="${PROJECT_DIR}/build/universal"
APP_BUNDLE="${DIST_DIR}/${APP_NAME}.app"
DMG_STAGING="${PROJECT_DIR}/build/dmg_root"
DMG_PATH="${DIST_DIR}/${APP_NAME}-${VERSION}-Universal.dmg"
USER_APPS_DIR="${HOME}/Applications"

echo "==> [1/5] 准备通用应用包目录..."
rm -rf "${APP_BUNDLE}" "${BUILD_TMP}" "${DMG_STAGING}" "${DMG_PATH}"
mkdir -p "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/Resources" "${BUILD_TMP}" "${DMG_STAGING}"

echo "==> [2/5] 编译 Apple Silicon (arm64) 与 Intel (x86_64) 双架构原生二进制..."
swiftc \
  -O \
  -parse-as-library \
  -swift-version 5 \
  -target arm64-apple-macosx14.0 \
  -lsqlite3 \
  "${PROJECT_DIR}"/Sources/*.swift \
  -o "${BUILD_TMP}/${APP_NAME}_arm64"

swiftc \
  -O \
  -parse-as-library \
  -swift-version 5 \
  -target x86_64-apple-macosx14.0 \
  -lsqlite3 \
  "${PROJECT_DIR}"/Sources/*.swift \
  -o "${BUILD_TMP}/${APP_NAME}_x86_64"

lipo -create \
  "${BUILD_TMP}/${APP_NAME}_arm64" \
  "${BUILD_TMP}/${APP_NAME}_x86_64" \
  -output "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"

echo "==> [3/5] 写入图标、资源与本地签名..."
cp "${PROJECT_DIR}/Resources/Info.plist" "${APP_BUNDLE}/Contents/Info.plist"
cp "${PROJECT_DIR}/Resources/AppIcon.icns" "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"
cp "${PROJECT_DIR}/Resources/pricing.json" "${APP_BUNDLE}/Contents/Resources/pricing.json"
xattr -cr "${APP_BUNDLE}" || true
codesign --force --deep --sign - "${APP_BUNDLE}"

echo "==> [4/5] 封装可分发 DMG 磁盘镜像..."
cp -R "${APP_BUNDLE}" "${DMG_STAGING}/${APP_NAME}.app"
ln -s /Applications "${DMG_STAGING}/Applications"

cat > "${DMG_STAGING}/首次安装与打开说明.txt" <<'TXT'
Token 用量监控 (OpenAI Codex & Google Antigravity) v1.6.1 通用版 (Apple Silicon & Intel)
====================================================================

【安装步骤】
1. 将「TokenUsageMonitor.app」拖入旁边的「Applications」文件夹。
2. 若通过微信/飞书/浏览器传输后，首次双击系统提示“Apple 无法验证是否包含恶意软件”：
   - 方式 A（最快）：在终端执行一行解除下载隔离标记后即可永久正常打开：
     xattr -cr /Applications/TokenUsageMonitor.app && open /Applications/TokenUsageMonitor.app
   - 方式 B（纯界面）：打开「系统设置 → 隐私与安全性」，滚到底部点击「仍要打开」。

【多机自动同步配置】
打开应用后按 ⌘, 进入设置 →「多机同步」→ 点击「去 GitHub 一键生成…」登录同一 GitHub 账号（或点击「粘贴已有 Token」粘贴第一台机器使用的同一条 gist Token），即会自动发现并汇入同一份私密账本，无需填写 Gist ID。
TXT

hdiutil create \
  -volname "Token 用量监控 ${VERSION}" \
  -srcfolder "${DMG_STAGING}" \
  -ov \
  -format UDZO \
  "${DMG_PATH}" >/dev/null

rm -rf "${BUILD_TMP}" "${DMG_STAGING}"

echo "==> [5/5] 同步更新本机 ~/Applications/${APP_NAME}.app..."
mkdir -p "${USER_APPS_DIR}"
rm -rf "${USER_APPS_DIR}/${APP_NAME}.app"
cp -R "${APP_BUNDLE}" "${USER_APPS_DIR}/${APP_NAME}.app"

echo "打包完成:"
file "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
ls -lh "${DMG_PATH}"
