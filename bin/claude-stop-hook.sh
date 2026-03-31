#!/bin/bash
# Claude Code Stop Hook - セッション完了時に状態を記録
# claude-monitor 用: $STATE_DIR/<tty> に完了時刻(epoch)とtranscript_pathを書き出す

INPUT=$(cat)

# 無限ループ防止
STOP_ACTIVE=$(echo "$INPUT" | jq -r '.stop_hook_active // false')
if [ "$STOP_ACTIVE" = "true" ]; then
  exit 0
fi

# TTYを特定（親プロセスのTTYを取得）
TTY=$(ps -o tty= -p $PPID 2>/dev/null | tr -d ' ' | sed 's/^tty//')
if [ -z "$TTY" ] || [ "$TTY" = "??" ]; then
  TTY=$(ps -o tty= -p $(ps -o ppid= -p $PPID 2>/dev/null | tr -d ' ') 2>/dev/null | tr -d ' ' | sed 's/^tty//')
fi

if [ -z "$TTY" ] || [ "$TTY" = "??" ]; then
  exit 0
fi

# transcript_path を取得
TRANSCRIPT=$(echo "$INPUT" | jq -r '.transcript_path // ""')

# 状態ファイルに書き出し（1行目: epoch, 2行目: transcript_path）
STATE_DIR="${CLAUDE_MONITOR_STATE_DIR:-${TMPDIR}claude-monitor-state}"
mkdir -p "$STATE_DIR"

{
  date '+%s'
  echo "$TRANSCRIPT"
} > "$STATE_DIR/$TTY"

exit 0
