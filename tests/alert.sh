#!/usr/bin/env bash
# ntfy 告警測試：用假的 curl 記錄推播，不會連到外部網路，也不會動到真正的 .env 與 crontab
set -uo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)" || exit 1
unset HOSTS_FILE DATA_DIR LOG_FILE CSV_FILE SCRIPT_DIR BASH_ENV ALERT_ENABLED NTFY_SERVER NTFY_TOPIC ALERT_ON_CHANGE_ONLY
W="$(mktemp -d)" || exit 1
trap 'rm -rf "$W"' EXIT
FAILED=0

eq() { if [ "$2" = "$3" ]; then echo "✔ $1"; else echo "✘ $1：應為「$3」，實際「$2」"; FAILED=1; fi; }

# $W/net_down 存在＝推播失敗；$W/proc_down 存在＝指定程序不在（狀態變成 WARNING）
cat > "$W/shim.sh" <<EOF
curl() {
    [ ! -e "$W/net_down" ] || return 7
    local a title=""
    for a in "\$@"; do case "\$a" in Title:*) title="\${a#Title: }" ;; esac; done
    echo "\$title -> \${!#}" >> "$W/pushes"
}
pgrep() { [ ! -e "$W/proc_down" ]; }
crontab() { [ "\${1:-}" = -l ] || cat >/dev/null; }
EOF

fresh() {
    rm -rf "$W/p" "$W/home" "$W/net_down" "$W/proc_down"
    mkdir "$W/p" "$W/home"; : > "$W/pushes"
    cp -a "$ROOT"/{monitor.sh,setup.sh,config.env,hosts.txt.example,lib} "$W/p/"
    sed -i 's/^\(DISK\|MEM\)_THRESHOLD=.*/\1_THRESHOLD=100/; s/^LOAD100_THRESHOLD=.*/LOAD100_THRESHOLD=999999/' "$W/p/config.env"
}
run() { BASH_ENV="$W/shim.sh" "$W/p/monitor.sh" --local >/dev/null 2>&1 </dev/null; }
# setup 回答...：前三題固定選 n，其餘回答接在後面
setup() { printf '%s\n' n n n "$@" | HOME="$W/home" BASH_ENV="$W/shim.sh" "$W/p/setup.sh" >"$W/out" 2>&1; }
pushes() { paste -sd'|' "$W/pushes"; }

fresh; printf 'ALERT_ENABLED=true\nNTFY_TOPIC=t1\nALERT_ON_CHANGE_ONLY=true\n' > "$W/p/.env"
run; eq "正常時不推播" "$(pushes)" ""
touch "$W/proc_down" "$W/net_down"; run
rm "$W/net_down"; run; eq "第一次推播失敗，網路恢復後會補發" "$(pushes)" "[WARNING] local -> https://ntfy.sh/t1"
run; eq "狀態沒變就不重複推播" "$(wc -l < "$W/pushes")" 1
rm "$W/proc_down"; run; eq "恢復正常時推播" "$(tail -1 "$W/pushes")" "[RECOVERED] local -> https://ntfy.sh/t1"

fresh; printf 'ALERT_ENABLED=true\nNTFY_TOPIC=t1\n' > "$W/p/.env"
touch "$W/proc_down"; run; run; eq "ALERT_ON_CHANGE_ONLY 預設關閉，異常時每次都推播" "$(wc -l < "$W/pushes")" 2

fresh; printf 'DISK_THRESHOLD=100' > "$W/p/.env"
setup y 'bad topic!' my-topic_1; eq "setup.sh 設定 ntfy 後正常結束" "$?" 0
eq "setup.sh 送出測試通知" "$(pushes)" "linux-system-monitor -> https://ntfy.sh/my-topic_1"
touch "$W/proc_down"; run; run
eq "monitor.sh 用 setup.sh 的設定推播，且不重複" "$(tail -n +2 "$W/pushes" | paste -sd'|')" "[WARNING] local -> https://ntfy.sh/my-topic_1"
eq "setup.sh 保留 .env 原有設定" "$(head -1 "$W/p/.env")" "DISK_THRESHOLD=100"
cp "$W/p/.env" "$W/env1"; setup
eq "再跑一次 setup.sh，.env 不變" "$(cmp "$W/p/.env" "$W/env1" 2>&1)" ""

fresh; setup n; eq "選 n 就不建立 .env，也不推播" "$([ -e "$W/p/.env" ] && echo 有)$(pushes)" ""

exit "$FAILED"
