#!/usr/bin/env bash
set -euo pipefail

export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

# shellcheck source=config.env
source "${SCRIPT_DIR}/config.env"
if [ -f "${SCRIPT_DIR}/.env" ]; then
    # shellcheck disable=SC1091
    source "${SCRIPT_DIR}/.env"
fi
# shellcheck source=lib/collect.sh
source "${SCRIPT_DIR}/lib/collect.sh"
# shellcheck source=lib/evaluate.sh
source "${SCRIPT_DIR}/lib/evaluate.sh"
# shellcheck source=lib/record.sh
source "${SCRIPT_DIR}/lib/record.sh"

if [ "${ALERT_ENABLED:-false}" = "true" ] && [ -f "${SCRIPT_DIR}/lib/alert.sh" ]; then
    source "${SCRIPT_DIR}/lib/alert.sh"
fi

check_one_host() {
    local host="$1"
    local ts
    ts="$(date '+%F %T')"

    if collect_metrics "$host" "$TARGET_PROC"; then
        evaluate_metrics "$METRIC_DISK" "$METRIC_MEM" "$METRIC_LOAD100" "$METRIC_PROC" "$TARGET_PROC"
        append_log "$ts" "$host" "$HOST_STATUS" "$METRIC_DISK" "$METRIC_MEM" "$METRIC_LOAD100" "$METRIC_PROC" "$TARGET_PROC" "$HOST_REASONS"
        append_csv "$ts" "$host" "$HOST_STATUS" "$METRIC_DISK" "$METRIC_MEM" "$METRIC_LOAD100" "$METRIC_PROC"
        print_table_row "$host" "$HOST_STATUS" "$METRIC_DISK" "$METRIC_MEM" "$METRIC_LOAD100" "$METRIC_PROC" "$HOST_REASONS"

        if [ "$HOST_STATUS" = "OK" ]; then
            OK_CNT=$((OK_CNT + 1))
        else
            WARN_CNT=$((WARN_CNT + 1))
        fi
    else
        HOST_STATUS="UNREACHABLE"
        HOST_REASONS="無法連線"
        append_log "$ts" "$host" "UNREACHABLE"
        append_csv "$ts" "$host" "UNREACHABLE"
        print_table_row "$host" "UNREACHABLE"
        UNREACH_CNT=$((UNREACH_CNT + 1))
    fi

    TOTAL_CNT=$((TOTAL_CNT + 1))

    if declare -F notify_host_status >/dev/null 2>&1; then
        notify_host_status "$ts" "$host" "$HOST_STATUS" "$HOST_REASONS"
    fi
}

main() {
    local mode="multi"
    if [ "${1:-}" = "--local" ]; then
        mode="local"
    elif [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
        echo "用法: $0 [--local]"
        echo "  (無參數)  依 ${HOSTS_FILE} 執行多機遠端監控"
        echo "  --local   僅執行本機單機監控（階段一／二測試用）"
        exit 0
    fi

    init_storage

    TOTAL_CNT=0
    OK_CNT=0
    WARN_CNT=0
    UNREACH_CNT=0

    local run_ts
    run_ts="$(date '+%F %T')"
    print_table_header "$run_ts" "$TARGET_PROC"

    if [ "$mode" = "local" ]; then
        check_one_host "local"
    else
        if [ ! -f "$HOSTS_FILE" ]; then
            echo "[ERROR] 找不到主機清單: $HOSTS_FILE" >&2
            echo "請先執行: cp \"${SCRIPT_DIR}/hosts.txt.example\" \"${HOSTS_FILE}\" 或執行 ./setup.sh" >&2
            exit 1
        fi

        while IFS= read -r raw_line || [ -n "$raw_line" ]; do
            raw_line="${raw_line%$'\r'}"
            local host
            host="$(printf '%s' "$raw_line" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
            [ -z "$host" ] && continue
            case "$host" in
                \#*) continue ;;
            esac

            check_one_host "$host"
        done < "$HOSTS_FILE"
    fi

    print_table_footer "$TOTAL_CNT" "$OK_CNT" "$WARN_CNT" "$UNREACH_CNT"
}

main "$@"
