#!/bin/bash
# Claude Code PermissionRequest Hook - 承認待ち(WAIT)の開始時刻とツール名を記録
# claude-monitor 用: $STATE_DIR/perm-<session_id> に 1行目 epoch / 2行目 tool_name を書く。
#
# 重要: PermissionRequest hook の stdout は許可判定として解釈され得るため、
#       stdout には絶対に何も出力しない（jq の出力も含め全てファイルへ）。常に exit 0。

INPUT=$(cat)

# session_id を取得（空なら何もしない）
SESSION_ID=$(echo "$INPUT" | jq -r '.session_id // empty' 2>/dev/null)
if [ -z "$SESSION_ID" ]; then
  exit 0
fi

TOOL_NAME=$(echo "$INPUT" | jq -r '.tool_name // empty' 2>/dev/null)

# 状態ファイルに 1行目: epoch, 2行目: tool_name を書き出し（stdout 汚染厳禁）
STATE_DIR="${CLAUDE_MONITOR_STATE_DIR:-${TMPDIR}claude-monitor-state}"
mkdir -p "$STATE_DIR"
{
  date '+%s'
  echo "$TOOL_NAME"
} > "$STATE_DIR/perm-$SESSION_ID"

exit 0
