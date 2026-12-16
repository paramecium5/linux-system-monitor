#!/usr/bin/env bash
# 專題自我檢驗程式：逐項對照題本第四節的 21 項驗收清單
#
# 用法：tests/verify.sh [專案路徑]      （預設為本檔所在的專案；也可指向解壓縮後的繳交資料夾）
#
# 功能測試全部在暫存目錄的「乾淨副本」進行，並在 127.0.0.1 的隨機埠啟動臨時 sshd，
# 用不同金鑰模擬多台主機。不會更動 ~/.ssh、crontab、hosts.txt 或 data/。
#
# 退出碼：0 全部齊備／1 程式有不合格項目／2 程式合格但繳交資料未齊／3 環境不足，無法檢驗
set -uo pipefail

ROOT="$(cd -- "${1:-$(dirname -- "${BASH_SOURCE[0]}")/..}" && pwd)" || exit 3
SSHD="$(command -v sshd || echo /usr/sbin/sshd)"
for c in "$SSHD" ssh ssh-keygen python3 pgrep free df timeout; do
    command -v "$c" >/dev/null || { echo "缺少 $c，無法檢驗（sudo apt install openssh-server python3 procps）" >&2; exit 3; }
done
[ -f "$ROOT/monitor.sh" ] || { echo "$ROOT 裡沒有 monitor.sh" >&2; exit 3; }

# 先清掉會覆寫設定的環境變數，避免測試寫到真正的資料或發出真的告警
unset HOSTS_FILE DATA_DIR LOG_FILE CSV_FILE SCRIPT_DIR BASH_ENV ALERT_ENABLED NTFY_TOPIC

W="$(mktemp -d)"
PIDS=()
cleanup() {
    [ "${#PIDS[@]}" -gt 0 ] && kill "${PIDS[@]}" 2>/dev/null
    rm -rf "$W"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

# ---------------------------------------------------------------- 結果紀錄
if [ -t 1 ]; then G=$'\e[32m' R=$'\e[31m' Y=$'\e[33m' B=$'\e[1m' N=$'\e[0m'; else G='' R='' Y='' B='' N=''; fi
declare -A STATE TITLE POINTS
ORDER=()
ITEM=""

item() {
    ITEM="$1"; ORDER+=("$1"); POINTS[$1]="$2"; TITLE[$1]="$3"; STATE[$1]=PASS
    printf '\n%s%s  %s%s（%s 分）\n' "$B" "$1" "$3" "$N" "$2"
}
ok()   { printf '   %s✔%s %s\n' "$G" "$N" "$1"; }
bad()  { printf '   %s✘ %s%s\n' "$R" "$1" "$N"; STATE[$ITEM]=FAIL; }
todo() { printf '   %s… 待補：%s%s\n' "$Y" "$1" "$N"; [ "${STATE[$ITEM]}" = FAIL ] || STATE[$ITEM]=TODO; }
check() { local d="$1"; shift; if "$@"; then ok "$d"; else bad "$d"; fi; }
eq()    { if [ "$2" = "$3" ]; then ok "$1（$2）"; else bad "$1：應為「$3」，實際「$2」"; fi; }

near()  { [[ "$1" =~ ^[0-9]+$ ]] && [ "$(( $1 > $2 ? $1 - $2 : $2 - $1 ))" -le "$3" ]; }

# ---------------------------------------------------------------- 乾淨副本
# 只取 git 會帶走的檔案（已追蹤＋未忽略），等同別人 clone 下來看到的內容
mkdir "$W/pristine" "$W/elsewhere" "$W/home" "$W/ssh"
if git -C "$ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    (cd "$ROOT" && git ls-files -co --exclude-standard -z |
        while IFS= read -r -d '' f; do [ -e "$f" ] && printf '%s\0' "$f"; done |
        tar --null -T - -cf -) | tar -xf - -C "$W/pristine"
else
    (cd "$ROOT" && tar --exclude=./data --exclude=./hosts.txt --exclude=./.env -cf - .) | tar -xf - -C "$W/pristine"
fi

conf() { sed -i "s|^$1=.*|$1=$2|" "$P/config.env"; }

