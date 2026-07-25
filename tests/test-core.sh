#!/bin/bash
# tests/test-core.sh — lib/claude-monitor-core.sh + hook スクリプトのユニットテスト（v2 仕様）
#
# 仕様の真: design-contract.md §3 状態判定マトリクス + §4 正規語彙。
#   - セッション TSV v2（9列）: session_id name status cpu mem project started elapsed detail
#   - summary TSV v2（7列）:    total running wait done idle total_cpu total_mem
#   - cm_render_sessions <agents_json_path> <metrics_tsv_path> <now_epoch> を fixture で検証
#   - hook 2 本（stop / permission）を stdin fixture で検証
#
# Usage: bash tests/test-core.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
LIB_DIR="${SCRIPT_DIR}/../lib"
BIN_DIR="${SCRIPT_DIR}/../bin"
# shellcheck disable=SC1091
source "${LIB_DIR}/claude-monitor-core.sh"

# ---------------------------------------------------------------------------
# Test framework helpers
# ---------------------------------------------------------------------------

PASS_COUNT=0
FAIL_COUNT=0
SKIP_COUNT=0

assert_eq() {
  local label="$1"
  local expected="$2"
  local actual="$3"

  if [[ "$expected" == "$actual" ]]; then
    printf "  \033[32mPASS\033[0m %s\n" "$label"
    (( PASS_COUNT++ )) || true
  else
    printf "  \033[31mFAIL\033[0m %s\n" "$label"
    printf "       expected: [%s]\n" "$expected"
    printf "       actual:   [%s]\n" "$actual"
    (( FAIL_COUNT++ )) || true
  fi
}

skip() {
  printf "  \033[33mSKIP\033[0m %s\n" "$1"
  (( SKIP_COUNT++ )) || true
}

print_section() {
  printf "\n\033[1m--- %s ---\033[0m\n" "$1"
}

print_summary() {
  printf "\n\033[1m========================================\033[0m\n"
  if [[ "$FAIL_COUNT" -eq 0 ]]; then
    printf "\033[32m%d passed, %d failed, %d skipped\033[0m\n" "$PASS_COUNT" "$FAIL_COUNT" "$SKIP_COUNT"
  else
    printf "\033[31m%d passed, %d failed, %d skipped\033[0m\n" "$PASS_COUNT" "$FAIL_COUNT" "$SKIP_COUNT"
  fi
  printf "\033[1m========================================\033[0m\n"
}

# 固定の現在時刻（テスト全体で共有）
NOW=1785000000

# セッション TSV から session_id で行を選び、指定列を取り出す
#   $1: TSV 全体文字列 / $2: session_id / $3: 列番号（1..9）
q() {
  printf '%s\n' "$1" | awk -F'\t' -v sid="$2" -v c="$3" '$1==sid{print $c}'
}

# TSV の非空行数
count_rows() {
  printf '%s' "$1" | grep -c . || true
}

# 一時領域（fixture 置き場）
TEST_TMPDIR="$(mktemp -d)"
trap 'rm -rf "$TEST_TMPDIR"' EXIT

MT_EMPTY="${TEST_TMPDIR}/metrics-empty.tsv"
: > "$MT_EMPTY"

# ---------------------------------------------------------------------------
# cm_elapsed_fmt（既存踏襲）
# ---------------------------------------------------------------------------

print_section "cm_elapsed_fmt"

assert_eq "0秒 → 0s"     "0s"  "$(cm_elapsed_fmt 0)"
assert_eq "30秒 → 30s"   "30s" "$(cm_elapsed_fmt 30)"
assert_eq "59秒 → 59s"   "59s" "$(cm_elapsed_fmt 59)"
assert_eq "60秒 → 1m"    "1m"  "$(cm_elapsed_fmt 60)"
assert_eq "120秒 → 2m"   "2m"  "$(cm_elapsed_fmt 120)"
assert_eq "3599秒 → 59m" "59m" "$(cm_elapsed_fmt 3599)"
assert_eq "3600秒 → 1h"  "1h"  "$(cm_elapsed_fmt 3600)"
assert_eq "7200秒 → 2h"  "2h"  "$(cm_elapsed_fmt 7200)"
assert_eq "86399秒 → 23h" "23h" "$(cm_elapsed_fmt 86399)"
assert_eq "86400秒 → 1d" "1d"  "$(cm_elapsed_fmt 86400)"
assert_eq "172800秒 → 2d" "2d" "$(cm_elapsed_fmt 172800)"

