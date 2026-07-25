# Claude Code Monitor - Core Library
# source で読み込む前提。shebang なし。zsh/bash 両方で動作する構文のみ使用。
#
# 検知は `claude agents --json` を SSOT とし、hook(Stop/PermissionRequest) が
# 記録する state ファイル（stop-<sid> / perm-<sid>）を DONE 起点時刻・WAIT 詳細の
# 補助として参照する。
#
# 公開関数:
#   cm_elapsed_fmt(seconds)                              → stdout: "Xs"/"Xm"/"Xh"/"Xd"
#   cm_render_sessions(agents_json, metrics_tsv, now)    → stdout: セッション TSV v2（9列・純粋変換）
#   cm_collect_sessions()                                → stdout: セッション TSV v2（実運用入口）
#   cm_compute_summary()                                 → stdin: TSV v2 → stdout: summary TSV v2（7列）
#
# セッション TSV v2（9列）:
#   session_id \t name \t status \t cpu \t mem \t project \t started \t elapsed \t detail
#   status: RUN|WAIT|DONE|idle（BSY は廃止）
# summary TSV v2（7列）:
#   total \t running \t wait \t done \t idle \t total_cpu \t total_mem
#
# 公開定数:
#   CM_CLAUDE_DIR

# ── 定数 ──
CM_CLAUDE_DIR="${HOME}/.claude"

# ── cm_elapsed_fmt ──
# 経過時間をフォーマット
# @param $1: seconds (integer)
# @stdout: "Xs" | "Xm" | "Xh" | "Xd"
cm_elapsed_fmt() {
    local secs="$1"
    if [ "$secs" -lt 60 ] 2>/dev/null; then
        printf '%ds' "$secs"
    elif [ "$secs" -lt 3600 ] 2>/dev/null; then
        printf '%dm' "$(( secs / 60 ))"
    elif [ "$secs" -lt 86400 ] 2>/dev/null; then
        printf '%dh' "$(( secs / 3600 ))"
    else
        printf '%dd' "$(( secs / 86400 ))"
    fi
}

# ── _cm_sanitize（内部） ──
# TSV 列に混入すると列崩れを起こすタブ・改行を空白に置換する
# @param $1: 任意の文字列
# @stdout: サニタイズ済み文字列
_cm_sanitize() {
    printf '%s' "$1" | tr '\t\n\r' '   '
}

# ── _cm_state_dir（内部） ──
# state ファイル（stop-/perm-）を置くディレクトリを解決
_cm_state_dir() {
    printf '%s' "${CLAUDE_MONITOR_STATE_DIR:-${TMPDIR}claude-monitor-state}"
}