# fresh 主機...：換一份全新副本，門檻設為已知值，主機清單為參數
COPY=0
fresh() {
    COPY=$((COPY + 1)); P="$W/proj$COPY"
    cp -a "$W/pristine" "$P"
    conf DISK_THRESHOLD 80; conf MEM_THRESHOLD 80; conf LOAD100_THRESHOLD 200
    conf TARGET_PROC cron;  conf SSH_TIMEOUT 2
    [ $# -eq 0 ] || printf '%s\n' "$@" > "$P/hosts.txt"
}

# 在別的工作目錄執行，順便驗證腳本沒有依賴相對路徑
run() {
    (cd "$W/elsewhere" && BASH_ENV="$W/shim.sh" timeout "${LIMIT:-60}" "$P/monitor.sh" "$@") \
        >"$W/out" 2>"$W/err" </dev/null
    RC=$?
}

csv()  { echo "$P/data/metrics.csv"; }
logf() { echo "$P/data/monitor.log"; }
# get 主機 欄名：該主機最後一筆的某一欄
get() {
    awk -F, -v h="$1" -v c="$2" '
        NR==1 {for (i=1;i<=NF;i++) col[$i]=i; next}
        $col["host"]==h {v=$col[c]} END {print v}' "$(csv)" 2>/dev/null
}
rows() { awk -F, -v h="$1" 'NR>1 && $2==h' "$(csv)" 2>/dev/null | wc -l; }

# ---------------------------------------------------------------- 模擬主機
# mknode 名稱 磁碟% 記憶體(千分比) loadavg 程序(0=存在 1=不存在)
mknode() {
    local d="$W/node/$1"; mkdir -p "$d/bin"
    cat > "$d/bin/df" <<EOF
#!/bin/sh
case "\$*" in
    *--output=pcent*) printf 'Use%%%%\n %s%%%%\n' $2 ;;
    *) printf 'Filesystem 1K-blocks Used Available Use%%%% Mounted on\n/dev/sim 100 %s 1 %s%%%% /\n' $2 $2 ;;
esac
EOF
    cat > "$d/bin/free" <<EOF
#!/bin/sh
echo "               total        used        free      shared  buff/cache   available"
echo "Mem:            1000         $3           1           0           1           1"
echo "Swap:              0           0           0"
EOF
    printf '#!/bin/sh\nexit %s\n' "$5" > "$d/bin/pgrep"
    echo "$4 0.10 0.10 1/100 1234" > "$d/loadavg"
    chmod +x "$d/bin/"*
}
mknode node1 47 386 0.29 0     # OK；0.29 用來抓 %d 無條件捨去的錯誤
mknode node2 91 400 1.50 0     # WARNING（磁碟）
mknode node3 55 604 0.05 0     # OK
mknode node4 10 100 0.00 1     # WARNING（程序不在）

cat > "$W/ssh/session.sh" <<EOF
#!/bin/bash
case "\$1" in
    real) ;;
    hang) exec sleep 30 ;;
    *)  d="$W/node/\$1"
        PATH="\$d/bin:\$PATH"
        SSH_ORIGINAL_COMMAND="\${SSH_ORIGINAL_COMMAND//\/proc\/loadavg/\$d/loadavg}" ;;
esac
exec /bin/bash -c "\$SSH_ORIGINAL_COMMAND"
EOF
chmod +x "$W/ssh/session.sh"

ssh-keygen -q -t ed25519 -N '' -f "$W/ssh/hostkey"
cat > "$W/ssh/sshd_config" <<EOF
ListenAddress 127.0.0.1
HostKey $W/ssh/hostkey
AuthorizedKeysFile $W/ssh/authorized_keys
PidFile none
StrictModes no
UsePAM no
PasswordAuthentication no
KbdInteractiveAuthentication no
EOF
# 隨機埠可能剛好被占用，失敗就換一個（避開 32768 以上的系統自動分配範圍）
for _ in {1..10}; do
    SSH_PORT=$((RANDOM % 12000 + 20000))
    "$SSHD" -D -p "$SSH_PORT" -f "$W/ssh/sshd_config" -E "$W/ssh/sshd.log" &
    SSHD_PID=$!
    for _ in {1..50}; do
        grep -q "Server listening" "$W/ssh/sshd.log" 2>/dev/null && break 2
        kill -0 "$SSHD_PID" 2>/dev/null || break
        sleep 0.1
    done
    kill "$SSHD_PID" 2>/dev/null; : > "$W/ssh/sshd.log"
done
PIDS+=("$SSHD_PID")
echo "[127.0.0.1]:$SSH_PORT $(cut -d' ' -f1,2 "$W/ssh/hostkey.pub")" > "$W/ssh/known_hosts"

