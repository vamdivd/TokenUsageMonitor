#!/usr/bin/env bash
# Sourced by build_app.sh and package_dmg.sh.
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="TokenUsageMonitor"
DIST_DIR="$PROJECT_DIR/dist"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PROJECT_DIR/Resources/Info.plist")"
INSTALL=1
case "${1:-}" in
  --no-install) INSTALL=0 ;;
  "") ;;
  *) echo "用法 $0 [--no-install]" >&2; exit 2 ;;
esac
# File providers under Documents can inject FinderInfo even immediately after xattr.
# Sign the actual app and create distribution archives outside the synced tree.
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/TokenUsageMonitor.XXXXXX")"
trap 'rm -rf "$WORK_DIR"' EXIT
APP_BUNDLE="$WORK_DIR/$APP_NAME.app"
BINARY="$APP_BUNDLE/Contents/MacOS/$APP_NAME"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources" "$DIST_DIR"

build_architecture() {
    echo "编译 $APP_NAME $VERSION ($1)…"
    swiftc -O -whole-module-optimization -parse-as-library -swift-version 5 \
      -target "$1-apple-macosx14.0" -lsqlite3 "$PROJECT_DIR"/Sources/*.swift -o "$2"
}

sign_bundle() {
    cp -X "$PROJECT_DIR/Resources/Info.plist" "$APP_BUNDLE/Contents/"
    cp -X "$PROJECT_DIR/Resources/"{AppIcon.icns,pricing.json} "$APP_BUNDLE/Contents/Resources/"
    codesign --force --sign - "$APP_BUNDLE"
    codesign --verify --deep --strict "$APP_BUNDLE"
    rm -rf "$DIST_DIR/$APP_NAME.app"
    cp -RX "$APP_BUNDLE" "$DIST_DIR/"
    echo "构建完成  $DIST_DIR/$APP_NAME.app"
}

install_if_requested() {
    if [[ "$INSTALL" == 0 ]]; then return; fi
    local apps="$HOME/Applications"
    mkdir -p "$apps"
    local stage
    stage="$(mktemp -d "$apps/.$APP_NAME.XXXXXX")"
    if ! cp -RX "$APP_BUNDLE" "$stage/" || ! codesign --verify --deep --strict "$stage/$APP_NAME.app"; then
        rm -rf "$stage"
        return 1
    fi
    if [[ -e "$apps/$APP_NAME.app" ]]; then mv "$apps/$APP_NAME.app" "$stage/previous.app"; fi
    if ! mv "$stage/$APP_NAME.app" "$apps/$APP_NAME.app"; then
        if [[ -d "$stage/previous.app" ]]; then mv "$stage/previous.app" "$apps/$APP_NAME.app"; fi
        return 1
    fi
    rm -rf "$stage"
    echo "已安装  $apps/$APP_NAME.app"
}
