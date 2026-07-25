#!/bin/bash
# Claude Code Stop Hook - セッション完了時刻を記録
# claude-monitor 用: $STATE_DIR/stop-<session_id> に完了時刻(epoch)を1行書き出す。
# 検知の主は `claude agents --json`。この hook は DONE の起点時刻を補助的に提供する。

INPUT=$(cat)

# 無限ループ防止
STOP_ACTIVE=$(echo "$INPUT" | jq -r '.stop_hook_active // false')
if [ "$STOP_ACTIVE" = "true" ]; then
  exit 0
fi

# session_id を取得（空なら何もしない）
SESSION_ID=$(echo "$INPUT" | jq -r '.session_id // empty')
if [ -z "$SESSION_ID" ]; then
  exit 0
fi

# 状態ファイルに完了時刻(epoch)を1行で書き出し
STATE_DIR="${CLAUDE_MONITOR_STATE_DIR:-${TMPDIR}claude-monitor-state}"
mkdir -p "$STATE_DIR"
date '+%s' > "$STATE_DIR/stop-$SESSION_ID"

exit 0