ME="$(id -un)"
: > "$W/ssh/config"
add_host() { # 別名 帳號 埠
    ssh-keygen -q -t ed25519 -N '' -f "$W/ssh/key_$1"
    printf 'Host %s\n HostName 127.0.0.1\n User %s\n Port %s\n IdentityFile %s\n' "$1" "$2" "$3" "$W/ssh/key_$1" >> "$W/ssh/config"
    printf 'restrict,command="%s %s" %s\n' "$W/ssh/session.sh" "$1" "$(cat "$W/ssh/key_$1.pub")" >> "$W/ssh/authorized_keys"
}
for h in node1 node2 node3 node4 real hang; do add_host "$h" "$ME" "$SSH_PORT"; done
add_host ghost no-such-user "$SSH_PORT"     # 帳號不存在（題本建議的單機離線模擬法）
add_host dead  "$ME" 1                      # 沒有服務的埠：Connection refused

# 接受 TCP 連線但永遠不回應的主機，用來驗證逾時
python3 -I - "$W/silent.port" <<'EOF' &
import socket, sys, time
s = socket.socket(); s.bind(("127.0.0.1", 0)); s.listen(20)
open(sys.argv[1], "w").write(str(s.getsockname()[1]))
time.sleep(900)
EOF
PIDS+=($!)
for _ in {1..50}; do [ -s "$W/silent.port" ] && break; sleep 0.1; done
add_host silent "$ME" "$(cat "$W/silent.port")"

cat >> "$W/ssh/config" <<EOF
Host *
 IdentitiesOnly yes
 UserKnownHostsFile $W/ssh/known_hosts
EOF

# monitor.sh 會重設 PATH，所以用 BASH_ENV 注入函式，讓真正的 ssh 改讀測試用設定檔
cat > "$W/shim.sh" <<EOF
ssh() { echo "\$*" >> "$W/ssh/args.log"; command ssh -F "$W/ssh/config" "\$@"; }
timeout() {
    local x a=()
    for x in "\$@"; do a+=("\$x"); [ "\$x" != ssh ] || a+=(-F "$W/ssh/config"); done
    echo "\${a[*]}" >> "$W/ssh/args.log"; command timeout "\${a[@]}"
}
EOF

if ! ssh -n -F "$W/ssh/config" -o BatchMode=yes -o ConnectTimeout=5 node1 true 2>"$W/err"; then
    echo "臨時 sshd 無法登入，無法檢驗階段三：" >&2; cat "$W/err" "$W/ssh/sshd.log" >&2; exit 3
fi

echo "${B}多機遠端監控系統 — 驗收清單自我檢驗${N}"
echo "專案：$ROOT"

# ================================================================ 階段一
truth_disk="$(python3 -I -c 'import os,math; s=os.statvfs("/"); u=s.f_blocks-s.f_bfree; print(math.ceil(100*u/(u+s.f_bavail)))')"
# free 的 used 定義隨 procps 版本不同（total-available 或 total-free-buff/cache），兩種都算
truth_mem() {
    awk '{gsub(":","",$1); m[$1]=$2} END {t=m["MemTotal"];
        printf "%.0f %.0f", (t-m["MemAvailable"])*100/t, (t-m["MemFree"]-m["Buffers"]-m["Cached"]-m["SReclaimable"])*100/t}' /proc/meminfo
}
load_now() { awk '{printf "%.0f", $1*100}' /proc/loadavg; }

PROC="vfy$$"     # 名稱不重複，同時跑兩份檢驗才不會互相干擾
cp "$(command -v sleep)" "$W/$PROC"; "$W/$PROC" 900 & VPROC=$!; PIDS+=("$VPROC")

fresh real; conf TARGET_PROC "$PROC"
read -r mem_a mem_b <<< "$(truth_mem)"
l1="$(load_now)"; run --local; l2="$(load_now)"
LOCAL_RC=$RC
L_DISK="$(get local disk)" L_MEM="$(get local mem)" L_LOAD="$(get local load100)" L_PROC="$(get local proc_running)"
r1="$(load_now)"; run; r2="$(load_now)"
R_DISK="$(get real disk)" R_MEM="$(get real mem)" R_LOAD="$(get real load100)" R_PROC="$(get real proc_running)"

item 1-1 2 "能正確取得磁碟使用率"
eq "--local 正常結束，退出碼" "$LOCAL_RC" 0
check "本機：$L_DISK%，系統呼叫 statvfs 算出 $truth_disk%" near "$L_DISK" "$truth_disk" 1
check "經 SSH：$R_DISK%" near "$R_DISK" "$truth_disk" 1

