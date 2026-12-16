init_storage() {
    mkdir -p "$DATA_DIR"

    if [ ! -s "$CSV_FILE" ]; then
        echo "timestamp,host,status,disk,mem,load100,proc_running" > "$CSV_FILE"
    fi
}

append_log() {
    local ts="$1"
    local host="$2"
    local status="$3"
    local disk="${4:-}"
    local mem="${5:-}"
    local load100="${6:-}"
    local proc="${7:-}"
    local target_proc="${8:-}"
    local reasons="${9:-}"

    if [ "$status" = "UNREACHABLE" ]; then
        echo "$ts $host UNREACHABLE" >> "$LOG_FILE"
    else
        local load_str proc_str detail=""
        load_str=$(format_load100 "$load100")
        if [ "$proc" -eq 1 ]; then
            proc_str="UP"
        else
            proc_str="DOWN"
        fi
        if [ -n "$reasons" ]; then
            detail=" [$reasons]"
        fi
        echo "$ts $host $status disk=${disk}% mem=${mem}% load=${load_str} proc(${target_proc})=${proc_str}${detail}" >> "$LOG_FILE"
    fi
}

append_csv() {
    local ts="$1"
    local host="$2"
    local status="$3"
    local disk="${4:-}"
    local mem="${5:-}"
    local load100="${6:-}"
    local proc="${7:-}"
    local csv_ts="$ts"

    if [[ "$csv_ts" == *" "* ]]; then
        csv_ts="${csv_ts/ /T}$(date '+%:z')"
    fi

    if [ "$status" = "UNREACHABLE" ]; then
        echo "${csv_ts},${host},UNREACHABLE,,,," >> "$CSV_FILE"
    else
        echo "${csv_ts},${host},${status},${disk},${mem},${load100},${proc}" >> "$CSV_FILE"
    fi
}

print_table_header() {
    local run_ts="$1"
    local target_proc="$2"
    echo "=== 多機遠端監控總表 ($run_ts) ==="
    printf '%-24s %-12s %6s %6s %7s %-10s %s\n' \
        "HOST" "STATUS" "DISK" "MEM" "LOAD" "PROC(${target_proc})" "NOTE"
    printf '%-24s %-12s %6s %6s %7s %-10s %s\n' \
        "------------------------" "------------" "------" "------" "-------" "----------" "--------------------"
}

print_table_row() {
    local host="$1"
    local status="$2"
    local disk="${3:-}"
    local mem="${4:-}"
    local load100="${5:-}"
    local proc="${6:-}"
    local reasons="${7:-}"

    if [ "$status" = "UNREACHABLE" ]; then
        printf '%-24s %-12s %6s %6s %7s %-10s %s\n' \
            "$host" "UNREACHABLE" "-" "-" "-" "-" "無法連線"
    else
        local load_str proc_str
        load_str=$(format_load100 "$load100")
        if [ "$proc" -eq 1 ]; then
            proc_str="UP"
        else
            proc_str="DOWN"
        fi
        printf '%-24s %-12s %5s%% %5s%% %7s %-10s %s\n' \
            "$host" "$status" "$disk" "$mem" "$load_str" "$proc_str" "$reasons"
    fi
}

print_table_footer() {
    local total="$1"
    local ok_cnt="$2"
    local warn_cnt="$3"
    local unreach_cnt="$4"
    echo "--------------------------------------------------------------------------------"
    echo "總計 ${total} 台：正常 ${ok_cnt}／警告 ${warn_cnt}／無法連線 ${unreach_cnt}"
}