# ---------------------------------------------------------------------------
# cm_render_sessions — 状態判定マトリクス（§3）
# ---------------------------------------------------------------------------

print_section "cm_render_sessions: 状態判定マトリクス"

# state ディレクトリ（stop-/perm- レコード）
STATE_A="${TEST_TMPDIR}/state-a"
mkdir -p "$STATE_A"
# WAIT: perm あり（waitingFor あり）→ elapsed = now - perm_epoch
printf '%s\nBash\n' "$(( NOW - 30 ))" > "${STATE_A}/perm-wait-a"
# WAIT: waitingFor 欠落 → detail は perm の tool_name
printf '%s\nEdit\n' "$(( NOW - 45 ))" > "${STATE_A}/perm-wait-b"
# WAIT: perm_epoch が未来 → elapsed 負値クランプ 0
printf '%s\nAskUserQuestion\n' "$(( NOW + 100 ))" > "${STATE_A}/perm-wait-clamp"
# DONE: stop レコード
printf '%s\n' "$(( NOW - 120 ))" > "${STATE_A}/stop-done-a"
# DONE: stop_epoch が未来 → 負値クランプ 0
printf '%s\n' "$(( NOW + 50 ))" > "${STATE_A}/stop-done-clamp"

AJ_A="${TEST_TMPDIR}/agents-a.json"
cat > "$AJ_A" <<'EOF'
[
  {"pid":1001,"sessionId":"wait-a","name":"sess-wait-a","status":"waiting","waitingFor":"permission prompt","cwd":"/Users/takuya/projects/proj-a","startedAt":1784897173206},
  {"pid":1002,"sessionId":"wait-b","name":"sess-wait-b","status":"waiting","cwd":"/Users/takuya/projects/proj-b","startedAt":1784897173206},
  {"pid":1003,"sessionId":"wait-c","name":"sess-wait-c","status":"idle","state":"blocked","cwd":"/Users/takuya/projects/proj-c","startedAt":1784897173206},
  {"pid":1004,"sessionId":"wait-clamp","name":"sess-wait-clamp","status":"waiting","waitingFor":"input needed","cwd":"/Users/takuya/projects/proj-d","startedAt":1784897173206},
  {"pid":1005,"sessionId":"run-busy","name":"sess-run-busy","status":"busy","cwd":"/Users/takuya/projects/proj-e","startedAt":1784897173206},
  {"pid":1006,"sessionId":"run-gen","name":"sess-run-gen","status":"generating","cwd":"/Users/takuya/projects/proj-f","startedAt":1784897173206},
  {"pid":1007,"sessionId":"done-a","name":"sess-done-a","status":"idle","cwd":"/Users/takuya/projects/proj-g","startedAt":1784897173206},
  {"pid":1008,"sessionId":"done-clamp","name":"sess-done-clamp","status":"idle","cwd":"/Users/takuya/projects/proj-h","startedAt":1784897173206},
  {"pid":1009,"sessionId":"idle-a","name":"sess-idle-a","status":"idle","cwd":"/Users/takuya/projects/proj-i","startedAt":1784897173206},
  {"pid":1010,"sessionId":"idle-missing","name":"sess-idle-missing","cwd":"/Users/takuya/projects/proj-j","startedAt":1784897173206},
  {"pid":1011,"sessionId":"idle-unknown","name":"sess-idle-unknown","status":"frobnicate","cwd":"/Users/takuya/projects/proj-k","startedAt":1784897173206}
]
EOF

OUT_A="$(CLAUDE_MONITOR_STATE_DIR="$STATE_A" cm_render_sessions "$AJ_A" "$MT_EMPTY" "$NOW" 2>/dev/null || true)"

