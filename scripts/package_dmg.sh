#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/build_common.sh"
if [[ "${GITHUB_ACTIONS:-}" == true ]]; then
    # Each compiler has a separate output. Wait for both before lipo or cleanup.
    build_architecture arm64 "$WORK_DIR/arm64" &
    arm_pid=$!
    build_architecture x86_64 "$WORK_DIR/x86_64" &
    intel_pid=$!
    build_status=0
    wait "$arm_pid" || build_status=$?
    wait "$intel_pid" || build_status=$?
    if [[ "$build_status" != 0 ]]; then exit "$build_status"; fi
else
    build_architecture arm64 "$WORK_DIR/arm64"
    build_architecture x86_64 "$WORK_DIR/x86_64"
fi
lipo -create "$WORK_DIR/arm64" "$WORK_DIR/x86_64" -output "$BINARY"
sign_bundle

DMG_STAGING="$WORK_DIR/image"
DMG_NAME="$APP_NAME-$VERSION-Universal.dmg"
mkdir -p "$DMG_STAGING"
cp -RX "$APP_BUNDLE" "$DMG_STAGING/"
ln -s /Applications "$DMG_STAGING/Applications"
cat > "$DMG_STAGING/首次安装与打开说明.txt" <<TXT
Token 用量监控 v$VERSION · macOS 14 及以上 · Apple Silicon 和 Intel

退出旧版本后，将 TokenUsageMonitor.app 拖入 Applications。此包使用本地临时签名，未做 Apple 公证。
打开「额度历史」可查看每轮用量、估算满额及相邻两轮的可比性。首次启动可能需要重建本地索引。
按 ⌘, 打开设置，可选连接自己的 GitHub Secret Gist 同步多台设备。
TXT
if diskutil image create from --help >/dev/null 2>&1; then
    diskutil image create from --volumeName "Token 用量监控 $VERSION" --format UDZO \
        "$DMG_STAGING" "$WORK_DIR/$DMG_NAME" >/dev/null
else
    hdiutil create -volname "Token 用量监控 $VERSION" -srcfolder "$DMG_STAGING" \
        -format UDZO "$WORK_DIR/$DMG_NAME" >/dev/null
fi
mv -f "$WORK_DIR/$DMG_NAME" "$DIST_DIR/"
(cd "$DIST_DIR" && shasum -a 256 "$DMG_NAME" > SHA256SUMS.txt)
echo "打包完成  $DIST_DIR/$DMG_NAME"
install_if_requested
