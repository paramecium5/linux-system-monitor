#!/usr/bin/env bash
# reset.sh 測試：在暫存目錄用假的 HOME、crontab、docker、sudo 執行，不會動到真正的環境
set -uo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)" || exit 1
unset BASH_ENV SUDO_USER HOSTS_FILE DATA_DIR LOG_FILE CSV_FILE SCRIPT_DIR
W="$(mktemp -d)" || exit 1
trap 'rm -rf "$W"' EXIT
FAILED=0

eq() { if [ "$2" = "$3" ]; then echo "✔ $1"; else echo "✘ $1：應為「$3」，實際「$2」"; FAILED=1; fi; }

cat > "$W/shim.sh" <<EOF
crontab() {
    case "\${1:-}" in
        -l) cat "$W/cron" 2>/dev/null ;;
        -r) rm "$W/cron" ;;
        *)  cat > "$W/cron.new"; mv "$W/cron.new" "$W/cron" ;;
    esac
}
docker() { echo "docker \$*" >> "$W/calls"; }
sudo()   { echo "sudo \$*" >> "$W/calls"; }
id()     { [ "\$1" != node9 ]; }
cp()     { [ ! -e "$W/cp_fails" ] || return 1; command cp "\$@"; }
EOF

# 建立跑過 setup.sh、Docker 與監控之後的環境
P="$W/proj" H="$W/home"
fresh() {
    rm -rf "$P" "$H" "$W/cp_fails"; mkdir -p "$P/data" "$H/.ssh"; : > "$W/calls"
    command cp -a "$ROOT"/{reset.sh,config.env,.gitignore} "$P/"
    git -C "$P" init -q; git -C "$P" add -A
    git -C "$P" -c user.name=t -c user.email=t@example.invalid commit -qm init
    echo "old log" > "$P/data/monitor.log"
    echo "NTFY_TOPIC=t1" > "$P/.env"
    echo "cron output" > "$P/crontab.txt"
    printf '%s\n' '# node8@127.0.0.1' node1@127.0.0.1 node9@127.0.0.1 alice@127.0.0.1 node2@10.0.0.5 > "$P/hosts.txt"
    sed -i 's/^MEM_THRESHOLD=.*/MEM_THRESHOLD=1/' "$P/config.env"
    echo private > "$H/.ssh/id_ed25519"; echo public > "$H/.ssh/id_ed25519.pub"
    # vm2 的區塊少了 IdentityFile（被手動改過），後面緊接著使用者自己的設定
    cat > "$H/.ssh/config" <<'CFG'
Host before
    HostName 10.0.0.8

# linux-system-monitor (vm1)
Host vm1
    HostName 10.0.0.1
    IdentityFile ~/.ssh/id_ed25519

# linux-system-monitor (vm2)
Host vm2
    HostName 10.0.0.2
Host after
    HostName 10.0.0.9
    IdentityFile ~/.ssh/other
CFG
    chmod 600 "$H/.ssh/config"
    printf '%s\n' '0 3 * * * /usr/bin/backup' "*/5 * * * * $P/monitor.sh >> $P/data/cron.log 2>&1" > "$W/cron"
}
reset() { printf '%s\n' "$@" | HOME="$H" BASH_ENV="$W/shim.sh" "$P/reset.sh" >"$W/out" 2>&1; }
snapshot() { (cd "$W" && find proj home cron -type f -not -path '*/.git/*' -exec md5sum {} + | sort -k2); }
left() { (cd "$P" && for f in data hosts.txt .env crontab.txt; do [ ! -e "$f" ] || echo "$f"; done | paste -sd' '); }
backup() { cat "$H"/linux-system-monitor-backup-*/"$1" 2>/dev/null; }

fresh; before="$(snapshot)"; reset n
eq "選 n 時什麼都不改" "$(snapshot)" "$before"
eq "選 n 時不呼叫 docker 與 sudo" "$(cat "$W/calls")" ""

fresh; reset y n n; eq "還原正常結束" "$?" 0
eq "紀錄與設定都已刪除" "$(left)" ""
eq "config.env 還原成 git 的版本" "$(git -C "$P" status --porcelain)" ""
eq "只移除本專案的排程" "$(cat "$W/cron")" "0 3 * * * /usr/bin/backup"
eq "Docker 已清除" "$(grep -c 'compose down -v --rmi all' "$W/calls")" 1
eq "只移除 setup.sh 的別名，其他 SSH 設定保留" "$(grep '^Host ' "$H/.ssh/config" | paste -sd' ')" "Host before Host after"
eq "緊接在後的設定內容完整" "$(tail -2 "$H/.ssh/config" | xargs)" "HostName 10.0.0.9 IdentityFile ~/.ssh/other"
eq "~/.ssh/config 權限不變" "$(stat -c %a "$H/.ssh/config")" 600
eq "金鑰預設保留" "$(cat "$H/.ssh/id_ed25519")" private
eq "帳號預設保留" "$(grep -c userdel "$W/calls")" 0
eq "備份了 log、.env 與調過的門檻" "$(backup data/monitor.log)|$(backup .env)|$(backup config.env | grep ^MEM)" "old log|NTFY_TOPIC=t1|MEM_THRESHOLD=1"
eq "備份資料夾只有自己能讀" "$(stat -c %a "$H"/linux-system-monitor-backup-*)" 700
sleep 1; reset y n; eq "再跑一次也正常結束" "$?" 0

fresh; reset y y y
eq "選 y 時刪除金鑰" "$(ls "$H/.ssh")" config
eq "只刪除 hosts.txt 裡存在的本機 node 帳號" "$(grep userdel "$W/calls")" "sudo userdel -r node1"

fresh; touch "$W/cp_fails"; reset y n n
eq "備份失敗時中止，不刪除任何紀錄" "$? $(left)" "1 data hosts.txt .env crontab.txt"

fresh; echo "*/5 * * * * $P/monitor.sh >> $P/data/cron.log 2>&1" > "$W/cron"; reset y n n
eq "只有本專案的排程時，整份 crontab 移除" "$([ -e "$W/cron" ] && echo 還在)" ""

fresh; before="$(snapshot)"; SUDO_USER=someone reset y n n
eq "用 sudo 執行時拒絕，什麼都不改" "$? $(snapshot)" "1 $before"

exit "$FAILED"
