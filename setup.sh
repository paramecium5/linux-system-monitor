#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
SSH_DIR="${HOME}/.ssh"
KEY_FILE="${SSH_DIR}/id_ed25519"
SSH_CONFIG="${SSH_DIR}/config"
HOSTS_FILE="${SCRIPT_DIR}/hosts.txt"
DATA_DIR="${SCRIPT_DIR}/data"
CRON_LOG="${DATA_DIR}/cron.log"
ENV_FILE="${SCRIPT_DIR}/.env"

echo "============================================================"
echo " 多機遠端監控系統 — 教室環境初始化腳本 (setup.sh)"
echo "============================================================"

echo ""
echo "[1/5] 檢查 SSH 金鑰（存放於 ~/.ssh，不會放進專案資料夾）..."
mkdir -p "$SSH_DIR"
chmod 700 "$SSH_DIR"

if [ -f "$KEY_FILE" ]; then
    echo "  -> 已存在金鑰: $KEY_FILE（略過產生）"
else
    ssh-keygen -t ed25519 -N "" -f "$KEY_FILE" -C "monitor@$(hostname)"
    echo "  -> 已產生新的無密語金鑰: $KEY_FILE"
fi

echo ""
echo "[2/5] 設定被監控主機清單（hosts.txt 與 ~/.ssh/config）"
read -r -p "是否要互動式新增教室 VM 別名（會寫入 ~/.ssh/config 並產生 hosts.txt）？[y/N]: " ans
if [[ "${ans:-n}" =~ ^[Yy]$ ]]; then
    touch "$SSH_CONFIG"
    chmod 600 "$SSH_CONFIG"

    read -r -p "今天要監控幾台教室 VM？（預設 3）: " vm_count
    vm_count="${vm_count:-3}"

    {
        echo "# 由 setup.sh 產生於 $(date '+%F %T')"
    } > "$HOSTS_FILE"

    for i in $(seq 1 "$vm_count"); do
        echo ""
        echo "--- 設定第 ${i} 台主機 ---"
        read -r -p "  別名（預設 vm${i}）: " alias_name
        alias_name="${alias_name:-vm${i}}"
        read -r -p "  目標 IP（教室同學的 Windows IP 或 VM IP）: " ip_addr
        read -r -p "  目標 Linux 帳號（預設 ${USER}）: " remote_user
        remote_user="${remote_user:-$USER}"
        read -r -p "  SSH Port（VirtualBox 轉送常用 2222，預設 2222）: " ssh_port
        ssh_port="${ssh_port:-2222}"

        {
            echo ""
            echo "# linux-system-monitor (${alias_name})"
            echo "Host ${alias_name}"
            echo "    HostName ${ip_addr}"
            echo "    User ${remote_user}"
            echo "    Port ${ssh_port}"
            echo "    IdentityFile ${KEY_FILE}"
        } >> "$SSH_CONFIG"

        echo "$alias_name" >> "$HOSTS_FILE"
        echo "  -> 已登記 ${alias_name} -> ${remote_user}@${ip_addr}:${ssh_port}"
    done
else
    if [ ! -f "$HOSTS_FILE" ]; then
        cp "${SCRIPT_DIR}/hosts.txt.example" "$HOSTS_FILE"
        echo "  -> 已從 hosts.txt.example 複製出 hosts.txt，請手動編輯後再執行。"
    else
        echo "  -> 沿用現有的 hosts.txt"
    fi
fi

echo ""
echo "[3/5] 推播公鑰並測試免密碼登入..."
read -r -p "是否現在對 hosts.txt 內所有主機執行 ssh-copy-id 與首次連線確認？[Y/n]: " copy_ans
if [[ "${copy_ans:-y}" =~ ^[Yy]$ ]]; then
    # 先讀入陣列，避免 ssh-copy-id 互動輸入吃掉 while read 的標準輸入
    hosts=()
    while IFS= read -r raw_line || [ -n "$raw_line" ]; do
        raw_line="${raw_line%$'\r'}"
        host="$(printf '%s' "$raw_line" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
        [ -z "$host" ] && continue
        case "$host" in \#*|local) continue ;; esac
        hosts+=("$host")
    done < "$HOSTS_FILE"

    for host in "${hosts[@]}"; do
        echo "  -> 正在設定 ${host}（如要求輸入密碼，請輸入目標機器的使用者密碼）..."
        if ssh-copy-id -i "${KEY_FILE}.pub" "$host"; then
            if ssh -n -o StrictHostKeyChecking=accept-new -o BatchMode=yes -o ConnectTimeout=5 "$host" "echo \"     連線測試成功: \$(hostname)\""; then
                :
            else
                echo "     [WARN] ${host} 無密碼測試失敗，請檢查目標機 ~/.ssh 權限 (700/600)" >&2
            fi
        else
            echo "     [WARN] ${host} 公鑰複製失敗（請確認目標機已開 openssh-server 與連接埠轉送）" >&2
        fi
    done
