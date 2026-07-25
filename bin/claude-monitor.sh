#!/bin/zsh
# Claude Code Monitor - リアルタイムセッション監視
# Usage:
#   claude-monitor          # 1秒ごとにリアルタイム更新（Ctrl+Cで停止）
#   claude-monitor -w 5     # 5秒ごとに更新
#   claude-monitor --once   # 1回だけ表示

# ── Core Library ──
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "${SCRIPT_DIR}/../lib/claude-monitor-core.sh"

# ── Colors ──
RST='\033[0m'
B='\033[1m'
D='\033[2m'
GREEN='\033[32m'
YELLOW='\033[33m'
CYAN='\033[36m'
MAGENTA='\033[35m'
RED='\033[31m'
BG_GREEN='\033[42;30m'
BG_YELLOW='\033[43;30m'
BG_DIM='\033[100;37m'
BG_CYAN='\033[46;30m'
BG_MAGENTA='\033[45;37m'

# ── Bar rendering ──
cpu_bar() {
    local val=$1 width=10
    # val は "%.1f" 形式の小数文字列。整数部だけ取り出して整数演算する（bc 依存を排除）
    local int_val=${val%%.*}
    [[ "$int_val" != <-> ]] && int_val=0
    local filled=$(( int_val * width / 100 ))
    (( filled > width )) && filled=$width
    local empty=$((width - filled))
    local bar=""
    local color=$GREEN
    (( filled >= 3 )) && color=$YELLOW
    (( filled >= 6 )) && color=$RED
    for ((i=0; i<filled; i++)); do bar+="█"; done
    for ((i=0; i<empty; i++)); do bar+="░"; done
    printf '%b' "${color}${bar}${RST}"
}

