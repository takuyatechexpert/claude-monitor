#!/bin/bash
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
BIN_DIR="$SCRIPT_DIR/bin"
SETTINGS="$HOME/.claude/settings.json"
STATE_DIR="${CLAUDE_MONITOR_STATE_DIR:-${TMPDIR}claude-monitor-state}"
RC_MARKER="# claude-monitor"

echo "==> Uninstalling claude-monitor..."

# 1. Remove hook from settings.json
if command -v jq &>/dev/null && [ -f "$SETTINGS" ]; then
  if grep -q "claude-stop-hook.sh" "$SETTINGS" 2>/dev/null; then
    CLEANED=$(jq '
      if .hooks?.Stop then
        .hooks.Stop |= map(
          .hooks |= map(select(.command | test("claude-stop-hook") | not))
          | select(.hooks | length > 0)
        )
        | if .hooks.Stop | length == 0 then del(.hooks.Stop) else . end
        | if .hooks | length == 0 then del(.hooks) else . end
      else .
      end
    ' "$SETTINGS")
    echo "$CLEANED" > "$SETTINGS"
    echo "  Hook: removed from settings.json"
  else
    echo "  Hook: not found (skipped)"
  fi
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
