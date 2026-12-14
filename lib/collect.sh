is_integer() {
    [[ "${1:-}" =~ ^[0-9]+$ ]]
}

collect_local_metrics() {
    local target_proc="$1"
    local disk mem load100 proc

    disk=$(df --output=pcent / | tail -n 1 | tr -dc '0-9')
    mem=$(free | awk 'NR==2 {printf "%.0f", $3*100/$2}')
    load100=$(awk '{printf "%.0f", $1*100}' /proc/loadavg)
    if pgrep -x "$target_proc" >/dev/null 2>&1; then
        proc=1
    else
        proc=0
    fi

    if ! is_integer "$disk" || ! is_integer "$mem" || ! is_integer "$load100" || ! is_integer "$proc"; then
        return 1
    fi

    METRIC_DISK="$disk"
    METRIC_MEM="$mem"
    METRIC_LOAD100="$load100"
    METRIC_PROC="$proc"
    return 0
}

collect_remote_metrics() {
    local host="$1"
    local target_proc="$2"
    local ssh_timeout="${SSH_TIMEOUT:-5}"
    local output disk mem load100 proc

    if [[ ! "$target_proc" =~ ^[a-zA-Z0-9._-]+$ ]]; then
        echo "[ERROR] TARGET_PROC 包含非法字元: $target_proc" >&2
        return 1
    fi

    local remote_cmd
    remote_cmd="disk=\$(df --output=pcent / | tail -n 1 | tr -dc '0-9'); \
mem=\$(free | awk 'NR==2 {printf \"%.0f\", \$3*100/\$2}'); \
load100=\$(awk '{printf \"%.0f\", \$1*100}' /proc/loadavg); \
if pgrep -x '${target_proc}' >/dev/null 2>&1; then proc=1; else proc=0; fi; \
printf '%s %s %s %s\n' \"\$disk\" \"\$mem\" \"\$load100\" \"\$proc\""

    # -n 避免 ssh 吃掉外層 while read 的主機清單
    # ConnectTimeout 只限制連線階段；登入後才卡死的主機要靠 timeout 中斷
    if ! output=$(timeout "$((ssh_timeout * 3))" ssh -n \
        -o BatchMode=yes \
        -o ConnectTimeout="$ssh_timeout" \
        "$host" "$remote_cmd" 2>/dev/null); then
        return 1
    fi

    read -r disk mem load100 proc <<< "$output"
    if ! is_integer "$disk" || ! is_integer "$mem" || ! is_integer "$load100" || ! is_integer "$proc"; then
        return 1
    fi

    METRIC_DISK="$disk"
    METRIC_MEM="$mem"
    METRIC_LOAD100="$load100"
    METRIC_PROC="$proc"
    return 0
}

collect_metrics() {
    local host="$1"
    local target_proc="$2"

    METRIC_DISK=""
    METRIC_MEM=""
    METRIC_LOAD100=""
    METRIC_PROC=""

    if [ "$host" = "local" ]; then
        collect_local_metrics "$target_proc"
    else
        collect_remote_metrics "$host" "$target_proc"
    fi
}
