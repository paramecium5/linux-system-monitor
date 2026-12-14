#!/usr/bin/env bash
set -euo pipefail

# Windows/WSL2 掛載目錄權限常為 777，需複製進容器並重設權限，避免 OpenSSH 拒絕私鑰
if [ -d /root/.ssh-host ]; then
    mkdir -p /root/.ssh
    cp -a /root/.ssh-host/. /root/.ssh/
    chown -R root:root /root/.ssh
    chmod 700 /root/.ssh
    find /root/.ssh -type f -exec chmod 600 {} +
    find /root/.ssh -type f -name '*.pub' -exec chmod 644 {} +
    if [ -f /root/.ssh/config ]; then
        sed -i 's|IdentityFile[[:space:]]\+.*/\.ssh/|IdentityFile /root/.ssh/|g' /root/.ssh/config
    fi
fi

mkdir -p /app/data

# cron 不會把容器的環境變數傳給腳本，所以寫成 monitor.sh 會讀取的 .env
env | grep -E '^(ALERT|NTFY)_' > /app/.env || true

if [ -f /app/hosts.txt ]; then
    echo "[entrypoint] 啟動初次巡邏..."
    /app/monitor.sh >> /app/data/cron.log 2>&1 || true
else
    echo "[entrypoint] 警告：尚未掛載 /app/hosts.txt，等待建立後由 cron 執行。"
fi

echo "[entrypoint] 啟動 cron 背景排程（每 5 分鐘巡邏一次）..."
exec cron -f
