#!/bin/bash
# tests/test-core.sh — lib/claude-monitor-core.sh のユニットテスト
#
# Usage: bash tests/test-core.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "${SCRIPT_DIR}/../lib/claude-monitor-core.sh"

# ---------------------------------------------------------------------------
# Test framework helpers
# ---------------------------------------------------------------------------

PASS_COUNT=0
FAIL_COUNT=0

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

print_section() {
  printf "\n\033[1m--- %s ---\033[0m\n" "$1"
}

print_summary() {
  printf "\n\033[1m========================================\033[0m\n"
  if [[ "$FAIL_COUNT" -eq 0 ]]; then
    printf "\033[32m%d passed, %d failed\033[0m\n" "$PASS_COUNT" "$FAIL_COUNT"
  else
    printf "\033[31m%d passed, %d failed\033[0m\n" "$PASS_COUNT" "$FAIL_COUNT"
  fi
  printf "\033[1m========================================\033[0m\n"
}

# ---------------------------------------------------------------------------
# cm_elapsed_fmt
# ---------------------------------------------------------------------------

print_section "cm_elapsed_fmt"

# 秒 (0-59)
assert_eq "0秒 → 0s"   "0s"  "$(cm_elapsed_fmt 0)"
assert_eq "30秒 → 30s"  "30s" "$(cm_elapsed_fmt 30)"
assert_eq "59秒 → 59s"  "59s" "$(cm_elapsed_fmt 59)"

# 分 (60-3599)
assert_eq "60秒 → 1m"    "1m"  "$(cm_elapsed_fmt 60)"
assert_eq "120秒 → 2m"   "2m"  "$(cm_elapsed_fmt 120)"
assert_eq "3599秒 → 59m" "59m" "$(cm_elapsed_fmt 3599)"

# 時 (3600-86399)
assert_eq "3600秒 → 1h"    "1h"  "$(cm_elapsed_fmt 3600)"
assert_eq "7200秒 → 2h"    "2h"  "$(cm_elapsed_fmt 7200)"
assert_eq "86399秒 → 23h"  "23h" "$(cm_elapsed_fmt 86399)"

# 日 (86400+)
assert_eq "86400秒 → 1d"   "1d"  "$(cm_elapsed_fmt 86400)"
assert_eq "172800秒 → 2d"  "2d"  "$(cm_elapsed_fmt 172800)"

# ---------------------------------------------------------------------------
# cm_check_stop_reason
# ---------------------------------------------------------------------------

print_section "cm_check_stop_reason"

# テスト用一時ディレクトリ
TEST_TMPDIR="$(mktemp -d)"
trap 'rm -rf "$TEST_TMPDIR"' EXIT

# --- transcript に tool_use → "wait" ---
STATE_TOOL_USE="${TEST_TMPDIR}/state_tool_use"
TRANSCRIPT_TOOL_USE="${TEST_TMPDIR}/transcript_tool_use.jsonl"
printf '1234567890\n%s\n' "$TRANSCRIPT_TOOL_USE" > "$STATE_TOOL_USE"
# JSONL: 最後の assistant message が tool_use（実際の transcript は .message.stop_reason）
printf '{"type":"assistant","message":{"stop_reason":"tool_use"}}\n' > "$TRANSCRIPT_TOOL_USE"

assert_eq "tool_use → wait" "wait" "$(cm_check_stop_reason "$STATE_TOOL_USE")"

# --- transcript に end_turn → "done" ---
STATE_END_TURN="${TEST_TMPDIR}/state_end_turn"
TRANSCRIPT_END_TURN="${TEST_TMPDIR}/transcript_end_turn.jsonl"
printf '1234567890\n%s\n' "$TRANSCRIPT_END_TURN" > "$STATE_END_TURN"
printf '{"type":"assistant","message":{"stop_reason":"end_turn"}}\n' > "$TRANSCRIPT_END_TURN"

assert_eq "end_turn → done" "done" "$(cm_check_stop_reason "$STATE_END_TURN")"

# --- state ファイル不在 → "unknown" ---
assert_eq "state不在 → unknown" "unknown" "$(cm_check_stop_reason "${TEST_TMPDIR}/nonexistent_state")"

# --- transcript ファイル不在 → "unknown" ---
STATE_NO_TRANSCRIPT="${TEST_TMPDIR}/state_no_transcript"
printf '1234567890\n%s\n' "${TEST_TMPDIR}/nonexistent_transcript.jsonl" > "$STATE_NO_TRANSCRIPT"

