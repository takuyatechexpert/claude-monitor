# Claude Code Monitor - Core Library
# source で読み込む前提。shebang なし。zsh/bash 両方で動作する構文のみ使用。
#
# 公開関数:
#   cm_resolve_transcript(pid) → stdout: transcript_path（空文字=解決不可）
#   cm_check_stop_reason(transcript_path) → stdout: "done"/"wait"/"unknown"
#   cm_get_last_activity_epoch(transcript_path) → stdout: epoch秒（空文字=取得不可）
#   cm_elapsed_fmt(seconds)          → stdout: "Xs"/"Xm"/"Xh"/"Xd"
#   cm_collect_sessions()            → stdout: TSV (tty\tstatus\tcpu\tmem\tproject\tstarted\telapsed)
#   cm_compute_summary()             → stdin: TSV → stdout: TSV (total\trunning\tbusy\twait\tdone\tidle\ttotal_cpu\ttotal_mem)
#
# 公開定数:
#   CM_CLAUDE_DIR

# ── 定数 ──
CM_CLAUDE_DIR="${HOME}/.claude"

# ── cm_resolve_transcript ──
# PID から transcript JSONL のパスを解決
# Stop hook の state ファイルを優先し、なければ sessions ファイルにフォールバック
# @param $1: claude プロセスの PID
# @param $2: TTY（オプション。Stop hook state ファイルの参照に使用）
# @stdout: transcript ファイルパス（解決不可なら空文字）
cm_resolve_transcript() {
    local pid="$1"
    local tty="$2"

    # 1. Stop hook の state ファイルから transcript パスを取得（最新セッションを反映）
    if [ -n "$tty" ]; then
        local state_dir="${CLAUDE_MONITOR_STATE_DIR:-${TMPDIR}claude-monitor-state}"
        local state_file="${state_dir}/${tty}"
        if [ -f "$state_file" ]; then
            local state_transcript
            state_transcript=$(sed -n '2p' "$state_file")
            if [ -n "$state_transcript" ] && [ -f "$state_transcript" ]; then
                echo "$state_transcript"
                return
            fi
        fi
    fi

    # 2. フォールバック: sessions/<PID>.json から解決
    local session_file="${CM_CLAUDE_DIR}/sessions/${pid}.json"

    if [ ! -f "$session_file" ]; then
        return
    fi

    local session_id cwd
    session_id=$(jq -r '.sessionId // empty' "$session_file" 2>/dev/null)
    cwd=$(jq -r '.cwd // empty' "$session_file" 2>/dev/null)

    if [ -z "$session_id" ] || [ -z "$cwd" ]; then
        return
    fi

    # cwd → projects ディレクトリ名に変換: /Users/foo/projects/bar → -Users-foo-projects-bar
    local projects_dir_name
    projects_dir_name=$(echo "$cwd" | sed 's|[/._]|-|g')

    local transcript="${CM_CLAUDE_DIR}/projects/${projects_dir_name}/${session_id}.jsonl"

    if [ -f "$transcript" ]; then
        echo "$transcript"
    fi
}

# ── cm_check_stop_reason ──
# transcript の最新 assistant メッセージの stop_reason を判定
# @param $1: transcript_path
# @stdout: "done" | "wait" | "unknown"
cm_check_stop_reason() {
    local transcript="$1"
    if [ -z "$transcript" ] || [ ! -f "$transcript" ]; then
        echo "unknown"
        return
    fi
    local last_assistant
    last_assistant=$(grep '"role":"assistant"' "$transcript" | tail -1)

    # jq が制御文字でパースに失敗するケースがあるため（Edit の old_string/new_string に
    # 生の改行が含まれる等）、grep ベースで判定する
    if echo "$last_assistant" | grep -q '"stop_reason":"tool_use"'; then
        echo "wait"
    elif echo "$last_assistant" | grep -q '"stop_reason":"end_turn"'; then
        echo "done"
    elif echo "$last_assistant" | grep -q '"type":"tool_use"'; then
        # stop_reason が null でも content に tool_use があれば WAIT
        echo "wait"
    else
        echo "unknown"
    fi
}

