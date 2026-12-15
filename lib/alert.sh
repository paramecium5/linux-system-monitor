send_ntfy_post() {
    local url="$1"
    local timeout="$2"
    local title="$3"
    local priority="$4"
    local tags="$5"
    local body="$6"

    if command -v curl >/dev/null 2>&1; then
        local args=(-fsS -m "$timeout")
        if [ -n "$title" ]; then args+=(-H "Title: ${title}"); fi
        if [ -n "$priority" ]; then args+=(-H "Priority: ${priority}"); fi
        if [ -n "$tags" ]; then args+=(-H "Tags: ${tags}"); fi
        curl "${args[@]}" -d "$body" "$url" >/dev/null 2>&1
        return $?
    fi

    if command -v wget >/dev/null 2>&1; then
        local args=(-q -O /dev/null --timeout="$timeout" --tries=1)
        if [ -n "$title" ]; then args+=(--header="Title: ${title}"); fi
        if [ -n "$priority" ]; then args+=(--header="Priority: ${priority}"); fi
        if [ -n "$tags" ]; then args+=(--header="Tags: ${tags}"); fi
        wget "${args[@]}" --post-data="$body" "$url" >/dev/null 2>&1
        return $?
    fi

    return 127
}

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

    local prev_status=""
    local state_dir="${DATA_DIR}/alert_state"
    local safe_host state_file=""
    if [ "$on_change_only" = "true" ]; then
        safe_host="$(printf '%s' "$host" | tr -c 'a-zA-Z0-9._-' '_')"
        state_file="${state_dir}/${safe_host}.status"
        if [ -f "$state_file" ]; then
            prev_status="$(cat "$state_file" 2>/dev/null || true)"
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

    local rc=0
    send_ntfy_post "${server%/}/${topic}" "$timeout" "$title" "$priority" "$tags" "$body" || rc=$?

    if [ "$rc" -eq 0 ]; then
        if [ -n "$state_file" ]; then
            if ! (mkdir -p "$state_dir" && printf '%s' "$status" > "$state_file") 2>/dev/null; then
                echo "[WARN] 無法寫入告警狀態檔 (${state_file})，請檢查目錄權限" >&2
            fi
        fi
    elif [ "$rc" -eq 127 ]; then
        echo "[WARN] 找不到 curl 或 wget，略過 ntfy 告警推播" >&2
    else
        echo "[WARN] ntfy 推播失敗 (${host})" >&2
    fi
}