# WAIT (1): waitingFor あり + perm あり
assert_eq "WAIT waitingFor: status"  "WAIT"              "$(q "$OUT_A" wait-a 3)"
assert_eq "WAIT waitingFor: detail"  "permission prompt" "$(q "$OUT_A" wait-a 9)"
assert_eq "WAIT waitingFor: elapsed" "30"                "$(q "$OUT_A" wait-a 8)"
# WAIT (1): waitingFor 欠落 → detail は perm tool_name
assert_eq "WAIT no-waitingFor: status"  "WAIT" "$(q "$OUT_A" wait-b 3)"
assert_eq "WAIT no-waitingFor: detail"  "Edit" "$(q "$OUT_A" wait-b 9)"
assert_eq "WAIT no-waitingFor: elapsed" "45"   "$(q "$OUT_A" wait-b 8)"
# WAIT (1): state=blocked / waitingFor 欠落 / perm なし → detail="blocked"（§3 改訂）・elapsed 空
assert_eq "WAIT blocked: status"  "WAIT"    "$(q "$OUT_A" wait-c 3)"
assert_eq "WAIT blocked: detail"  "blocked" "$(q "$OUT_A" wait-c 9)"
assert_eq "WAIT blocked: elapsed" ""        "$(q "$OUT_A" wait-c 8)"
# WAIT (1): perm_epoch 未来 → elapsed クランプ 0
assert_eq "WAIT clamp: status"  "WAIT"         "$(q "$OUT_A" wait-clamp 3)"
assert_eq "WAIT clamp: detail"  "input needed" "$(q "$OUT_A" wait-clamp 9)"
assert_eq "WAIT clamp: elapsed" "0"            "$(q "$OUT_A" wait-clamp 8)"

# RUN (2): busy / generating
assert_eq "RUN busy: status"   "RUN" "$(q "$OUT_A" run-busy 3)"
assert_eq "RUN busy: elapsed"  ""    "$(q "$OUT_A" run-busy 8)"
assert_eq "RUN busy: detail"   ""    "$(q "$OUT_A" run-busy 9)"
assert_eq "RUN generating: status" "RUN" "$(q "$OUT_A" run-gen 3)"

# DONE (3): idle + stop レコード
assert_eq "DONE: status"  "DONE" "$(q "$OUT_A" done-a 3)"
assert_eq "DONE: elapsed" "120"  "$(q "$OUT_A" done-a 8)"
assert_eq "DONE: detail"  ""     "$(q "$OUT_A" done-a 9)"
# DONE: stop_epoch 未来 → elapsed クランプ 0
assert_eq "DONE clamp: status"  "DONE" "$(q "$OUT_A" done-clamp 3)"
assert_eq "DONE clamp: elapsed" "0"    "$(q "$OUT_A" done-clamp 8)"

# idle (4): idle + stop レコードなし
assert_eq "idle no-stop: status"  "idle" "$(q "$OUT_A" idle-a 3)"
assert_eq "idle no-stop: elapsed" ""     "$(q "$OUT_A" idle-a 8)"
assert_eq "idle no-stop: detail"  ""     "$(q "$OUT_A" idle-a 9)"
# idle (5): status 欠落 → idle
assert_eq "idle status欠落: status" "idle" "$(q "$OUT_A" idle-missing 3)"
# idle (5): 未知 status → idle
assert_eq "idle 未知status: status" "idle" "$(q "$OUT_A" idle-unknown 3)"

# ---------------------------------------------------------------------------
# cm_render_sessions — 列導出（name / cpu / mem / project）
# ---------------------------------------------------------------------------

print_section "cm_render_sessions: 列導出"

AJ_B="${TEST_TMPDIR}/agents-b.json"
cat > "$AJ_B" <<'EOF'
[
  {"pid":1012,"sessionId":"abcdef1234567890","status":"idle","cwd":"/Users/takuya/projects/proj-nf","startedAt":1784897173206},
  {"pid":34151,"sessionId":"metrics-present","name":"sess-metrics","status":"idle","cwd":"/Users/takuya/projects/proj-m","startedAt":1784897173206},
  {"pid":99999,"sessionId":"metrics-missing","name":"sess-nometrics","status":"idle","cwd":"/Users/takuya/projects/proj-n","startedAt":1784897173206},
  {"pid":1015,"sessionId":"proj-var","name":"sess-var","status":"idle","cwd":"/private/var/folders/xx/yy","startedAt":1784897173206},
  {"pid":1016,"sessionId":"proj-nocwd","name":"sess-nocwd","status":"idle","startedAt":1784897173206},
  {"pid":1017,"sessionId":"nametab","name":"foo\tbar","status":"idle","cwd":"/Users/takuya/projects/proj-nt","startedAt":1784897173206},
  {"pid":1018,"sessionId":"projtab","name":"sess-pt","status":"idle","cwd":"/Users/takuya/projects/pa\tth","startedAt":1784897173206}
]
EOF

