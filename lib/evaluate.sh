format_load100() {
    local val="$1"
    printf '%d.%02d' $((val / 100)) $((val % 100))
}

evaluate_metrics() {
    local disk="$1"
    local mem="$2"
    local load100="$3"
    local proc="$4"
    local target_proc="$5"

    local reasons=()

    if [ "$disk" -gt "$DISK_THRESHOLD" ]; then
        reasons+=("disk=${disk}%>${DISK_THRESHOLD}%")
    fi

    if [ "$mem" -gt "$MEM_THRESHOLD" ]; then
        reasons+=("mem=${mem}%>${MEM_THRESHOLD}%")
    fi

    if [ "$load100" -gt "$LOAD100_THRESHOLD" ]; then
        reasons+=("load=$(format_load100 "$load100")>$(format_load100 "$LOAD100_THRESHOLD")")
    fi

    if [ "$proc" -ne 1 ]; then
        reasons+=("proc(${target_proc})=DOWN")
    fi

    if [ "${#reasons[@]}" -gt 0 ]; then
        HOST_STATUS="WARNING"
        local IFS=';'
        HOST_REASONS="${reasons[*]}"
    else
        HOST_STATUS="OK"
        HOST_REASONS=""
    fi
}