fi

echo ""
echo "[4/5] 設定 cron 自動執行排程..."
mkdir -p "$DATA_DIR"
read -r -p "是否現在寫入目前使用者的 crontab？[Y/n]: " cron_ans
if [[ "${cron_ans:-y}" =~ ^[Yy]$ ]]; then
    while true; do
        read -r -p "  每幾分鐘執行一次？（1-59，預設 5）: " cron_min
        cron_min="${cron_min:-5}"
        if [[ "$cron_min" =~ ^[0-9]+$ ]] && [ "$cron_min" -ge 1 ] && [ "$cron_min" -le 59 ]; then
            break
        fi
        echo "  請輸入 1 到 59 之間的整數"
    done

    if [ "$cron_min" -eq 1 ]; then
        CRON_SCHED="* * * * *"
    else
        CRON_SCHED="*/${cron_min} * * * *"
    fi
    CRON_LINE="${CRON_SCHED} ${SCRIPT_DIR}/monitor.sh >> ${CRON_LOG} 2>&1"
    echo "  寫入排程：${CRON_LINE}"
    {
        crontab -l 2>/dev/null | grep -Fv "${SCRIPT_DIR}/monitor.sh" || true
        echo "$CRON_LINE"
    } | crontab -
    echo "  -> crontab 設定完成！目前排程內容（crontab -l）："
    crontab -l
fi

echo ""
echo "[5/5] 設定 ntfy 異常告警推播（選用，設定存放於 .env）..."
if grep -q '^NTFY_TOPIC=' "$ENV_FILE" 2>/dev/null; then
    echo "  -> .env 已有 NTFY_TOPIC，沿用現有設定"
else
    read -r -p "主機異常時是否推播通知到手機？[y/N]: " ntfy_ans
    if [[ "${ntfy_ans:-n}" =~ ^[Yy]$ ]]; then
        default_topic="lsm-$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n')"
        echo "  知道主題名的人都能看到通知內容（含主機名稱），請勿使用容易猜到的名稱。"
        while true; do
            read -r -p "  主題名（預設 ${default_topic}）: " topic
            topic="${topic:-$default_topic}"
            [[ "$topic" =~ ^[A-Za-z0-9_-]{1,64}$ ]] && break
            echo "  只能使用英文、數字、- 與 _，最多 64 個字"
        done
        {
            echo ""
            echo "ALERT_ENABLED=true"
            echo "NTFY_TOPIC=\"${topic}\""
            echo "# true：狀態改變才通知；false：異常期間每 5 分鐘都通知"
            echo "ALERT_ON_CHANGE_ONLY=true"
        } >> "$ENV_FILE"
        echo "  -> 已寫入 ${ENV_FILE}，請在手機 ntfy App 訂閱主題: ${topic}"

        # shellcheck source=lib/alert.sh
        source "${SCRIPT_DIR}/lib/alert.sh"
        ntfy_rc=0
        send_ntfy_post "https://ntfy.sh/${topic}" 5 "linux-system-monitor" "" "" "ntfy 設定完成" || ntfy_rc=$?
        if [ "$ntfy_rc" -eq 0 ]; then
            echo "  -> 已送出測試通知"
        elif [ "$ntfy_rc" -eq 127 ]; then
            echo "     [WARN] 找不到 curl 或 wget，請先執行 sudo apt install -y curl，否則不會推播" >&2
        else
            echo "     [WARN] 測試通知送出失敗，請檢查網路" >&2
        fi
    fi
fi

echo ""
echo "============================================================"
echo " 初始化完成！建議先手動測試一次："
echo "   ${SCRIPT_DIR}/monitor.sh"
echo "============================================================"