MT_B="${TEST_TMPDIR}/metrics-b.tsv"
printf '34151\t23.1\t5.2\n' > "$MT_B"

OUT_B="$(cm_render_sessions "$AJ_B" "$MT_B" "$NOW" 2>/dev/null || true)"

# name 欠落 → sessionId 先頭 8 文字
assert_eq "name 欠落 → sid先頭8字" "abcdef12" "$(q "$OUT_B" abcdef1234567890 2)"
# metrics あり → pid join で cpu/mem
assert_eq "metrics あり: name" "sess-metrics" "$(q "$OUT_B" metrics-present 2)"
assert_eq "metrics あり: cpu"  "23.1"         "$(q "$OUT_B" metrics-present 4)"
assert_eq "metrics あり: mem"  "5.2"          "$(q "$OUT_B" metrics-present 5)"
assert_eq "metrics あり: project" "proj-m"    "$(q "$OUT_B" metrics-present 6)"
# metrics なし → 0.0
assert_eq "metrics なし: cpu" "0.0" "$(q "$OUT_B" metrics-missing 4)"
assert_eq "metrics なし: mem" "0.0" "$(q "$OUT_B" metrics-missing 5)"
# project: /private/var 配下 → "-"
assert_eq "project /var配下 → -" "-" "$(q "$OUT_B" proj-var 6)"
# project: cwd 欠落 → "-"
assert_eq "project cwd欠落 → -" "-" "$(q "$OUT_B" proj-nocwd 6)"
# name 内タブ → 空白に無害化
assert_eq "name タブ無害化" "foo bar" "$(q "$OUT_B" nametab 2)"
# project 内タブ → 空白に無害化
assert_eq "project タブ無害化" "pa th" "$(q "$OUT_B" projtab 6)"

# ---------------------------------------------------------------------------
# cm_render_sessions — 防御系（空/不正 JSON / sessionId 欠落スキップ）
# ---------------------------------------------------------------------------

print_section "cm_render_sessions: 防御系"

AJ_EMPTY="${TEST_TMPDIR}/agents-empty.json"
printf '[]\n' > "$AJ_EMPTY"
OUT_EMPTY="$(cm_render_sessions "$AJ_EMPTY" "$MT_EMPTY" "$NOW" 2>/dev/null || true)"
assert_eq "空 JSON [] → 出力なし" "" "$OUT_EMPTY"
if cm_render_sessions "$AJ_EMPTY" "$MT_EMPTY" "$NOW" >/dev/null 2>&1; then
  assert_eq "空 JSON [] → rc 0" "0" "0"
else
  assert_eq "空 JSON [] → rc 0" "0" "nonzero"
fi

AJ_BAD="${TEST_TMPDIR}/agents-bad.json"
printf '{not valid json' > "$AJ_BAD"
OUT_BAD="$(cm_render_sessions "$AJ_BAD" "$MT_EMPTY" "$NOW" 2>/dev/null || true)"
assert_eq "不正 JSON → 出力なし" "" "$OUT_BAD"
if cm_render_sessions "$AJ_BAD" "$MT_EMPTY" "$NOW" >/dev/null 2>&1; then
  assert_eq "不正 JSON → rc 0" "0" "0"
else
  assert_eq "不正 JSON → rc 0" "0" "nonzero"
fi

# 存在しない agents ファイル → 出力なし・rc 0
OUT_NOFILE="$(cm_render_sessions "${TEST_TMPDIR}/does-not-exist.json" "$MT_EMPTY" "$NOW" 2>/dev/null || true)"
assert_eq "agents ファイル不在 → 出力なし" "" "$OUT_NOFILE"

