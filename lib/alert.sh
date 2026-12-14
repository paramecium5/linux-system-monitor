notify_host_status() {
    local ts="$1"
    local host="$2"
    local status="$3"
    local reasons="${4:-}"
    local server="${NTFY_SERVER:-https://ntfy.sh}"
    local topic="${NTFY_TOPIC:-}"
    local timeout="${NTFY_TIMEOUT:-5}"
    local on_change_only="${ALERT_ON_CHANGE_ONLY:-false}"

    if [ -z "$topic" ]; then
        return 0
    fi

    if ! command -v curl >/dev/null 2>&1; then
        echo "[WARN] 找不到 curl，略過 ntfy 告警推播" >&2
        return 0
    fi

    local prev_status=""
    local state_dir="${DATA_DIR}/alert_state"
    local safe_host state_file=""
    if [ "$on_change_only" = "true" ]; then
        mkdir -p "$state_dir"
        safe_host="$(printf '%s' "$host" | tr -c 'a-zA-Z0-9._-' '_')"
        state_file="${state_dir}/${safe_host}.status"
        if [ -f "$state_file" ]; then
            prev_status="$(cat "$state_file")"
        fi

        if [ "$status" = "$prev_status" ]; then
            return 0
        fi
        if [ "$status" = "OK" ] && [ -z "$prev_status" ]; then
            return 0
        fi
    else
        if [ "$status" = "OK" ]; then
            return 0
        fi
    fi

    local title priority tags body
    case "$status" in
        UNREACHABLE)
            title="[UNREACHABLE] ${host}"
            priority="urgent"
            tags="rotating_light"
            body="時間: ${ts}
主機: ${host}
狀態: UNREACHABLE
原因: ${reasons:-無法連線}"
            ;;
        WARNING)
            title="[WARNING] ${host}"
            priority="high"
            tags="warning"
            body="時間: ${ts}
主機: ${host}
狀態: WARNING
原因: ${reasons:-指標超過門檻}"
            ;;
        OK)
            title="[RECOVERED] ${host}"
            priority="default"
            tags="white_check_mark"
            body="時間: ${ts}
主機: ${host}
狀態: OK（已從 ${prev_status} 恢復正常）"
            ;;
        *)
            return 0
            ;;
    esac

    if curl -fsS -m "$timeout" \
        -H "Title: ${title}" \
        -H "Priority: ${priority}" \
        -H "Tags: ${tags}" \
        -d "$body" \
        "${server%/}/${topic}" >/dev/null 2>&1; then
        # 推播成功才記錄狀態，失敗的下一輪會再送一次
        if [ -n "$state_file" ]; then
            printf '%s' "$status" > "$state_file"
        fi
    else
        echo "[WARN] ntfy 推播失敗 (${host})" >&2
    fi
}
