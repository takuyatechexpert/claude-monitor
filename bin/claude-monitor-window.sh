#!/bin/zsh
# Claude Code Monitor - 別ウィンドウで起動するラッパー
# Usage:
#   claude-monitor-window.sh        # 新しいターミナルウィンドウで watch mode 起動
#   claude-monitor-window.sh -w 5   # 5秒間隔で起動

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
MONITOR="$SCRIPT_DIR/claude-monitor.sh"
INTERVAL=${2:-2}

# watch 引数を構築
ARGS="--watch $INTERVAL"

# ── ターミナルアプリを検出して新規ウィンドウで起動 ──
if [[ "$1" == "--app" ]]; then
    # 明示指定: --app iTerm2 / --app Terminal
    APP="$2"
    ARGS="${@:3}"
    [[ -z "$ARGS" ]] && ARGS="--watch 2"
elif osascript -e 'id of application "iTerm2"' &>/dev/null 2>&1; then
    APP="iTerm2"
elif osascript -e 'id of application "iTerm"' &>/dev/null 2>&1; then
    APP="iTerm"
else
    APP="Terminal"
fi

case "$APP" in
    iTerm2|iTerm)
        osascript <<EOF
tell application "$APP"
    activate
    set newWindow to (create window with default profile)
    tell current session of newWindow
        write text "$MONITOR $ARGS"
    end tell
end tell
EOF
        ;;
    Terminal)
        # open -a Terminal で起動すればデフォルトウィンドウ問題を回避できる
        # ただし引数を渡せないため、一時スクリプトを生成して実行する
        # ウィンドウサイズ（環境変数でカスタマイズ可能）
        WIN_COLS=${CLAUDE_MONITOR_COLS:-120}
        WIN_ROWS=${CLAUDE_MONITOR_ROWS:-40}

        LAUNCHER=$(mktemp "${TMPDIR}claude-monitor-launcher.XXXXXX")
        cat > "$LAUNCHER" <<SCRIPT
#!/bin/zsh
rm -f "$LAUNCHER"
# ウィンドウサイズを設定（エスケープシーケンス）
printf '\033[8;${WIN_ROWS};${WIN_COLS}t'
exec "$MONITOR" -w $INTERVAL
SCRIPT
        chmod +x "$LAUNCHER"
        open -a Terminal "$LAUNCHER"
        ;;
    *)
        echo "Error: 不明なアプリ '$APP'" >&2
        echo "Usage: $(basename $0) [--app iTerm2|Terminal] [-w interval]" >&2
        exit 1
        ;;
esac