# sessionId 欠落エントリはスキップ（有効1件のみ残る）
AJ_SKIP="${TEST_TMPDIR}/agents-skip.json"
cat > "$AJ_SKIP" <<'EOF'
[
  {"pid":2001,"sessionId":"valid-1","name":"v1","status":"idle","cwd":"/Users/takuya/projects/p","startedAt":1784897173206},
  {"pid":2002,"name":"no-sid","status":"idle","cwd":"/Users/takuya/projects/p","startedAt":1784897173206}
]
EOF
OUT_SKIP="$(cm_render_sessions "$AJ_SKIP" "$MT_EMPTY" "$NOW" 2>/dev/null || true)"
assert_eq "sessionId 欠落スキップ: 行数1" "1"       "$(count_rows "$OUT_SKIP")"
assert_eq "sessionId 欠落スキップ: 残存sid" "valid-1" "$(q "$OUT_SKIP" valid-1 1)"

# ---------------------------------------------------------------------------
# cm_compute_summary（7列）
# ---------------------------------------------------------------------------

print_section "cm_compute_summary（7列）"

# 複数行 TSV v2（9列）入力: RUN/WAIT/DONE/idle 各1
MULTI_INPUT="$(printf 's1\tn1\tRUN\t23.1\t5.2\tproj\t10:22\t\t\ns2\tn2\tWAIT\t0.5\t3.1\tother\t09:15\t720\tpermission prompt\ns3\tn3\tDONE\t1.5\t4.0\tp\t08:00\t300\t\ns4\tn4\tidle\t0.3\t2.0\t-\t11:00\t\t')"
MULTI_RESULT="$(printf '%s\n' "$MULTI_INPUT" | cm_compute_summary)"
assert_eq "複数行: total=4"       "4"    "$(printf '%s' "$MULTI_RESULT" | cut -f1)"
assert_eq "複数行: running=1"     "1"    "$(printf '%s' "$MULTI_RESULT" | cut -f2)"
assert_eq "複数行: wait=1"        "1"    "$(printf '%s' "$MULTI_RESULT" | cut -f3)"
assert_eq "複数行: done=1"        "1"    "$(printf '%s' "$MULTI_RESULT" | cut -f4)"
assert_eq "複数行: idle=1"        "1"    "$(printf '%s' "$MULTI_RESULT" | cut -f5)"
assert_eq "複数行: total_cpu=25.4" "25.4" "$(printf '%s' "$MULTI_RESULT" | cut -f6)"
assert_eq "複数行: total_mem=14.3" "14.3" "$(printf '%s' "$MULTI_RESULT" | cut -f7)"
# 7列であること（8列目は存在しない）
assert_eq "複数行: 8列目なし" "" "$(printf '%s' "$MULTI_RESULT" | cut -f8)"

# 空入力 → 全0
EMPTY_RESULT="$(printf '' | cm_compute_summary)"
assert_eq "空入力: total=0"        "0"   "$(printf '%s' "$EMPTY_RESULT" | cut -f1)"
assert_eq "空入力: running=0"      "0"   "$(printf '%s' "$EMPTY_RESULT" | cut -f2)"
assert_eq "空入力: wait=0"         "0"   "$(printf '%s' "$EMPTY_RESULT" | cut -f3)"
assert_eq "空入力: done=0"         "0"   "$(printf '%s' "$EMPTY_RESULT" | cut -f4)"
assert_eq "空入力: idle=0"         "0"   "$(printf '%s' "$EMPTY_RESULT" | cut -f5)"
assert_eq "空入力: total_cpu=0.0"  "0.0" "$(printf '%s' "$EMPTY_RESULT" | cut -f6)"
assert_eq "空入力: total_mem=0.0"  "0.0" "$(printf '%s' "$EMPTY_RESULT" | cut -f7)"

# 1行入力（DONE）
SINGLE_INPUT="$(printf 's5\tn5\tDONE\t1.5\t4.0\ttest\t08:00\t300\t')"
SINGLE_RESULT="$(printf '%s\n' "$SINGLE_INPUT" | cm_compute_summary)"
assert_eq "1行: total=1"       "1"   "$(printf '%s' "$SINGLE_RESULT" | cut -f1)"
assert_eq "1行: running=0"     "0"   "$(printf '%s' "$SINGLE_RESULT" | cut -f2)"
assert_eq "1行: wait=0"        "0"   "$(printf '%s' "$SINGLE_RESULT" | cut -f3)"
assert_eq "1行: done=1"        "1"   "$(printf '%s' "$SINGLE_RESULT" | cut -f4)"
assert_eq "1行: idle=0"        "0"   "$(printf '%s' "$SINGLE_RESULT" | cut -f5)"
assert_eq "1行: total_cpu=1.5" "1.5" "$(printf '%s' "$SINGLE_RESULT" | cut -f6)"
assert_eq "1行: total_mem=4.0" "4.0" "$(printf '%s' "$SINGLE_RESULT" | cut -f7)"

