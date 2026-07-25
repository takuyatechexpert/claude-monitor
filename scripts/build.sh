#!/bin/bash
# Claude Monitor — .app バンドルビルドスクリプト
# Usage:
#   ./scripts/build.sh           # ビルド + .app 作成
#   ./scripts/build.sh --zip     # ビルド + .app 作成 + zip パッケージング
#
# 出力:
#   build/ClaudeMonitor.app      # macOS アプリバンドル
#   build/ClaudeMonitor.zip      # (--zip 時) Homebrew Cask 配布用

set -euo pipefail

# ── ディレクトリ解決 ──
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
SWIFT_DIR="$PROJECT_ROOT/ClaudeMonitor"
BUILD_DIR="$PROJECT_ROOT/build"
APP_NAME="ClaudeMonitor"
APP_BUNDLE="$BUILD_DIR/${APP_NAME}.app"
BUNDLE_ID="com.claude-monitor.app"
VERSION="${VERSION:-1.0.0}"

# ── 色定義 ──
GREEN='\033[32m'
YELLOW='\033[33m'
RED='\033[31m'
RST='\033[0m'

info()  { printf "${GREEN}[OK]${RST} %s\n" "$1"; }
warn()  { printf "${YELLOW}[!!]${RST} %s\n" "$1"; }
err()   { printf "${RED}[NG]${RST} %s\n" "$1"; exit 1; }

# ── 前提チェック ──
command -v swift >/dev/null 2>&1 || err "swift が見つかりません。Xcode をインストールしてください"

if [ ! -f "$SWIFT_DIR/Package.swift" ]; then
    err "Package.swift が見つかりません: $SWIFT_DIR/Package.swift"
fi

echo "Claude Monitor Build Script"
echo "==========================="
echo "Version: $VERSION"
echo ""

# ── Step 1: Swift ビルド (release) ──
info "Swift release ビルド開始..."
cd "$SWIFT_DIR"
swift build -c release 2>&1
BINARY="$(swift build -c release --show-bin-path)/${APP_NAME}"

if [ ! -f "$BINARY" ]; then
    err "バイナリが見つかりません: $BINARY"
fi
info "ビルド成功: $BINARY"

# ── Step 2: .app バンドル構造の作成 ──
info ".app バンドルを作成中..."

rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources/Scripts"

# バイナリをコピー
cp "$BINARY" "$APP_BUNDLE/Contents/MacOS/${APP_NAME}"
info "バイナリをコピー"

# ── Step 3: Info.plist の生成 ──
cat > "$APP_BUNDLE/Contents/Info.plist" << PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key>
    <string>Claude Monitor</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleVersion</key>
    <string>${VERSION}</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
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
info "Info.plist を生成"

# ── Step 4: リソースのコピー ──

# clawd.png アイコン
if [ -f "$SWIFT_DIR/Resources/clawd.png" ]; then
    cp "$SWIFT_DIR/Resources/clawd.png" "$APP_BUNDLE/Contents/Resources/"
    info "clawd.png をコピー"
else
    warn "clawd.png が見つかりません: $SWIFT_DIR/Resources/clawd.png"
fi

# シェルスクリプト（実体をコピー、シンボリックリンクではない）
if [ -f "$PROJECT_ROOT/lib/claude-monitor-core.sh" ]; then
    cp "$PROJECT_ROOT/lib/claude-monitor-core.sh" "$APP_BUNDLE/Contents/Resources/Scripts/"
    chmod +x "$APP_BUNDLE/Contents/Resources/Scripts/claude-monitor-core.sh"
    info "claude-monitor-core.sh をコピー"
else
    err "claude-monitor-core.sh が見つかりません: $PROJECT_ROOT/lib/claude-monitor-core.sh"
fi

if [ -f "$PROJECT_ROOT/bin/claude-stop-hook.sh" ]; then
    cp "$PROJECT_ROOT/bin/claude-stop-hook.sh" "$APP_BUNDLE/Contents/Resources/Scripts/"
    chmod +x "$APP_BUNDLE/Contents/Resources/Scripts/claude-stop-hook.sh"
    info "claude-stop-hook.sh をコピー"
else
    err "claude-stop-hook.sh が見つかりません: $PROJECT_ROOT/bin/claude-stop-hook.sh"
fi

if [ -f "$PROJECT_ROOT/bin/claude-permission-hook.sh" ]; then
    cp "$PROJECT_ROOT/bin/claude-permission-hook.sh" "$APP_BUNDLE/Contents/Resources/Scripts/"
    chmod +x "$APP_BUNDLE/Contents/Resources/Scripts/claude-permission-hook.sh"
    info "claude-permission-hook.sh をコピー"
else
    err "claude-permission-hook.sh が見つかりません: $PROJECT_ROOT/bin/claude-permission-hook.sh"
fi

# ターミナル版 CLI もバンドルに含める（Open in Terminal 用）
if [ -f "$PROJECT_ROOT/bin/claude-monitor.sh" ]; then
    cp "$PROJECT_ROOT/bin/claude-monitor.sh" "$APP_BUNDLE/Contents/Resources/Scripts/"
    chmod +x "$APP_BUNDLE/Contents/Resources/Scripts/claude-monitor.sh"
    info "claude-monitor.sh をコピー"
fi

# ── Step 5: Quarantine 属性の除去 ──
xattr -dr com.apple.quarantine "$APP_BUNDLE" 2>/dev/null || true
info "Quarantine 属性を除去"

# ── 完了 ──
echo ""
info ".app バンドル作成完了: $APP_BUNDLE"

# バンドルの構造を表示
echo ""
echo "Contents:"
find "$APP_BUNDLE" -type f | sed "s|$BUILD_DIR/||" | sort | while read -r f; do
    echo "  $f"
done

# ── オプション: zip パッケージング ──
if [ "${1:-}" = "--zip" ]; then
    echo ""
    info "zip パッケージング中..."
    cd "$BUILD_DIR"
    rm -f "${APP_NAME}.zip"
    zip -r -q "${APP_NAME}.zip" "${APP_NAME}.app"

    # SHA256 ハッシュを計算
    SHA256=$(shasum -a 256 "${APP_NAME}.zip" | awk '{print $1}')

    info "zip 作成完了: $BUILD_DIR/${APP_NAME}.zip"
    info "SHA256: $SHA256"

    # Homebrew Cask Formula 用の情報を表示
    echo ""
    echo "=== Homebrew Cask Formula 情報 ==="
    echo "  url: https://github.com/<user>/claude-monitor/releases/download/v${VERSION}/${APP_NAME}.zip"
    echo "  sha256: $SHA256"
    echo "  version: $VERSION"
fi

echo ""
info "完了！"