item 1-2 2 "能正確取得記憶體使用率"
mem_ok() { near "$1" "$mem_a" 3 || near "$1" "$mem_b" 3; }
check "本機：$L_MEM%，由 /proc/meminfo 算出 $mem_a% 或 $mem_b%（依 free 版本而定）" mem_ok "$L_MEM"
check "經 SSH：$R_MEM%" mem_ok "$R_MEM"

item 1-3 2 "能正確取得系統負載"
load_ok() { near "$1" "$2" 1 || near "$1" "$3" 1; }
check "本機：load×100 = $L_LOAD，執行前後 /proc/loadavg 為 $l1 → $l2" load_ok "$L_LOAD" "$l1" "$l2"
check "經 SSH：load×100 = $R_LOAD，執行前後為 $r1 → $r2" load_ok "$R_LOAD" "$r1" "$r2"

item 1-4 2 "能檢查指定程序是否存在"
eq "測試程序執行中，本機判定為 1" "$L_PROC" 1
eq "測試程序執行中，經 SSH 判定為 1" "$R_PROC" 1
kill "$VPROC"; wait "$VPROC" 2>/dev/null
run --local; eq "程序結束後，本機改判為 0" "$(get local proc_running)" 0
run;         eq "程序結束後，經 SSH 改判為 0" "$(get real proc_running)" 0