# 空行スキップ（§5.1 追補: 空行は集計対象に含めない）
# 空行のみの入力 → total=0（幻の idle を数えない）
BLANK_ONLY_RESULT="$(printf '\n' | cm_compute_summary)"
assert_eq "空行のみ: 行全体が全0" "$(printf '0\t0\t0\t0\t0\t0.0\t0.0')" "$BLANK_ONLY_RESULT"
assert_eq "空行のみ: total=0"       "0"   "$(printf '%s' "$BLANK_ONLY_RESULT" | cut -f1)"
assert_eq "空行のみ: idle=0"        "0"   "$(printf '%s' "$BLANK_ONLY_RESULT" | cut -f5)"
assert_eq "空行のみ: total_cpu=0.0" "0.0" "$(printf '%s' "$BLANK_ONLY_RESULT" | cut -f6)"

# 複数の空行のみ → total=0
MULTI_BLANK_RESULT="$(printf '\n\n\n' | cm_compute_summary)"
assert_eq "空行3つ: total=0" "0" "$(printf '%s' "$MULTI_BLANK_RESULT" | cut -f1)"
assert_eq "空行3つ: idle=0"  "0" "$(printf '%s' "$MULTI_BLANK_RESULT" | cut -f5)"

# セッション行 + 末尾空行 → 空行は数えられない（total=1・idle=0）
TRAIL_BLANK_RESULT="$(printf 's1\tn1\tRUN\t23.1\t5.2\tproj\t10:22\t\t\n\n' | cm_compute_summary)"
assert_eq "末尾空行: total=1"       "1"    "$(printf '%s' "$TRAIL_BLANK_RESULT" | cut -f1)"
assert_eq "末尾空行: running=1"     "1"    "$(printf '%s' "$TRAIL_BLANK_RESULT" | cut -f2)"
assert_eq "末尾空行: idle=0"        "0"    "$(printf '%s' "$TRAIL_BLANK_RESULT" | cut -f5)"
assert_eq "末尾空行: total_cpu=23.1" "23.1" "$(printf '%s' "$TRAIL_BLANK_RESULT" | cut -f6)"

# 行間の空行も数えない（total=2・idle=1、幻の idle を足さない）
MID_BLANK_RESULT="$(printf 's1\tn1\tRUN\t23.1\t5.2\tproj\t10:22\t\t\n\ns2\tn2\tidle\t0.3\t2.0\t-\t11:00\t\t\n' | cm_compute_summary)"
assert_eq "行間空行: total=2"   "2" "$(printf '%s' "$MID_BLANK_RESULT" | cut -f1)"
assert_eq "行間空行: running=1" "1" "$(printf '%s' "$MID_BLANK_RESULT" | cut -f2)"
assert_eq "行間空行: idle=1"    "1" "$(printf '%s' "$MID_BLANK_RESULT" | cut -f5)"

# ---------------------------------------------------------------------------
# hook スクリプト: claude-stop-hook.sh
# ---------------------------------------------------------------------------

print_section "claude-stop-hook.sh"

STOP_HOOK="${BIN_DIR}/claude-stop-hook.sh"

# 正常系: stop-<session_id> に epoch を書く
SD1="${TEST_TMPDIR}/stop-state-1"
mkdir -p "$SD1"
printf '{"session_id":"stop-sid-1","hook_event_name":"Stop"}' \
  | CLAUDE_MONITOR_STATE_DIR="$SD1" bash "$STOP_HOOK" >/dev/null 2>&1 || true
