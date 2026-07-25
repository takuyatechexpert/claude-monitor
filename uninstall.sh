#!/bin/bash
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
BIN_DIR="$SCRIPT_DIR/bin"
SETTINGS="${CLAUDE_MONITOR_SETTINGS:-$HOME/.claude/settings.json}"
STATE_DIR="${CLAUDE_MONITOR_STATE_DIR:-${TMPDIR}claude-monitor-state}"
RC_MARKER="# claude-monitor"

echo "==> Uninstalling claude-monitor..."

# 1. Remove hooks (Stop / PermissionRequest) from settings.json
# hook ごとに個別除去する。他エントリ（ユーザーの既存 hook）は一切消さない。
remove_hook() {
  local event="$1" pattern="$2"
  if ! grep -q "$pattern" "$SETTINGS" 2>/dev/null; then
    echo "  Hook($event): not found (skipped)"
    return
  fi
  local cleaned
  cleaned=$(jq --arg ev "$event" --arg pat "$pattern" '
    if .hooks?[$ev] then
      .hooks[$ev] |= map(
        .hooks |= map(select(.command | test($pat) | not))
        | select(.hooks | length > 0)
      )
      | if .hooks[$ev] | length == 0 then del(.hooks[$ev]) else . end
      | if .hooks | length == 0 then del(.hooks) else . end
    else .
    end
  ' "$SETTINGS")
  echo "$cleaned" > "$SETTINGS"
  echo "  Hook($event): removed from settings.json"
}

if command -v jq &>/dev/null && [ -f "$SETTINGS" ]; then
  remove_hook "Stop" "claude-stop-hook"
  remove_hook "PermissionRequest" "claude-permission-hook"
fi

# 2. Remove PATH from shell rc files
remove_path() {
  local rc_file="$1"
  if [ -f "$rc_file" ] && grep -q "$RC_MARKER" "$rc_file" 2>/dev/null; then
    # Remove the marker line and the export line after it
    sed -i '' "/$RC_MARKER/{N;d;}" "$rc_file"
    # Remove trailing blank lines left behind
    sed -i '' -e :a -e '/^\n*$/{$d;N;ba' -e '}' "$rc_file"
    echo "  PATH: removed from $(basename "$rc_file")"
  fi
}

remove_path "$HOME/.zshrc"
remove_path "$HOME/.bashrc"

# 3. Clean up state files
if [ -d "$STATE_DIR" ]; then
  rm -rf "$STATE_DIR"
  echo "  State: removed $STATE_DIR"
fi

echo ""
echo "==> Done! Restart your shell to apply changes."