# ── Project colors (consistent per name) ──
project_color() {
    local name=$1
    local colors=("$CYAN" "$MAGENTA" "$GREEN" "$YELLOW" '\033[34m' '\033[96m' '\033[95m' '\033[93m')
    local hash=0
    for ((i=1; i<=${#name}; i++)); do
        hash=$(( (hash + $(printf '%d' "'${name[$i]}")) % ${#colors[@]} ))
    done
    # zsh arrays are 1-indexed
    printf '%s' "${colors[$((hash + 1))]}"
}

render() {
    local now=$(date '+%H:%M:%S')
    local today=$(date '+%Y-%m-%d')

    # ── Collect data via core lib（ヘッダーの総数表示にも使うため先に収集） ──
    local datafile=$(mktemp)
    cm_collect_sessions > "$datafile"

    # ── Compute summary（v2: 7列） ──
    local summary
    summary=$(cm_compute_summary < "$datafile")
    local total running wait_count done_count idle_count total_cpu total_mem
    total=$(echo "$summary" | cut -f1)
    running=$(echo "$summary" | cut -f2)
    wait_count=$(echo "$summary" | cut -f3)
    done_count=$(echo "$summary" | cut -f4)
    idle_count=$(echo "$summary" | cut -f5)
    total_cpu=$(echo "$summary" | cut -f6)
    total_mem=$(echo "$summary" | cut -f7)

    # ── Header: pixel art Claude-chan + title ──
    local sessions="$total"

    # Pixel map (10x10 compact version)
    # ' '=dark  '.'=orange  '#'=black(eyes)
    local -a PMAP=(
        '  ............  '
        '  ..#......#..  '
        '................'
        '  ............  '
        '   . .    . .   '
    )

    local BG_D='\033[48;2;69;64;61m'
    local BG_O='\033[48;2;215;119;87m'
    local BG_K='\033[48;2;0;0;0m'
    local R='\033[0m'

    # Right-side text for specific rows
    local -a RTEXT
    RTEXT[1]=""
    RTEXT[2]="  \033[1m\033[38;2;210;135;75mC\033[38;2;215;140;82ml\033[38;2;220;148;90ma\033[38;2;225;155;100mu\033[38;2;230;162;110md\033[38;2;232;168;118me\033[0m \033[1m\033[38;2;200;140;95mCode Monitor\033[0m"
    RTEXT[3]="  ${D}${today} ${now}${RST}  \033[38;2;210;150;100m${sessions} sessions\033[0m"
    RTEXT[4]=""

    echo ""
    local row=0
    for line in "${PMAP[@]}"; do
        ((row++))
        printf '  '
        for ((c=1; c<=${#line}; c++)); do
            local ch="${line[$c]}"
            case "$ch" in
                '.') printf '%b %b' "$BG_O" "$R" ;;
                '#') printf '%b %b' "$BG_K" "$R" ;;
                *)   printf ' ' ;;
            esac
        done
        printf '%b' "${RTEXT[$row]}"
        printf '\n'
    done
    echo ""

    # ── Summary cards ──
    printf '  %b┌─────────┬──────────┬──────────┐%b\n' "$D" "$RST"
    printf '  %b│%b %bSessions%b%b│%b %bCPU%b      %b│%b %bMemory%b   %b│%b\n' \
        "$D" "$RST" "$B" "$RST" "$D" "$RST" "$B" "$RST" "$D" "$RST" "$B" "$RST" "$D" "$RST"
    printf '  %b│%b  %b%-6s%b %b│%b  %b%-7s%b %b│%b  %b%-7s%b %b│%b\n' \
        "$D" "$RST" '\033[38;5;141m' "$total" "$RST" "$D" "$RST" \
        "$YELLOW" "${total_cpu}%" "$RST" "$D" "$RST" \
        "$CYAN" "${total_mem}%" "$RST" "$D" "$RST"
    printf '  %b└─────────┴──────────┴──────────┘%b\n' "$D" "$RST"

    # Status badges（Active/Wait/Done/Idle の 4 分類）
    printf '   %b %s Active %b  %b %s Wait %b  %b %s Done %b  %b %s Idle %b\n' \
        "$BG_GREEN" "$running" "$RST" \
        "$BG_MAGENTA" "$wait_count" "$RST" "$BG_CYAN" "$done_count" "$RST" "$BG_DIM" "$idle_count" "$RST"
    echo ""

    # ── Table ──
    printf '  %b%-14s  %-6s  %-17s  %-6s  %-22s  %s%b\n' "$D" "SESSION" "STATUS" "CPU" "MEM%" "PROJECT" "STARTED" "$RST"
    printf '  %b─%.0s' "$D"; printf '─%.0s' {1..84}; printf '%b\n' "$RST"

    local disp_name disp_project badge done_info bar pcol line
    local session_id name sess_status cpu mem project started elapsed detail
    local -a f
    # tab は空白系 IFS のため read では空フィールド（elapsed 空等）が畳まれて列がずれる。
    # 行を丸ごと読み、zsh の (@ps) フラグでタブ分割して空フィールドを保持する。
    while IFS= read -r line; do
        f=("${(@ps:\t:)line}")
        session_id="${f[1]}"; name="${f[2]}"; sess_status="${f[3]}"
        cpu="${f[4]}"; mem="${f[5]}"; project="${f[6]}"; started="${f[7]}"
        elapsed="${f[8]}"; detail="${f[9]}"
        # Truncate name to 14 / project to 22 chars for display
        disp_name=$(printf '%.14s' "$name")
        disp_project=$(printf '%.22s' "$project")

        # Status badge - all 6 visible chars wide: " XXXX "
        badge=""
        done_info=""
        case "$sess_status" in
            RUN)  badge="$(printf '%b' "${BG_GREEN} RUN  ${RST}")" ;;
            WAIT) badge="$(printf '%b' "${BG_MAGENTA} WAIT ${RST}")" ;;
            DONE) badge="$(printf '%b' "${BG_CYAN} DONE ${RST}")" ;;
            *)    badge="$(printf '%b' "${D} idle ${RST}")" ;;
        esac
        if [ -n "$elapsed" ]; then
            done_info="$(printf '%b %s ago%b' "$CYAN" "$(cm_elapsed_fmt $elapsed)" "$RST")"
        fi

        # CPU bar
        bar=$(cpu_bar "$cpu")

        # Project color
        pcol=$(project_color "$disp_project")

        printf '  %b%-14s%b  %s  %s %5s%%  %5s%%  %b%-22s%b  %b%s%b' \
            "$B" "$disp_name" "$RST" \
            "$badge" \
            "$bar" "$cpu" "$mem" \
            "$pcol" "$disp_project" "$RST" \
            "$D" "$started" "$RST"
        if [ -n "$done_info" ]; then
            printf '  %s' "$done_info"
        fi
        # WAIT の詳細（waitingFor / tool_name / blocked）を STARTED の後に表示
        if [ -n "$detail" ]; then
            printf '  %b⚡ %s%b' "$MAGENTA" "$detail" "$RST"
        fi
        printf '\n'
    done < "$datafile"

    # ── Footer ──
    echo ""
    printf '  %bCtrl+C to stop%b\n' "$D" "$RST"

    rm -f "$datafile"
}

# ── Main ──
if [[ "$1" == "--once" ]]; then
    render
else
    [[ "$1" == "-w" ]] && interval=${2:-1} || interval=1

    # 代替スクリーンバッファを使用（通常バッファとの干渉を防止）
    cleanup() {
        tput cnorm 2>/dev/null
        tput rmcup 2>/dev/null
        printf "\n%b  Monitor stopped.\n" "$RST"
        exit 0
    }
    trap cleanup INT TERM

    # ターミナルリサイズ時に再描画をトリガー
    NEED_REDRAW=1
    trap 'NEED_REDRAW=1' WINCH

    tput smcup   # 代替スクリーンバッファへ切り替え
    tput civis   # カーソル非表示

    while true; do
        # 描画用バッファを一括生成
        buf=$(render 2>&1)

        # ターミナルの高さを取得し、出力を制限
        term_lines=$(tput lines 2>/dev/null || echo 40)

        # カーソルを左上に移動
        tput cup 0 0

        # 行数を制限しつつ一括描画（各行末をクリア）
        line_count=0
        output=""
        while IFS= read -r line; do
            ((line_count++))
            (( line_count >= term_lines )) && break
            output+="${line}\033[K\n"
        done <<< "$buf"

        # 一括書き出し + 残りの画面をクリア
        printf '%b' "$output"
        tput ed

        NEED_REDRAW=0
        sleep "$interval"
    done
fi