assert_eq "stop正常: ファイル生成" "yes" "$( [ -f "${SD1}/stop-stop-sid-1" ] && echo yes || echo no )"
assert_eq "stop正常: 1行目が数値epoch" "num" \
  "$( [[ "$(sed -n '1p' "${SD1}/stop-stop-sid-1" 2>/dev/null)" =~ ^[0-9]+$ ]] && echo num || echo notnum )"

# 正常系: stdout に何も出さない
STOP_OUT="$(printf '{"session_id":"stop-sid-out","hook_event_name":"Stop"}' \
  | CLAUDE_MONITOR_STATE_DIR="$SD1" bash "$STOP_HOOK" 2>/dev/null || true)"
assert_eq "stop正常: stdout 無出力" "" "$STOP_OUT"

# ガード: stop_hook_active=true → 何も書かない
SD2="${TEST_TMPDIR}/stop-state-2"
mkdir -p "$SD2"
printf '{"session_id":"guard-sid","stop_hook_active":true,"hook_event_name":"Stop"}' \
  | CLAUDE_MONITOR_STATE_DIR="$SD2" bash "$STOP_HOOK" >/dev/null 2>&1 || true
assert_eq "stop ガード: stop_hook_active で未生成" "no" \
  "$( [ -f "${SD2}/stop-guard-sid" ] && echo yes || echo no )"

# ガード: session_id 空 → 何も書かない
SD3="${TEST_TMPDIR}/stop-state-3"
mkdir -p "$SD3"
printf '{"hook_event_name":"Stop"}' \
  | CLAUDE_MONITOR_STATE_DIR="$SD3" bash "$STOP_HOOK" >/dev/null 2>&1 || true
assert_eq "stop ガード: session_id 空で未生成" "0" \
  "$(find "$SD3" -mindepth 1 -maxdepth 1 -name 'stop-*' 2>/dev/null | wc -l | tr -d ' ')"

# ---------------------------------------------------------------------------
# hook スクリプト: claude-permission-hook.sh
# ---------------------------------------------------------------------------

print_section "claude-permission-hook.sh"

PERM_HOOK="${BIN_DIR}/claude-permission-hook.sh"

# 正常系: perm-<session_id> に epoch と tool_name（2行）を書く
PD1="${TEST_TMPDIR}/perm-state-1"
mkdir -p "$PD1"
printf '{"session_id":"perm-sid-1","tool_name":"Bash","tool_input":{"command":"printenv"},"hook_event_name":"PermissionRequest"}' \
  | CLAUDE_MONITOR_STATE_DIR="$PD1" bash "$PERM_HOOK" >/dev/null 2>&1 || true
assert_eq "perm正常: ファイル生成" "yes" "$( [ -f "${PD1}/perm-perm-sid-1" ] && echo yes || echo no )"
assert_eq "perm正常: 1行目が数値epoch" "num" \
  "$( [[ "$(sed -n '1p' "${PD1}/perm-perm-sid-1" 2>/dev/null)" =~ ^[0-9]+$ ]] && echo num || echo notnum )"
assert_eq "perm正常: 2行目が tool_name" "Bash" "$(sed -n '2p' "${PD1}/perm-perm-sid-1" 2>/dev/null)"

# 正常系: stdout に絶対に何も出力しない（許可判定汚染防止）
PERM_OUT="$(printf '{"session_id":"perm-sid-out","tool_name":"Edit","hook_event_name":"PermissionRequest"}' \
  | CLAUDE_MONITOR_STATE_DIR="$PD1" bash "$PERM_HOOK" 2>/dev/null || true)"
assert_eq "perm正常: stdout 無出力" "" "$PERM_OUT"

# ガード: session_id 空 → 何も書かない
PD2="${TEST_TMPDIR}/perm-state-2"
mkdir -p "$PD2"
printf '{"tool_name":"Bash","hook_event_name":"PermissionRequest"}' \
  | CLAUDE_MONITOR_STATE_DIR="$PD2" bash "$PERM_HOOK" >/dev/null 2>&1 || true
assert_eq "perm ガード: session_id 空で未生成" "0" \
  "$(find "$PD2" -mindepth 1 -maxdepth 1 -name 'perm-*' 2>/dev/null | wc -l | tr -d ' ')"

# ---------------------------------------------------------------------------
# install.sh: hook ごとの個別冪等判定（v2 install.sh がある場合のみ）
# ---------------------------------------------------------------------------

