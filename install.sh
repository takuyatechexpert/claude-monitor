#!/bin/bash
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
BIN_DIR="$SCRIPT_DIR/bin"
STATE_DIR="${CLAUDE_MONITOR_STATE_DIR:-${TMPDIR}claude-monitor-state}"
SETTINGS="$HOME/.claude/settings.json"
HOOK_CMD="$BIN_DIR/claude-stop-hook.sh"
RC_MARKER="# claude-monitor"

echo "==> Installing claude-monitor..."

# 1. Make scripts executable
chmod +x "$BIN_DIR/claude-monitor.sh"
chmod +x "$BIN_DIR/claude-stop-hook.sh"
chmod +x "$BIN_DIR/claude-monitor-window.sh"

# 2. Create state directory
mkdir -p "$STATE_DIR"
echo "  State directory: $STATE_DIR"

# 3. Add Stop hook to ~/.claude/settings.json
if [ ! -f "$SETTINGS" ]; then
  echo '{}' > "$SETTINGS"
fi

# Check if hook already registered
if grep -q "claude-stop-hook.sh" "$SETTINGS" 2>/dev/null; then
  echo "  Hook: already registered"
else
  # Use jq to merge hook into existing settings
  if ! command -v jq &>/dev/null; then
    echo "ERROR: jq is required. Install with: brew install jq"
    exit 1
  fi

  HOOK_JSON=$(cat <<EOF
{
  "hooks": {
    "Stop": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "$HOOK_CMD",
            "timeout": 5
          }
        ]
      }
    ]
  }
}
EOF
)

  # Deep merge: preserve existing settings, add/append Stop hook
  MERGED=$(jq -s '
    def deep_merge:
      if length == 0 then null
      elif length == 1 then .[0]
      else
        .[0] as $a | .[1] as $b |
        if ($a | type) == "object" and ($b | type) == "object" then
          ($a | keys) + ($b | keys) | unique | map(
            . as $k |
            if ($a | has($k)) and ($b | has($k)) then
              {($k): ([$a[$k], $b[$k]] | deep_merge)}
            elif ($b | has($k)) then
              {($k): $b[$k]}
            else
              {($k): $a[$k]}
            end
          ) | add // {}
        elif ($a | type) == "array" and ($b | type) == "array" then
          $a + $b
        else
          $b
        end
      end;
    deep_merge
  ' "$SETTINGS" <(echo "$HOOK_JSON"))

  echo "$MERGED" > "$SETTINGS"
  echo "  Hook: registered in $SETTINGS"
fi

# 4. Add to shell PATH
add_path() {
  local rc_file="$1"
  if [ -f "$rc_file" ] && grep -q "$RC_MARKER" "$rc_file" 2>/dev/null; then
    echo "  PATH: already in $(basename "$rc_file")"
    return
  fi

  cat >> "$rc_file" <<EOF

$RC_MARKER
export PATH="$BIN_DIR:\$PATH"
EOF
  echo "  PATH: added to $(basename "$rc_file")"
}

# Detect shell and add to appropriate rc
current_shell=$(basename "$SHELL")
case "$current_shell" in
  zsh)  add_path "$HOME/.zshrc" ;;
  bash) add_path "$HOME/.bashrc" ;;
  *)    add_path "$HOME/.zshrc"
        add_path "$HOME/.bashrc" ;;
esac

echo ""
echo "==> Done! Restart your shell or run:"
echo "    export PATH=\"$BIN_DIR:\$PATH\""
echo ""
echo "Usage:"
echo "    claude-monitor.sh               # watch mode (1s interval, default)"
echo "    claude-monitor.sh -w 5          # watch mode (5s interval)"
echo "    claude-monitor.sh --once        # one-shot"
echo ""
echo "    claude-monitor-window.sh        # 別ウィンドウで watch mode 起動（iTerm2 / Terminal 自動判定）"
echo "    claude-monitor-window.sh -w 5   # 別ウィンドウで 5 秒間隔"
