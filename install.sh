#!/bin/bash
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
BIN_DIR="$SCRIPT_DIR/bin"
STATE_DIR="${CLAUDE_MONITOR_STATE_DIR:-${TMPDIR}claude-monitor-state}"
SETTINGS="${CLAUDE_MONITOR_SETTINGS:-$HOME/.claude/settings.json}"
STOP_HOOK_CMD="$BIN_DIR/claude-stop-hook.sh"
PERM_HOOK_CMD="$BIN_DIR/claude-permission-hook.sh"
RC_MARKER="# claude-monitor"

echo "==> Installing claude-monitor..."

# 1. Make scripts executable
chmod +x "$BIN_DIR/claude-monitor.sh"
chmod +x "$BIN_DIR/claude-stop-hook.sh"
chmod +x "$BIN_DIR/claude-permission-hook.sh"
chmod +x "$BIN_DIR/claude-monitor-window.sh"

# 2. Create state directory
mkdir -p "$STATE_DIR"
echo "  State directory: $STATE_DIR"

# 3. Add hooks (Stop / PermissionRequest) to settings.json
if [ ! -f "$SETTINGS" ]; then
  echo '{}' > "$SETTINGS"
fi

# jq は既存設定を保持したままマージするのに必須
if ! command -v jq &>/dev/null; then
  echo "ERROR: jq is required. Install with: brew install jq"
  exit 1
fi

# 既存設定を保持したまま深くマージする jq プログラム（配列は連結）
DEEP_MERGE_JQ='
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
'

# hook ごとに個別に冪等登録する。
# v1 導入済み環境（Stop のみ登録済み）でも PermissionRequest を追記できるよう、
# 判定はスクリプト名単位で行う（Stop 一本の grep に依存しない）。
#
# 判定は 3 状態:
#   current … scriptName を含むエントリのコマンドが $hook_cmd と完全一致 → skip
#   stale   … scriptName を含むが不一致（v1 の死にパス等）→ 該当コマンドを $hook_cmd に置換して自己修復
#   absent  … scriptName を含むエントリなし → 追記
# いずれの場合も無関係エントリ・他イベントは保全する。
register_hook() {
  local event="$1" hook_cmd="$2" script_name="$3"

  local status
  status=$(jq -r --arg ev "$event" --arg sn "$script_name" --arg cmd "$hook_cmd" '
    [ .hooks[$ev][]?.hooks[]? | select((.command? // "") | contains($sn)) ] as $matches
    | if ($matches | length) == 0 then "absent"
      elif any($matches[]; .command == $cmd) then "current"
      else "stale" end
  ' "$SETTINGS" 2>/dev/null)

  if [ "$status" = "current" ]; then
    echo "  Hook($event): already registered"
    return
  fi

  if [ "$status" = "stale" ]; then
    # scriptName を含むコマンドだけを $hook_cmd に差し替える（他は素通し・他イベント不変）
    local healed
    healed=$(jq --arg ev "$event" --arg sn "$script_name" --arg cmd "$hook_cmd" '
      .hooks[$ev] |= map(
        .hooks |= map(
          if ((.command? // "") | contains($sn)) then .command = $cmd else . end
        )
      )
    ' "$SETTINGS")
    echo "$healed" > "$SETTINGS"
    echo "  Hook($event): updated stale path"
    return
  fi

  local hook_json merged
  hook_json=$(cat <<EOF
{
  "hooks": {
    "$event": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "$hook_cmd",
            "timeout": 5
          }
        ]
      }
    ]
  }
}
EOF
)

  merged=$(jq -s "$DEEP_MERGE_JQ" "$SETTINGS" <(echo "$hook_json"))
  echo "$merged" > "$SETTINGS"
  echo "  Hook($event): registered in $SETTINGS"
}

register_hook "Stop" "$STOP_HOOK_CMD" "claude-stop-hook.sh"
register_hook "PermissionRequest" "$PERM_HOOK_CMD" "claude-permission-hook.sh"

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