print_section "install.sh: hook 個別冪等判定"

INSTALL_SH="${SCRIPT_DIR}/../install.sh"
if [ -f "$INSTALL_SH" ] && grep -q 'claude-permission-hook.sh' "$INSTALL_SH"; then
  # Stop hook のみ登録済みの settings.json を用意 → install 実行で permission hook が追記されること
  ISET="${TEST_TMPDIR}/settings.json"
  cat > "$ISET" <<'EOF'
{
  "hooks": {
    "Stop": [
      { "hooks": [ { "type": "command", "command": "/path/to/claude-stop-hook.sh" } ] }
    ],
    "PreToolUse": [
      { "hooks": [ { "type": "command", "command": "/other/existing-hook.sh" } ] }
    ]
  }
}
EOF
  # HOME を一時ディレクトリに隔離し、install.sh の PATH 追記で実 ~/.zshrc を汚さない
  mkdir -p "${TEST_TMPDIR}/home-a"
  HOME="${TEST_TMPDIR}/home-a" SHELL="/bin/zsh" CLAUDE_MONITOR_SETTINGS="$ISET" \
    bash "$INSTALL_SH" >/dev/null 2>&1 || true
  assert_eq "install: PermissionRequest 追記" "yes" \
    "$(grep -q 'claude-permission-hook.sh' "$ISET" && echo yes || echo no)"
  assert_eq "install: 既存の他 hook を保持" "yes" \
    "$(grep -q 'existing-hook.sh' "$ISET" && echo yes || echo no)"

  # --- stale パスの自己修復（v1 死にパスエントリを実パスに更新） ---
  # scriptName を含むが実パスと不一致な複合コマンドを登録済みの環境を用意。
  ISET2="${TEST_TMPDIR}/settings-stale.json"
  cat > "$ISET2" <<'EOF'
{
  "hooks": {
    "Stop": [
      { "hooks": [ { "type": "command", "command": "test -x /Applications/ClaudeMonitor.app/Contents/Resources/Scripts/claude-stop-hook.sh && /Applications/ClaudeMonitor.app/Contents/Resources/Scripts/claude-stop-hook.sh || true" } ] }
    ],
    "PreToolUse": [
      { "hooks": [ { "type": "command", "command": "/other/existing-hook.sh" } ] }
    ]
  }
}
EOF
  mkdir -p "${TEST_TMPDIR}/home-b"
  HOME="${TEST_TMPDIR}/home-b" SHELL="/bin/zsh" CLAUDE_MONITOR_SETTINGS="$ISET2" \
    bash "$INSTALL_SH" >/dev/null 2>&1 || true

  REAL_STOP_CMD="$(cd "${SCRIPT_DIR}/.." && pwd)/bin/claude-stop-hook.sh"
  assert_eq "install stale: Stop コマンドが実パスに更新" "$REAL_STOP_CMD" \
    "$(jq -r '.hooks.Stop[].hooks[].command | select(contains("claude-stop-hook.sh"))' "$ISET2")"
  assert_eq "install stale: 複合コマンド(test -x)が除去" "no" \
    "$(grep -q 'test -x' "$ISET2" && echo yes || echo no)"
  assert_eq "install stale: PermissionRequest 追記" "yes" \
    "$(grep -q 'claude-permission-hook.sh' "$ISET2" && echo yes || echo no)"
  assert_eq "install stale: 他 hook を保持" "yes" \
    "$(grep -q 'existing-hook.sh' "$ISET2" && echo yes || echo no)"

  # 再実行で冪等（既に実パス = current なので変化しない） ---
  BEFORE_IDEMPOTENT="$(cat "$ISET2")"
  HOME="${TEST_TMPDIR}/home-b" SHELL="/bin/zsh" CLAUDE_MONITOR_SETTINGS="$ISET2" \
    bash "$INSTALL_SH" >/dev/null 2>&1 || true
  assert_eq "install stale: 再実行で冪等" "$BEFORE_IDEMPOTENT" "$(cat "$ISET2")"
else
  skip "install.sh が v2 未対応（Wave 2 で有効化）"
fi

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------

print_summary

[[ "$FAIL_COUNT" -eq 0 ]]