assert_eq "transcript不在 → unknown" "unknown" "$(cm_check_stop_reason "$STATE_NO_TRANSCRIPT")"

# --- 空の state ファイル → "unknown" ---
STATE_EMPTY="${TEST_TMPDIR}/state_empty"
touch "$STATE_EMPTY"

assert_eq "空state → unknown" "unknown" "$(cm_check_stop_reason "$STATE_EMPTY")"

# ---------------------------------------------------------------------------
# cm_compute_summary
# ---------------------------------------------------------------------------

print_section "cm_compute_summary"

# --- 複数行 TSV 入力 ---
MULTI_LINE_INPUT="$(printf 's000\tRUN\t23.1\t5.2\tmy-project\t10:22\t\ns001\tWAIT\t0.5\t3.1\tother\t09:15\t720\ns002\tidle\t0.3\t2.0\t-\t11:00\t')"
MULTI_RESULT="$(echo "$MULTI_LINE_INPUT" | cm_compute_summary)"

# 期待: total=3 running=1 busy=0 wait=1 done=0 idle=1 total_cpu=23.9 total_mem=10.3
MULTI_EXPECTED="$(printf '3\t1\t0\t1\t0\t1\t23.9\t10.3')"
assert_eq "複数行: total=3" "3" "$(echo "$MULTI_RESULT" | cut -f1)"
assert_eq "複数行: running=1" "1" "$(echo "$MULTI_RESULT" | cut -f2)"
assert_eq "複数行: busy=0" "0" "$(echo "$MULTI_RESULT" | cut -f3)"
assert_eq "複数行: wait=1" "1" "$(echo "$MULTI_RESULT" | cut -f4)"
assert_eq "複数行: done=0" "0" "$(echo "$MULTI_RESULT" | cut -f5)"
assert_eq "複数行: idle=1" "1" "$(echo "$MULTI_RESULT" | cut -f6)"
assert_eq "複数行: total_cpu=23.9" "23.9" "$(echo "$MULTI_RESULT" | cut -f7)"
assert_eq "複数行: total_mem=10.3" "10.3" "$(echo "$MULTI_RESULT" | cut -f8)"

# --- 空入力 → 全0 ---
EMPTY_RESULT="$(echo -n "" | cm_compute_summary)"
assert_eq "空入力: total=0" "0" "$(echo "$EMPTY_RESULT" | cut -f1)"
assert_eq "空入力: running=0" "0" "$(echo "$EMPTY_RESULT" | cut -f2)"
assert_eq "空入力: busy=0" "0" "$(echo "$EMPTY_RESULT" | cut -f3)"
assert_eq "空入力: wait=0" "0" "$(echo "$EMPTY_RESULT" | cut -f4)"
assert_eq "空入力: done=0" "0" "$(echo "$EMPTY_RESULT" | cut -f5)"
assert_eq "空入力: idle=0" "0" "$(echo "$EMPTY_RESULT" | cut -f6)"
assert_eq "空入力: total_cpu=0.0" "0.0" "$(echo "$EMPTY_RESULT" | cut -f7)"
assert_eq "空入力: total_mem=0.0" "0.0" "$(echo "$EMPTY_RESULT" | cut -f8)"

# --- 1行入力 ---
SINGLE_LINE_INPUT="$(printf 's005\tDONE\t1.5\t4.0\ttest-proj\t08:00\t300')"
SINGLE_RESULT="$(echo "$SINGLE_LINE_INPUT" | cm_compute_summary)"
assert_eq "1行: total=1" "1" "$(echo "$SINGLE_RESULT" | cut -f1)"
assert_eq "1行: running=0" "0" "$(echo "$SINGLE_RESULT" | cut -f2)"
assert_eq "1行: busy=0" "0" "$(echo "$SINGLE_RESULT" | cut -f3)"
assert_eq "1行: wait=0" "0" "$(echo "$SINGLE_RESULT" | cut -f4)"
assert_eq "1行: done=1" "1" "$(echo "$SINGLE_RESULT" | cut -f5)"
assert_eq "1行: idle=0" "0" "$(echo "$SINGLE_RESULT" | cut -f6)"
assert_eq "1行: total_cpu=1.5" "1.5" "$(echo "$SINGLE_RESULT" | cut -f7)"
assert_eq "1行: total_mem=4.0" "4.0" "$(echo "$SINGLE_RESULT" | cut -f8)"

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------

print_summary

# 失敗があれば exit 1
[[ "$FAIL_COUNT" -eq 0 ]]