item 1-5 2 "取得的數值為純整數（含系統負載）"
ints() { [[ "$1 $2 $3 $4" =~ ^[0-9]+\ [0-9]+\ [0-9]+\ [0-9]+$ ]]; }
check "本機四項皆為純整數：$L_DISK $L_MEM $L_LOAD $L_PROC" ints "$L_DISK" "$L_MEM" "$L_LOAD" "$L_PROC"
check "經 SSH 四項皆為純整數：$R_DISK $R_MEM $R_LOAD $R_PROC" ints "$R_DISK" "$R_MEM" "$R_LOAD" "$R_PROC"
fresh node1
echo "0.29 0.10 0.10 1/100 1234" > "$W/loadavg"
sed -i "s|/proc/loadavg|$W/loadavg|g" "$P/monitor.sh" "$P"/lib/*.sh
run --local; eq "本機負載 0.29 四捨五入為 29（用 %d 會變 28）" "$(get local load100)" 29
fresh node1; run; eq "經 SSH 負載 0.29 四捨五入為 29" "$(get node1 load100)" 29

# ================================================================ 階段二
item 2-1 2 "門檻值以變數定義，可調整"
for v in DISK_THRESHOLD MEM_THRESHOLD LOAD100_THRESHOLD; do
    check "config.env 定義了 $v" grep -qE "^$v=[0-9]+" "$W/pristine/config.env"
done
if grep -nE -- '-(gt|ge|lt|le) +"?[1-9][0-9]+' "$W/pristine/monitor.sh" "$W/pristine"/lib/*.sh >"$W/hard"; then
    bad "腳本裡有寫死的門檻數字：$(head -1 "$W/hard" | sed "s|$W/pristine/||")"
else
    ok "腳本裡沒有寫死的門檻數字"
fi

item 2-2 2 "調低門檻後，確實會觸發異常判定"
# node1 固定回報 disk=47 mem=39 load=29。門檻等於數值時不算超過，少 1 就要觸發
for t in "DISK_THRESHOLD 47 磁碟" "MEM_THRESHOLD 39 記憶體" "LOAD100_THRESHOLD 29 負載"; do
    read -r var val name <<< "$t"
    fresh node1; run; before="$(get node1 status)"
    conf "$var" "$val";        run; edge="$(get node1 status)"
    conf "$var" "$((val - 1))"; run; after="$(get node1 status)"
    eq "$name=$val：門檻預設 → $val → $((val - 1))" "$before → $edge → $after" "OK → OK → WARNING"
    grep -q "^node1 .*WARNING" "$W/out" || bad "$name 超標時，總表沒有顯示 WARNING"
    tail -1 "$(logf)" | grep -q WARNING || bad "$name 超標時，log 沒有記錄 WARNING"
done
fresh node4; run; eq "指定程序不在時" "$(get node4 status)" WARNING

fresh node1 ghost node2
run; cp "$(logf)" "$W/log1"; cp "$(csv)" "$W/csv1"; run; run

item 2-3 2 "log 檔每行都有時間戳記"
TS='^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}'
eq "執行 3 次、每次 3 台的 log 行數" "$(wc -l < "$(logf)")" 9
eq "沒有時間戳記的行數（含離線主機）" "$(grep -cvE "$TS " "$(logf)")" 0

item 2-4 2 "log 使用附加寫入，不會蓋掉先前紀錄"
prefix() { cmp -s "$1" <(head -c "$(wc -c < "$1")" "$2") && [ "$(wc -c < "$2")" -gt "$(wc -c < "$1")" ]; }
check "重複執行後，第 1 次的 log 原封不動且有新增" prefix "$W/log1" "$(logf)"
check "重複執行後，第 1 次的 CSV 原封不動且有新增" prefix "$W/csv1" "$(csv)"

item 2-5 2 "有產出 CSV 歷史數據，且標題列只出現一次"
eq "執行 3 次後的標題列數" "$(grep -c '^timestamp,' "$(csv)")" 1
check "標題列在第一行" grep -q '^timestamp,' <(head -1 "$(csv)")
eq "資料列數" "$(tail -n +2 "$(csv)" | wc -l)" 9
eq "欄位數（離線主機也要對齊）" "$(awk -F, '{print NF}' "$(csv)" | sort -u | paste -sd' ')" 7
check "CSV 時間戳含 ISO-8601 時區偏移（對齊 Grafana）" grep -qE '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}([+-][0-9]{2}:[0-9]{2}|Z),' <(tail -n +2 "$(csv)")

item 2-6 2 "cron 設定正確，能自動定時執行"
cron_ok() { # 檢查一行 crontab 的寫法
    local l="$1"
    [[ "$l" =~ ^([0-9*/,-]+[[:space:]]+){5}/[^[:space:]]*monitor\.sh ]] || { bad "$2：時間欄位或絕對路徑不正確：$l"; return; }
    [[ "$l" =~ \>\>[[:space:]]*/[^[:space:]]+[[:space:]]+2\>\&1[[:space:]]*$ ]] || { bad "$2：輸出沒有用「>> 絕對路徑 2>&1」導入 log：$l"; return; }
    [[ "$(sed 's/\\%//g' <<< "$l")" != *%* ]] || { bad "$2：有未跳脫的 %：$l"; return; }
    ok "$2：五欄時間、絕對路徑、>> log 2>&1 都正確"
}
# 用假的 crontab 與假的 HOME 跑 setup.sh，真正的 crontab 不受影響
fresh
echo "0 3 * * * /usr/bin/true" > "$W/cron"
cat > "$W/setup_shim.sh" <<EOF
crontab() {
    if [ "\${1:-}" = -l ]; then cat "$W/cron"
    else cat > "$W/cron.new" && mv "$W/cron.new" "$W/cron"; fi
}
EOF
setup_run() { printf 'n\nn\ny\n\nn\n' | HOME="$W/home" USER="$ME" BASH_ENV="$W/setup_shim.sh" timeout 60 "$P/setup.sh" >"$W/setup.out" 2>&1; }
setup_run; SETUP_RC=$?; setup_run
LINE="$(grep -F "$P/monitor.sh" "$W/cron" || true)"
eq "setup.sh 執行兩次，排程只有一行" "$(grep -cF "$P/monitor.sh" "$W/cron")" 1
check "setup.sh 保留使用者原有的其他排程" grep -q '/usr/bin/true' "$W/cron"
if [ -n "$LINE" ]; then
    cron_ok "$LINE" "setup.sh 產生的排程"
    printf 'node1\nnode3\n' > "$P/hosts.txt"
    CMD="$(sed -E 's/^([^[:space:]]+[[:space:]]+){5}//' <<< "$LINE")"
    as_cron() { (cd "$W/home" && env -i HOME="$W/home" LOGNAME="$ME" SHELL=/bin/sh PATH=/usr/bin:/bin BASH_ENV="$W/shim.sh" timeout 60 /bin/sh -c "$CMD" </dev/null) >"$W/cronmail" 2>&1; }
    as_cron
    eq "以 cron 的精簡環境執行，兩台都有紀錄" "$(get node1 status) $(get node3 status)" "OK OK"
    check "總表有導入 cron.log" grep -q node3 "$P/data/cron.log"
    rm "$P/hosts.txt"; as_cron
    check "出錯時，錯誤訊息也進 cron.log" grep -q ERROR "$P/data/cron.log"
    eq "沒有輸出漏給 cron（位元組）" "$(wc -c < "$W/cronmail")" 0
fi
REAL_LINE="$(crontab -l 2>/dev/null | grep -v '^[[:space:]]*#' | grep -F monitor.sh | head -1)"
if [ -n "$REAL_LINE" ]; then
    cron_ok "$REAL_LINE" "這台機器目前的 crontab"
    pgrep -x cron >/dev/null || todo "cron 服務沒有在執行"