# ── cm_get_last_activity_epoch ──
# transcript の最新 assistant メッセージの timestamp を epoch 秒で取得
# @param $1: transcript_path
# @stdout: epoch 秒（取得不可なら空文字）
cm_get_last_activity_epoch() {
    local transcript="$1"
    if [ -z "$transcript" ] || [ ! -f "$transcript" ]; then
        return
    fi
    local ts
    # jq が制御文字で失敗するケースがあるため grep -o で timestamp を直接抽出
    ts=$(grep '"role":"assistant"' "$transcript" | tail -1 | grep -o '"timestamp":"[^"]*"' | head -1 | sed 's/"timestamp":"//;s/"//')
    if [ -z "$ts" ]; then
        return
    fi
    # ISO 8601 文字列 (例: 2026-03-30T16:47:13.586Z) → epoch 秒
    # macOS の date -j で変換
    local epoch
    # ミリ秒部分を除去して date に渡す
    local ts_clean
    ts_clean=$(echo "$ts" | sed 's/\.[0-9]*Z$/Z/')
    epoch=$(date -j -u -f "%Y-%m-%dT%H:%M:%SZ" "$ts_clean" "+%s" 2>/dev/null)
    if [ -n "$epoch" ]; then
        echo "$epoch"
    fi
}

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

