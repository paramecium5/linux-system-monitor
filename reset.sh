#!/usr/bin/env bash
# 清除 setup.sh 與 Docker 建立的環境，還原成剛 clone 的狀態；刪除前先備份到家目錄
set -euo pipefail

if [ -n "${SUDO_USER:-}" ]; then
    echo "請直接執行 ./reset.sh，不要加 sudo，否則會清到 root 的排程與 SSH 設定。" >&2
    exit 1
fi

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
SSH_CONFIG="${HOME}/.ssh/config"
KEY_FILE="${HOME}/.ssh/id_ed25519"
BACKUP_DIR="${HOME}/linux-system-monitor-backup-$(date '+%Y%m%d-%H%M%S')"
cd "$SCRIPT_DIR"

confirm() {
    local ans
    read -r -p "$1 [y/N]: " ans
    [[ "${ans:-n}" =~ ^[Yy]$ ]]
}

config_changed() {
    git rev-parse --is-inside-work-tree >/dev/null 2>&1 && ! git diff --quiet -- config.env
}

# 只認 hosts.txt 裡的 node數字@本機，避免誤刪其他帳號
sim_users=()
if [ -f hosts.txt ]; then
    while IFS= read -r name; do
        if id "$name" >/dev/null 2>&1; then sim_users+=("$name"); fi
    done < <(sed -nE 's/^[[:space:]]*(node[0-9]+)@(127\.0\.0\.1|localhost)[[:space:]]*$/\1/p' hosts.txt | sort -u)
fi

echo "============================================================"
echo " 多機遠端監控系統：還原環境 (reset.sh)"
echo "============================================================"
echo "會清除："
echo "  - 本專案的 cron 排程（其他排程保留）"
echo "  - 本專案的 Docker 容器、網路與映像檔"
echo "  - data/、hosts.txt、.env、crontab.txt，並還原 config.env"
echo "  - setup.sh 寫進 ~/.ssh/config 的主機別名（其他設定保留）"
echo "刪除前會備份到 ${BACKUP_DIR}"
echo ""
if ! confirm "確定要還原環境嗎？"; then
    echo "已取消，沒有更動任何東西。"
    exit 0
fi

delete_key=false
if [ -f "$KEY_FILE" ] && confirm "是否也刪除 SSH 金鑰 ${KEY_FILE}？（刪除後無法復原，若 GitHub 或其他地方也在用請選 N）"; then
    delete_key=true
fi

delete_users=false
if [ "${#sim_users[@]}" -gt 0 ] && confirm "是否也刪除模擬主機帳號與其家目錄：${sim_users[*]}？（需要 sudo）"; then
    delete_users=true
fi

echo ""
echo "[1/5] 移除 cron 排程..."
current_cron="$(crontab -l 2>/dev/null || true)"
if grep -qF "${SCRIPT_DIR}/monitor.sh" <<< "$current_cron"; then
    remaining="$(grep -vF "${SCRIPT_DIR}/monitor.sh" <<< "$current_cron" || true)"
    if [ -n "$remaining" ]; then
        crontab - <<< "$remaining"
    else
        crontab -r
    fi
    echo "  -> 已移除"
else
    echo "  -> 沒有本專案的排程"
fi

echo ""
echo "[2/5] 清除 Docker..."
if command -v docker >/dev/null 2>&1; then
    docker_cmd=(docker)
    docker info >/dev/null 2>&1 || docker_cmd=(sudo docker)
    if "${docker_cmd[@]}" compose down -v --rmi all --remove-orphans; then
        echo "  -> 已清除"
    elif "${docker_cmd[@]}" rm -f linux-monitor linux-monitor-grafana; then
        echo "  -> 已刪除容器（docker compose 無法使用，映像檔保留）"
    else
        echo "     [WARN] Docker 清除失敗，請確認 Docker 服務是否啟動" >&2
    fi
else
    echo "  -> 沒有安裝 Docker，略過"
fi

echo ""
echo "[3/5] 備份紀錄與設定..."
mkdir -m 700 "$BACKUP_DIR"
for item in data hosts.txt .env crontab.txt; do
    if [ -e "$item" ]; then cp -r -- "$item" "$BACKUP_DIR/"; fi
done
if config_changed; then cp -- config.env "$BACKUP_DIR/"; fi
if [ -f "$SSH_CONFIG" ]; then cp -- "$SSH_CONFIG" "$BACKUP_DIR/ssh_config"; fi
echo "  -> ${BACKUP_DIR}"

echo ""
echo "[4/5] 刪除執行紀錄與設定..."
# 容器建立的檔案屬於 root，一般權限刪不掉時才用 sudo
rm -rf -- data hosts.txt .env crontab.txt 2>/dev/null || sudo rm -rf -- data hosts.txt .env crontab.txt
if config_changed; then git checkout -q -- config.env; fi
echo "  -> 已刪除"

echo ""
echo "[5/5] 清除 SSH 設定..."
if [ -f "$SSH_CONFIG" ]; then
    # 從 setup.sh 的標記開始，刪掉 Host 那行與其下縮排的設定
    cleaned="$(awk '
        /^# linux-system-monitor \(/ { skip = 1; next }
        skip == 1 && /^Host /        { skip = 2; next }
        skip == 2 && /^[ \t]+[^ \t]/ { next }
        { skip = 0; print }' "$SSH_CONFIG")"
    printf '%s\n' "$cleaned" > "$SSH_CONFIG"
    echo "  -> 已移除 setup.sh 建立的主機別名"
fi
if [ "$delete_key" = true ]; then
    rm -f -- "$KEY_FILE" "${KEY_FILE}.pub"
    echo "  -> 已刪除金鑰"
fi
if [ "$delete_users" = true ]; then
    for name in "${sim_users[@]}"; do
        if sudo userdel -r "$name" 2>/dev/null; then
            echo "  -> 已刪除帳號 ${name}"
        else
            echo "     [WARN] 帳號 ${name} 刪除失敗，可能還有程序在執行" >&2
        fi
    done
fi

echo ""
echo "============================================================"
echo " 還原完成！備份位置：${BACKUP_DIR}"
echo " 重新開始：先建立 hosts.txt，再執行 ./setup.sh"
echo "============================================================"