else
    todo "這台機器的 crontab 還沒有 monitor.sh 的排程（執行 ./setup.sh）"
fi

# ================================================================ 階段三
item 3-1 4 "已設定 SSH 金鑰，連線時不需輸入密碼"
: > "$W/ssh/args.log"
fresh node1; run
eq "以金鑰登入測試主機" "$(get node1 status)" OK
check "ssh 帶有 BatchMode=yes（金鑰有問題時不會停在密碼提示）" grep -q 'BatchMode=yes' "$W/ssh/args.log"
check "setup.sh 能產生金鑰" test -s "$W/home/.ssh/id_ed25519"
no_passphrase() { ssh-keygen -y -P '' -f "$1" >/dev/null 2>&1; }
check "產生的金鑰沒有密語（cron 才能用）" no_passphrase "$W/home/.ssh/id_ed25519"
fresh node1 node3
{ cat "$W/shim.sh" "$W/setup_shim.sh"; echo 'ssh-copy-id() { :; }'; } > "$W/copy_shim.sh"
printf 'n\ny\nn\nn\n' | HOME="$W/home" USER="$ME" BASH_ENV="$W/copy_shim.sh" timeout 60 "$P/setup.sh" >"$W/setup.out" 2>&1
eq "setup.sh 逐台測試登入，並印出對方主機名稱的次數" "$(grep -c "連線測試成功: $(hostname)\$" "$W/setup.out")" 2
REAL_HOSTS=()
[ -f "$ROOT/hosts.txt" ] && mapfile -t REAL_HOSTS < <(tr -d '\r' < "$ROOT/hosts.txt" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' | grep -vE '^(#|$|local$)')
if [ "${#REAL_HOSTS[@]}" -eq 0 ]; then
    todo "還沒有 hosts.txt 或裡面沒有遠端主機，無法確認實際主機的金鑰登入"
else
    for h in "${REAL_HOSTS[@]}"; do
        if ssh -n -o BatchMode=yes -o ConnectTimeout=5 -o UpdateHostKeys=no "$h" true 2>/dev/null; then
            ok "實際主機 $h 可免密碼登入"
        else
            todo "實際主機 $h 目前無法免密碼登入"
        fi
    done
fi

item 3-2 4 "主機清單獨立成檔案，新增主機不需修改腳本"
check "附有 hosts.txt.example" test -s "$W/pristine/hosts.txt.example"
if grep -nE '([0-9]{1,3}\.){3}[0-9]{1,3}' "$W/pristine/monitor.sh" "$W/pristine"/lib/*.sh >"$W/hard"; then
    bad "監控腳本裡有寫死的 IP：$(head -1 "$W/hard" | sed "s|$W/pristine/||")"
else
    ok "監控腳本裡沒有寫死的 IP"
fi
fresh node1; run; n1="$(tail -n +2 "$(csv)" | wc -l)"
echo node3 >> "$P/hosts.txt"; run
eq "只在清單加一行 node3，就多檢查一台" "$n1 → $(( $(tail -n +2 "$(csv)" | wc -l) - n1 ))" "1 → 2"
fresh; printf '# 註解\n\n  node1  \r\n   # 縮排註解\nnode2\r\nnode3' > "$P/hosts.txt"; run
eq "註解、空行、前後空白、CRLF、結尾無換行都能處理" "$(tail -n +2 "$(csv)" | cut -d, -f2 | paste -sd' ')" "node1 node2 node3"

item 3-3 4 "能以迴圈逐一取得多台機器的狀態"
: > "$W/ssh/args.log"
fresh node1 node2 node3 node4; run
ALL_OUT="$(cat "$W/out")"
eq "退出碼" "$RC" 0
for e in "node1 OK 47 39 29 1" "node2 WARNING 91 40 150 1" "node3 OK 55 60 5 1" "node4 WARNING 10 10 0 0"; do
    h="${e%% *}"
    eq "$h 的數值來自它自己" "$h $(get "$h" status) $(get "$h" disk) $(get "$h" mem) $(get "$h" load100) $(get "$h" proc_running)" "$e"
done
check "ssh 帶有 -n（不會吃掉主機清單）" grep -qE '(^| )-n ' "$W/ssh/args.log"

item 3-4 4 "能輸出彙整多台機器的總表"
for e in "node1 OK 47%" "node2 WARNING 91%" "node3 OK 55%" "node4 WARNING 10%"; do
    read -r h s d <<< "$e"
    check "總表有 $h：$s、$d" grep -qE "^$h +$s +$d" <<< "$ALL_OUT"
done
fresh node1 node2 ghost; run
check "統計列正確：$(tail -1 "$W/out")" grep -qE '3 台.*正常 1.*警告 1.*無法連線 1' "$W/out"

item 3-5 4 "目標機器離線時，能正確標示為無法連線"
fresh node1 node2 node3; run; before="$(get node2 status)"
cp "$W/ssh/authorized_keys" "$W/ssh/ak.bak"
grep -v 'session.sh node2"' "$W/ssh/ak.bak" > "$W/ssh/authorized_keys"; run; during="$(get node2 status)"
OFF_OUT="$(cat "$W/out")"; OFF_LOG="$(tail -2 "$(logf)" | head -1)"; OFF_OTHERS="$(get node1 status) $(get node3 status) $(rows node3)"; OFF_VALS="$(get node2 disk)$(get node2 mem)"
cp "$W/ssh/ak.bak" "$W/ssh/authorized_keys"; run; after="$(get node2 status)"
eq "node2 上線 → 離線 → 恢復" "$before → $during → $after" "WARNING → UNREACHABLE → WARNING"
check "總表標示無法連線" grep -qE '^node2 +UNREACHABLE' <<< "$OFF_OUT"
check "log 有記錄：$OFF_LOG" grep -q 'node2 UNREACHABLE' <<< "$OFF_LOG"
eq "CSV 離線那筆的數值欄留空" "[$OFF_VALS]" "[]"

item 3-6 4 "單一台機器連不上時，不影響其他機器的檢查"
eq "node2 離線時，前後的 node1、node3 照常檢查" "$OFF_OTHERS" "OK OK 2"
fresh ghost node1 dead silent node3
t0=$SECONDS; LIMIT=40 run; dt=$((SECONDS - t0))
eq "三種連不上的情況：帳號不存在／拒絕連線／連上但無回應" \
   "$(get ghost status) $(get dead status) $(get silent status)" "UNREACHABLE UNREACHABLE UNREACHABLE"
eq "夾在中間與最後的主機" "$(get node1 status) $(get node3 status)，退出碼 $RC" "OK OK，退出碼 0"
check "沒有卡住：逾時設 2 秒，總共 $dt 秒" test "$dt" -le 10
fresh node1 hang node3; LIMIT=20 run
eq "登入成功後才卡死的主機，不會擋住後面的 node3" "$(get hang status) $(get node3 status)" "UNREACHABLE OK"

# ================================================================ 繳交完整性
item 4-1 1 "程式碼齊全，能在乾淨環境中執行"
for f in monitor.sh setup.sh config.env hosts.txt.example lib/collect.sh lib/evaluate.sh lib/record.sh lib/alert.sh README.md; do
    [ -s "$W/pristine/$f" ] || bad "缺少 $f（或被 .gitignore 排除）"
done
for f in monitor.sh setup.sh lib/collect.sh lib/evaluate.sh lib/record.sh lib/alert.sh; do
    bash -n "$W/pristine/$f" 2>/dev/null || bad "$f 語法錯誤"
    ! grep -q $'\r' "$W/pristine/$f" || bad "$f 是 Windows 換行（CRLF），在 Linux 無法執行"
done
check "monitor.sh、setup.sh 有執行權限" test -x "$W/pristine/monitor.sh" -a -x "$W/pristine/setup.sh"
eq "乾淨副本執行 setup.sh 的退出碼" "$SETUP_RC" 0
fresh; run
check "忘了建立 hosts.txt 時有清楚的錯誤訊息" grep -q 'hosts.txt' "$W/err"
SECRET='-----BEGIN [A-Z ]*PRIVATE KEY-----|gh[pousr]_[A-Za-z0-9]{36}|github_pat_[A-Za-z0-9_]{40}'
leak="$(grep -rlE --exclude-dir=.git -e "$SECRET" "$ROOT" 2>/dev/null | head -3)"
if git -C "$ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    git -C "$ROOT" log -p --all 2>/dev/null | grep -qaE -e "$SECRET" && leak="$leak（git 歷史）"
fi
if [ -n "$leak" ]; then bad "發現私鑰或 GitHub token：$leak"; else ok "專案檔案與 git 歷史都沒有私鑰或 GitHub token"; fi

item 4-2 1 "成果說明完備"
# 只能用關鍵字判斷「有沒有寫」，寫得好不好要自己看
DOCS="$(cat "$ROOT"/*.md 2>/dev/null)"
for pdf in "$ROOT"/*期末專題*.pdf; do
    [ -f "$pdf" ] && command -v pdftotext >/dev/null && DOCS+="$(pdftotext "$pdf" - 2>/dev/null)"
done
for k in "組員分工:組員.*(分工|負責)|分工表|組員名單" "系統架構:系統架構" "執行方式:執行方式|快速開始|如何執行" "環境架設與遇到的困難:遇到的?(困難|問題)"; do
    if grep -qE "${k#*:}" <<< "$DOCS"; then ok "有「${k%%:*}」"; else todo "說明文件或成果簡報裡找不到「${k%%:*}」"; fi
done

item 4-3 1 "附上實際跑出來的執行紀錄（log 與 CSV 各一份）"
LOGF="$ROOT/data/monitor.log"; CSVF="$ROOT/data/metrics.csv"
if [ -s "$LOGF" ] && [ -s "$CSVF" ]; then
    eq "log 中沒有時間戳記的行數" "$(grep -cvE "$TS " "$LOGF")" 0
    eq "CSV 標題列數" "$(grep -c '^timestamp,' "$CSVF")" 1
    gaps="$(python3 -I - "$CSVF" <<'EOF'
import csv, sys
from datetime import datetime
times = {}
for r in csv.DictReader(open(sys.argv[1], encoding="utf-8")):
    times.setdefault(r["host"], []).append(datetime.strptime(r["timestamp"][:19].replace("T", " "), "%Y-%m-%d %H:%M:%S"))
print(max([sum(270 <= (b - a).total_seconds() <= 330 for a, b in zip(t, t[1:])) for t in times.values()] or [0]))
EOF
)"
    if [ "${gaps:-0}" -ge 3 ]; then ok "有 $gaps 次間隔約 5 分鐘的連續紀錄，可證明 cron 自動執行"
    else todo "間隔約 5 分鐘的連續紀錄只有 ${gaps:-0} 次，讓 cron 多跑一陣子（畫面 ⑤ 需要）"; fi
    for s in OK WARNING UNREACHABLE; do
        grep -q ",$s," "$CSVF" || todo "CSV 還沒有 $s 的紀錄（做門檻／離線測試時會留下）"
    done
else
    todo "沒有 data/monitor.log 與 data/metrics.csv（被 .gitignore 排除，打包 zip 時要另外放進去）"
fi

item 4-4 1 "附上 crontab -l 的輸出內容"
CRON_TXT="$(find "$ROOT" -maxdepth 2 -iname '*crontab*' -type f -not -path '*/.git/*' | head -1)"
if [ -n "$CRON_TXT" ] && grep -q 'monitor\.sh' "$CRON_TXT"; then
    ok "已附上 ${CRON_TXT#"$ROOT"/}"
else
    todo "專案裡沒有 crontab 輸出檔（crontab -l > crontab.txt；若改放簡報截圖可忽略）"
fi

# ================================================================ 總結
printf '\n%s━━━━━━━━━━ 總結 ━━━━━━━━━━%s\n' "$B" "$N"
declare -A CNT=([PASS]=0 [TODO]=0 [FAIL]=0) PTS=([PASS]=0 [TODO]=0 [FAIL]=0)
for i in "${ORDER[@]}"; do
    s="${STATE[$i]}"; CNT[$s]=$((CNT[$s] + 1)); PTS[$s]=$((PTS[$s] + POINTS[$i]))
    case "$s" in PASS) m="${G}合格${N}" ;; TODO) m="${Y}待補${N}" ;; FAIL) m="${R}不合格${N}" ;; esac
    case "$i" in 2-2|3-5|3-6) star=" ★ 簡報須附前後對照截圖" ;; *) star="" ;; esac
    printf '%s  %s  %s%s\n' "$i" "$m" "${TITLE[$i]}" "$star"
done
echo
echo "合格 ${CNT[PASS]} 項（${PTS[PASS]} 分）／待補 ${CNT[TODO]} 項（${PTS[TODO]} 分）／不合格 ${CNT[FAIL]} 項（${PTS[FAIL]} 分），共 ${#ORDER[@]} 項 50 分"
echo "「待補」＝程式沒問題，但實際環境或繳交資料還沒備齊。截圖與簡報內容無法由程式代驗。"

[ "${CNT[FAIL]}" -eq 0 ] || exit 1
[ "${CNT[TODO]}" -eq 0 ] || exit 2
exit 0