# ── cm_collect_sessions ──
# セッション情報を収集・集約して TSV 出力
# @stdout: TSV (tty\tstatus\tcpu\tmem\tproject\tstarted\telapsed)
#   - status: RUN|BSY|WAIT|DONE|idle
#   - project: cwdから導出した生の文字列（切り詰めなし）
#   - elapsed: DONE/WAIT の場合のみ有効（経過秒数）。他は空文字
cm_collect_sessions() {
    local now_epoch psfile cwdfile aggfile dedupfile
    local _cm_pid _cm_cwd _cm_cpu _cm_mem _cm_tty _cm_pstat _cm_started _cm_project
    local _cm_line _cm_sess_status _cm_elapsed _cm_is_busy _cm_reason _cm_last_epoch
    now_epoch=$(date '+%s')

    # ps aux から claude プロセスを抽出（有効な TTY を持つもののみ）
    psfile=$(mktemp)
    ps aux | grep '[c]laude' | grep -v grep | grep -v claude-monitor | \
        awk '$2 ~ /^[0-9]+$/ && $3 ~ /^[0-9]/ && $7 != "??"' > "$psfile"

    # プロセスなし → 空出力
    if [ ! -s "$psfile" ]; then
        rm -f "$psfile"
        return
    fi

    # PID → cwd マッピングを取得（sessions ファイル優先、フォールバックで lsof）
    cwdfile=$(mktemp)
    local _cm_pidfile _cm_transcriptfile _cm_sess_file _cm_tr
    _cm_pidfile=$(mktemp)
    _cm_transcriptfile=$(mktemp)
    awk '{print $2, $7}' "$psfile" | while read -r _cm_pid _cm_tty_raw; do
        _cm_cwd=""
        # まず sessions ファイルから cwd を取得（高速・正確）
        _cm_sess_file="${CM_CLAUDE_DIR}/sessions/${_cm_pid}.json"
        if [ -f "$_cm_sess_file" ]; then
            _cm_cwd=$(jq -r '.cwd // empty' "$_cm_sess_file" 2>/dev/null)
        fi
        # フォールバック: lsof
        if [ -z "$_cm_cwd" ]; then
            _cm_cwd=$(lsof -a -p "$_cm_pid" -d cwd -Fn 2>/dev/null | grep '^n/' | head -1 | sed 's/^n//')
        fi
        echo "${_cm_pid}|${_cm_cwd}" >> "$cwdfile"
        # PID と TTY のペアを記録（transcript 解決で TTY が必要）
        echo "${_cm_pid}|${_cm_tty_raw}" >> "$_cm_pidfile"
    done

    # PID → transcript パスのマッピングを事前構築（TTY 経由で Stop hook state も参照）
    while IFS='|' read -r _cm_pid _cm_tty_raw; do
        _cm_tr=$(cm_resolve_transcript "$_cm_pid" "$_cm_tty_raw")
        if [ -n "$_cm_tr" ]; then
            echo "${_cm_pid}|${_cm_tr}" >> "$_cm_transcriptfile"
        fi
    done < "$_cm_pidfile"
    rm -f "$_cm_pidfile"

    # TTY 単位で集約（PID も保持して transcript 解決に使う）
    aggfile=$(mktemp)
    sort -k7 "$psfile" | while IFS= read -r _cm_line; do
        _cm_pid=$(echo "$_cm_line" | awk '{print $2}')
        _cm_cpu=$(echo "$_cm_line" | awk '{print $3}')
        _cm_mem=$(echo "$_cm_line" | awk '{print $4}')
        _cm_tty=$(echo "$_cm_line" | awk '{print $7}')
        _cm_pstat=$(echo "$_cm_line" | awk '{print $8}')
        _cm_started=$(echo "$_cm_line" | awk '{print $9}')
        _cm_cwd=$(grep "^${_cm_pid}|" "$cwdfile" | cut -d'|' -f2)
        _cm_project="-"
        if [ -n "$_cm_cwd" ]; then
            if [ "${_cm_cwd#/private/var/}" = "$_cm_cwd" ] && [ "${_cm_cwd#/var/}" = "$_cm_cwd" ] && [ "${_cm_cwd#${TMPDIR}}" = "$_cm_cwd" ]; then
                _cm_project=$(echo "$_cm_cwd" | sed 's|.*/projects/||;s|^/Users/[^/]*/||')
            fi
        fi
        printf '%s|%s|%s|%s|%s|%s|%s\n' "$_cm_tty" "$_cm_pstat" "$_cm_cpu" "$_cm_mem" "$_cm_project" "$_cm_started" "$_cm_pid" >> "$aggfile"
    done
    rm -f "$psfile" "$cwdfile"

    # TTY 単位で重複排除: CPU/MEM 合算、R フラグ優先、project は "-" 以外を優先、PID は最初のものを保持
    dedupfile=$(mktemp)
    awk -F'|' '{
        tty=$1
        if (!(tty in cpu)) {
            order[++n] = tty
            pstat[tty] = $2
            project[tty] = $5
            started[tty] = $6
            pid[tty] = $7
        }
        cpu[tty] += $3
        mem[tty] += $4
        if ($2 ~ /R/) pstat[tty] = $2
        if ($5 != "-" && project[tty] == "-") project[tty] = $5
    } END {
        for (i=1; i<=n; i++) {
            t = order[i]
            printf "%s|%s|%.1f|%.1f|%s|%s|%s\n", t, pstat[t], cpu[t], mem[t], project[t], started[t], pid[t]
        }
    }' "$aggfile" > "$dedupfile"
    rm -f "$aggfile"

    # ステータス判定 & TSV 出力
    # transcript ベースで WAIT/DONE を判定（Stop hook 不要）
    while IFS='|' read -r _cm_tty _cm_pstat _cm_cpu _cm_mem _cm_project _cm_started _cm_pid; do
        _cm_sess_status=""
        _cm_elapsed=""
        case "$_cm_pstat" in
            *R*) _cm_sess_status="RUN" ;;
            *)
                _cm_is_busy=$(echo "$_cm_cpu >= 5" | bc 2>/dev/null)
                if [ "$_cm_is_busy" = "1" ]; then
                    _cm_sess_status="BSY"
                else
                    # transcript から stop_reason を判定
                    _cm_tr=$(grep "^${_cm_pid}|" "$_cm_transcriptfile" 2>/dev/null | head -1 | cut -d'|' -f2)
                    if [ -n "$_cm_tr" ]; then
                        _cm_reason=$(cm_check_stop_reason "$_cm_tr")
                        if [ "$_cm_reason" = "wait" ]; then
                            _cm_sess_status="WAIT"
                        elif [ "$_cm_reason" = "done" ]; then
                            _cm_sess_status="DONE"
                        else
                            _cm_sess_status="idle"
                        fi
                        # elapsed: 最新 assistant メッセージからの経過秒数
                        _cm_last_epoch=$(cm_get_last_activity_epoch "$_cm_tr")
                        if [ -n "$_cm_last_epoch" ] && [ "$_cm_last_epoch" -gt 0 ] 2>/dev/null; then
                            _cm_elapsed=$(( now_epoch - _cm_last_epoch ))
                            # 負の値は0にクランプ
                            [ "$_cm_elapsed" -lt 0 ] 2>/dev/null && _cm_elapsed=0
                        fi
                    else
                        _cm_sess_status="idle"
                    fi
                fi
                ;;
        esac
        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$_cm_tty" "$_cm_sess_status" "$_cm_cpu" "$_cm_mem" "$_cm_project" "$_cm_started" "$_cm_elapsed"
    done < "$dedupfile"

    rm -f "$dedupfile" "$_cm_transcriptfile"
}

# ── cm_compute_summary ──
# サマリーメトリクスを計算
# @stdin: cm_collect_sessions の出力 (TSV)
# @stdout: 1行 TSV (total\trunning\tbusy\twait\tdone\tidle\ttotal_cpu\ttotal_mem)
cm_compute_summary() {
    awk -F'\t' '
    {
        total++
        if ($2 == "RUN") running++
        else if ($2 == "BSY") busy++
        else if ($2 == "WAIT") wait_c++
        else if ($2 == "DONE") done_c++
        else idle++
        total_cpu += $3
        total_mem += $4
    }
    END {
        if (total == 0) total = 0
        printf "%d\t%d\t%d\t%d\t%d\t%d\t%.1f\t%.1f\n", \
            total, running+0, busy+0, wait_c+0, done_c+0, idle+0, total_cpu, total_mem
    }'
}