# ── cm_render_sessions ──
# agents JSON と metrics TSV を突き合わせてセッション TSV v2 に変換する純粋関数。
# 外部プロセス（claude / ps）は一切呼ばない。判定時のみ state ファイルを参照する。
# @param $1: agents JSON ファイルパス（`claude agents --json` の生出力）
# @param $2: metrics TSV ファイルパス（pid\tcpu\tmem。無くても可）
# @param $3: now_epoch（現在時刻の epoch 秒）
# @stdout: セッション TSV v2（9列）。agents_json が空/不正 JSON なら出力なし(rc=0)
cm_render_sessions() {
    local agents_json="$1" metrics_tsv="$2" now_epoch="$3"
    local state_dir
    state_dir=$(_cm_state_dir)

    local _cm_sid _cm_name _cm_status _cm_state _cm_waiting _cm_pid _cm_cwd _cm_startedms
    local _cm_out_status _cm_elapsed _cm_detail _cm_project _cm_started
    local _cm_cpu _cm_mem _cm_metrics_line
    local _cm_perm_file _cm_perm_epoch _cm_perm_tool _cm_stop_file _cm_stop_epoch

    # agents JSON を防御パースし、sessionId 欠落エントリはスキップして中間行に変換。
    # 各フィールドの制御文字を空白へ潰したうえで Unit Separator(0x1f) で連結する。
    # タブ等の空白系 IFS だと連続区切り（空フィールド）が畳まれて列がずれるため、
    # 非空白の区切り文字を使い、read で空フィールドを保持できるようにする。不正 JSON なら空出力。
    jq -r '
        def clean: (. // "") | tostring | gsub("[\t\n\r]"; " ");
        .[]? | select((.sessionId // "") != "") | [
            (.sessionId | clean),
            (.name | clean),
            (.status | clean),
            (.state | clean),
            (.waitingFor | clean),
            (.pid | clean),
            (.cwd | clean),
            (.startedAt | clean)
        ] | join("\u001f")
    ' "$agents_json" 2>/dev/null | while IFS=$'\x1f' read -r \
        _cm_sid _cm_name _cm_status _cm_state _cm_waiting _cm_pid _cm_cwd _cm_startedms; do

        # name: 欠落時は sessionId 先頭 8 文字
        if [ -z "$_cm_name" ]; then
            _cm_name="${_cm_sid:0:8}"
        fi

        # metrics 突き合わせ（pid join）。取れなければ 0.0
        _cm_cpu="0.0"
        _cm_mem="0.0"
        if [ -n "$_cm_pid" ] && [ -f "$metrics_tsv" ]; then
            _cm_metrics_line=$(awk -F'\t' -v p="$_cm_pid" '$1==p{print $2"\t"$3; exit}' "$metrics_tsv" 2>/dev/null)
            if [ -n "$_cm_metrics_line" ]; then
                _cm_cpu=$(printf '%.1f' "${_cm_metrics_line%%$'\t'*}" 2>/dev/null || printf '0.0')
                _cm_mem=$(printf '%.1f' "${_cm_metrics_line##*$'\t'}" 2>/dev/null || printf '0.0')
            fi
        fi

        # project: 特定の一時領域配下は "-"、それ以外は projects プレフィクス除去
        _cm_project="-"
        if [ -n "$_cm_cwd" ]; then
            if [ "${_cm_cwd#/private/var/}" = "$_cm_cwd" ] && [ "${_cm_cwd#/var/}" = "$_cm_cwd" ] && [ "${_cm_cwd#${TMPDIR}}" = "$_cm_cwd" ]; then
                _cm_project=$(printf '%s' "$_cm_cwd" | sed 's|.*/projects/||;s|^/Users/[^/]*/||')
            fi
        fi

        # started: startedAt(epoch ms) → HH:MM。欠落・非数値は "-"
        _cm_started="-"
        if [ -n "$_cm_startedms" ] && [ "$_cm_startedms" -eq "$_cm_startedms" ] 2>/dev/null; then
            _cm_started=$(date -r "$(( _cm_startedms / 1000 ))" '+%H:%M' 2>/dev/null)
            [ -z "$_cm_started" ] && _cm_started="-"
        fi

        # ── 状態判定マトリクス（契約書 §3） ──
        _cm_out_status=""
        _cm_elapsed=""
        _cm_detail=""
        if [ "$_cm_status" = "waiting" ] || [ "$_cm_state" = "blocked" ]; then
            _cm_out_status="WAIT"
            _cm_perm_file="${state_dir}/perm-${_cm_sid}"
            _cm_perm_epoch=""
            _cm_perm_tool=""
            if [ -f "$_cm_perm_file" ]; then
                _cm_perm_epoch=$(sed -n '1p' "$_cm_perm_file")
                _cm_perm_tool=$(sed -n '2p' "$_cm_perm_file")
            fi
            # detail: waitingFor → perm の tool_name → state=blocked なら "blocked" → 空
            if [ -n "$_cm_waiting" ]; then
                _cm_detail="$_cm_waiting"
            elif [ -n "$_cm_perm_tool" ]; then
                _cm_detail="$_cm_perm_tool"
            elif [ "$_cm_state" = "blocked" ]; then
                _cm_detail="blocked"
            fi
            # elapsed: perm-<sid> があれば now - perm_epoch（負値は 0 クランプ）
            if [ -n "$_cm_perm_epoch" ] && [ "$_cm_perm_epoch" -eq "$_cm_perm_epoch" ] 2>/dev/null; then
                _cm_elapsed=$(( now_epoch - _cm_perm_epoch ))
                [ "$_cm_elapsed" -lt 0 ] 2>/dev/null && _cm_elapsed=0
            fi
        elif [ "$_cm_status" = "busy" ] || [ "$_cm_status" = "generating" ]; then
            _cm_out_status="RUN"
        elif [ "$_cm_status" = "idle" ]; then
            _cm_stop_file="${state_dir}/stop-${_cm_sid}"
            if [ -f "$_cm_stop_file" ]; then
                _cm_out_status="DONE"
                _cm_stop_epoch=$(sed -n '1p' "$_cm_stop_file")
                if [ -n "$_cm_stop_epoch" ] && [ "$_cm_stop_epoch" -eq "$_cm_stop_epoch" ] 2>/dev/null; then
                    _cm_elapsed=$(( now_epoch - _cm_stop_epoch ))
                    [ "$_cm_elapsed" -lt 0 ] 2>/dev/null && _cm_elapsed=0
                fi
            else
                _cm_out_status="idle"
            fi
        else
            # status 欠落・未知の値
            _cm_out_status="idle"
        fi

        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
            "$_cm_sid" \
            "$(_cm_sanitize "$_cm_name")" \
            "$_cm_out_status" \
            "$_cm_cpu" \
            "$_cm_mem" \
            "$(_cm_sanitize "$_cm_project")" \
            "$_cm_started" \
            "$_cm_elapsed" \
            "$(_cm_sanitize "$_cm_detail")"
    done

    # set -o pipefail 下で不正 JSON 時に jq の失敗コードが漏れないよう rc=0 を固定する
    # （契約 §5.1: agents_json が空/不正 JSON でも出力なしで rc=0）
    return 0
}

# ── _cm_resolve_agents_cmd（内部） ──
# agents コマンドを解決。CM_AGENTS_CMD が優先、無ければ claude を PATH → 既定パスで解決。
# @stdout: 実行すべきコマンド文字列（解決不能なら空文字）
_cm_resolve_agents_cmd() {
    if [ -n "$CM_AGENTS_CMD" ]; then
        printf '%s' "$CM_AGENTS_CMD"
        return
    fi
    local claude_bin
    claude_bin=$(command -v claude 2>/dev/null)
    if [ -z "$claude_bin" ] && [ -x /opt/homebrew/bin/claude ]; then
        claude_bin="/opt/homebrew/bin/claude"
    fi
    if [ -z "$claude_bin" ] && [ -x "${HOME}/.local/bin/claude" ]; then
        claude_bin="${HOME}/.local/bin/claude"
    fi
    if [ -z "$claude_bin" ]; then
        return
    fi
    printf '%s agents --json' "$claude_bin"
}

# ── cm_collect_sessions ──
# 実運用入口: agents コマンド実行 + ps メトリクス収集 → cm_render_sessions 呼び出し
# @stdout: セッション TSV v2（9列）。claude 解決不能なら空出力(rc=0)
cm_collect_sessions() {
    local cmd now_epoch json_tmp metrics_tmp pids
    cmd=$(_cm_resolve_agents_cmd)
    if [ -z "$cmd" ]; then
        return 0
    fi

    now_epoch=$(date '+%s')
    json_tmp=$(mktemp)
    metrics_tmp=$(mktemp)

    # agents コマンド実行（CM_AGENTS_CMD は `cat fixtures.json` 等の任意コマンド）
    eval "$cmd" > "$json_tmp" 2>/dev/null

    # pid を抽出し、あるものだけ ps でメトリクス取得（0 件なら ps を呼ばない）
    pids=$(jq -r '.[]? | (.pid // empty)' "$json_tmp" 2>/dev/null | paste -sd',' -)
    if [ -n "$pids" ]; then
        ps -o pid=,%cpu=,%mem= -p "$pids" 2>/dev/null | \
            awk 'NF>=3 {print $1"\t"$2"\t"$3}' > "$metrics_tmp"
    fi

    cm_render_sessions "$json_tmp" "$metrics_tmp" "$now_epoch"

    rm -f "$json_tmp" "$metrics_tmp"
}

# ── cm_compute_summary ──
# サマリーメトリクスを計算
# @stdin: セッション TSV v2（9列。status は 3列目・cpu 4列目・mem 5列目）
# @stdout: 1行 summary TSV v2 (total\trunning\twait\tdone\tidle\ttotal_cpu\ttotal_mem)
cm_compute_summary() {
    # $0 != "" で空行を除外する。呼び出し元が `echo "$DATA"`（空でも改行1つを出す）で
    # 渡した場合に、その空行を 1 セッションと誤カウントして total/idle が 1 になるのを防ぐ。
    # 真の空入力（0 バイト）では END のみ実行され total=0 の 1 行を出す（従来挙動を維持）。
    awk -F'\t' '
    $0 != "" {
        total++
        if ($3 == "RUN") running++
        else if ($3 == "WAIT") wait_c++
        else if ($3 == "DONE") done_c++
        else idle++
        total_cpu += $4
        total_mem += $5
    }
    END {
        printf "%d\t%d\t%d\t%d\t%d\t%.1f\t%.1f\n", \
            total+0, running+0, wait_c+0, done_c+0, idle+0, total_cpu+0, total_mem+0
    }'
}
