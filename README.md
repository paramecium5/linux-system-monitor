# 多機遠端監控系統（Linux System Monitor）

開源軟體實務期末專題：一套以純 Bash 實作、透過 `cron` 定時巡邏多台 Linux 主機、自動判定異常並記錄 Log/CSV 的遠端監控系統，並整合 **Docker（打包監控端）**、**Grafana CSV 外掛（視覺化儀表板）** 與 **`ntfy`（開源異常推播）**。

---

## 一、系統架構

核心設計原則為**「腳本與執行環境解耦」**：監控邏輯完全使用標準 Bash 與 OpenSSH，不論在原生 Ubuntu、教室 VirtualBox VM 或 Docker 容器中皆可直接執行。

```text
    ┌─────────────────────────────────┐    ┌─────────────────────────────┐
    │  Grafana (CSV Datasource 外掛)  │    │  ntfy (開源推播通知服務)    │
    │  唯讀讀取 data/metrics.csv      │    │  異常時接收 HTTPS 推播      │
    └────────────────▲────────────────┘    └──────────────▲──────────────┘
                     │ 唯讀共用 data/                     │ curl (選用)
┌────────────────────┴────────────────────────────────────┴──────────────────┐
│  監控端（原生 Ubuntu + cron，或 Docker 容器 monitor）                      │
│  monitor.sh ──▶ config.env + .env / hosts.txt                              │
│     ├── lib/collect.sh   （階段一：SSH 抓取 4 項純整數指標）               │
│     ├── lib/evaluate.sh  （階段二：比對門檻變數，判定 OK / WARNING）       │
│     ├── lib/record.sh    （階段二/三：時間戳 log、7 欄 CSV、總表）         │
│     └── lib/alert.sh     （進階告警：異常時透過 ntfy 推播通知）            │
└───────────────┬───────────────────────┬───────────────────────┬────────────┘
           SSH  │                  SSH  │                  SSH  │
                ▼                       ▼                       ▼
         ┌─────────────┐         ┌─────────────┐         ┌─────────────┐
         │     vm1     │         │     vm2     │         │     vm3     │
         │  (教室 VM)  │         │  (教室 VM)  │         │  (教室 VM)  │
         └─────────────┘         └─────────────┘         └─────────────┘
```

### 專案目錄說明

| 檔案 / 目錄 | 用途 |
| :--- | :--- |
| `monitor.sh` | 主程式（支援預設多機模式與 `--local` 單機驗證模式） |
| `setup.sh` | 教室還原用開機準備腳本（建立 `~/.ssh` 金鑰、寫入 `~/.ssh/config`、複製公鑰、設定 `cron` 與選用的 `ntfy` 告警） |
| `reset.sh` | 還原環境：清除排程、Docker、`data/`、`hosts.txt`、`.env` 與 SSH 別名，刪除前先備份 |
| `config.env` | 門檻變數（`DISK_THRESHOLD`、`MEM_THRESHOLD`、`LOAD100_THRESHOLD`、`TARGET_PROC`）與路徑設定 |
| `hosts.txt.example` | 主機清單範本（複製成 `hosts.txt` 使用，支援空行與 `#` 註解） |
| `lib/collect.sh` | 階段一：收集磁碟 %、記憶體 %、系統負載 ×100、指定程序狀態（皆為純整數） |
| `lib/evaluate.sh` | 階段二：比對門檻變數，判定 `OK` / `WARNING` 並整理異常原因 |
| `lib/record.sh` | 階段二/三：附加寫入時間戳 `monitor.log`、單標題 7 欄 `metrics.csv`、輸出對齊總表 |
| `lib/alert.sh` | 進階告警：串接開源推播工具 `ntfy`，異常（`WARNING` / `UNREACHABLE`）時自動推播通知 |
| `docker/`、`docker-compose.yml` | 容器化打包「監控端（Ubuntu 24.04 + cron）」與「Grafana CSV 儀表板」 |

---

## 二、快速開始（原生 Ubuntu / 教室環境）

### 1. 被監控端（每台目標 Ubuntu VM）事前準備
在每一台被監控的 Ubuntu 上安裝並確認 SSH 伺服器正在監聽：
```bash
sudo apt update && sudo apt install -y openssh-server
ss -tln | grep ':22'   # 看到 LISTEN 即完成
```
若目標機是教室 Windows 裡的 VirtualBox（NAT 模式）：
- 在 VirtualBox「設定 → 網路 → 進階 → 連接埠轉送」新增規則：`主機埠 2222 → 客體埠 22`。
- 在同學的 Windows 用 `ipconfig` 查出 Windows IP。

### 2. 監控端一鍵初始化（教室每次還原後執行）
```bash
git clone <你的倉庫網址>
cd linux-system-monitor
chmod +x monitor.sh setup.sh reset.sh
./setup.sh
```
`setup.sh` 會依序引導完成：
1. 在 `~/.ssh/` 建立無密語 `ed25519` 金鑰（絕不放進專案資料夾）
2. 將教室隨機電腦的 IP 與 Port 2222 寫入 `~/.ssh/config` 別名（如 `vm1`、`vm2`、`vm3`），並產生 `hosts.txt`
3. 對每台主機執行 `ssh-copy-id` 與首次主機金鑰信任（`known_hosts`）
4. 安裝定時執行的 `crontab`（可自訂 1–59 分鐘，預設每 5 分鐘一次；全絕對路徑並以 `>> data/cron.log 2>&1` 導出輸出）
5. 選用：設定 `ntfy` 異常告警推播，寫入 `.env` 並送出一則測試通知

要清空重來時執行 `./reset.sh`（不要加 `sudo`）。它會先把紀錄與設定備份到 `~/linux-system-monitor-backup-<時間>/`，再還原成剛 clone 的狀態。SSH 金鑰與 `node1` 這類模擬帳號預設保留，執行時可選擇一併刪除。

### 3. 手動執行驗證
```bash
# 階段一／二：單機快速檢查本機
./monitor.sh --local

# 階段三：多機遠端巡邏（讀取 hosts.txt）
./monitor.sh
```

---

## 三、進階部署：Docker 監控端 ＋ Grafana CSV 儀表板

確認宿主機已安裝 Docker 與 Compose v2 外掛，且已完成上述 `hosts.txt` 與 `~/.ssh` 設定後啟動：

```bash
# Ubuntu 若尚未安裝 Docker / Compose v2 外掛（執行 docker compose 報 unknown shorthand flag: 'd' 時）：
sudo apt update && sudo apt install -y docker.io docker-compose-v2

# 建置並啟動監控端與 Grafana
docker compose up -d --build
```
> 若使用 Docker 官方套件庫安裝，`docker-compose-v2` 改裝 `docker-compose-plugin`。若較舊版 Ubuntu（如 20.04）`apt` 找不到外掛，可改由官方 GitHub 下載單一執行檔：
> ```bash
> sudo mkdir -p /usr/local/lib/docker/cli-plugins
> sudo curl -SL "https://github.com/docker/compose/releases/latest/download/docker-compose-linux-$(uname -m)" \
>   -o /usr/local/lib/docker/cli-plugins/docker-compose
> sudo chmod +x /usr/local/lib/docker/cli-plugins/docker-compose
> ```
> 若出現 `permission denied`，請執行 `sudo usermod -aG docker $USER && newgrp docker`。不要改用 `sudo docker compose`，`${HOME}` 會變成 `/root`，容器就讀不到你的 SSH 金鑰。
- `monitor` 容器會自動修正掛載進來的 SSH 金鑰權限（700/600）、立即跑一次初次巡邏，並每 5 分鐘透過 `cron` 更新 `data/metrics.csv` 與 `data/monitor.log`。
- 宿主機 `crontab` 與 Docker `monitor` 容器請二選一，不要同時啟用。兩者共用同一個 `data/` 目錄時會交錯寫入 `cron.log` 與 `metrics.csv`，且容器以 `root` 建立的 `data/alert_state` 會導致宿主機沒有寫入權限。若已使用宿主機 `crontab`、只想開 Grafana 看圖表，改執行 `docker compose up -d --no-deps grafana`。
- 開啟瀏覽器前往 `http://localhost:3000`，即可直接看到自動載入的 Grafana 儀表板（免登入可瀏覽，管理員預設 `admin` / `admin`）。
- 停止容器：`docker compose down`

### 開啟 ntfy 開源異常告警推播（選用）
1. 宿主機推播會優先使用 `curl`，找不到時改用 `wget`。若兩者皆未安裝，先執行 `sudo apt update && sudo apt install -y curl`。
2. 執行 `./setup.sh`，最後一題選 `y`。主題名可直接用預設的亂數名稱，因為知道名稱的人都能看到通知內容。
3. 在手機 **ntfy** App 訂閱該主題，或用瀏覽器開啟 `https://ntfy.sh/<主題名>`。
4. 調低門檻或讓任一主機離線後執行 `./monitor.sh`，即可在手機 / 瀏覽器即時收到推播通知。

設定存放在專案根目錄的 `.env`（已列入 `.gitignore`，重新 clone 後要再設定一次）：
```bash
ALERT_ENABLED=true
NTFY_TOPIC="<主題名>"
ALERT_ON_CHANGE_ONLY=true   # 狀態改變才通知；false 則異常期間每 5 分鐘都通知
```
Docker 版也讀取同一份 `.env`，修改後執行 `docker compose up -d` 生效。

---

## 四、驗收測試操作指引（對應關鍵截圖項目）

1. **正常運作（畫面 ②）**：
   ```bash
   cat hosts.txt
   ./monitor.sh
   ```
2. **門檻調低測試（驗收 2-2、畫面 ③）**：
   - 先拍「預設門檻（80/80/200）」執行 `./monitor.sh` 顯示 `OK` 的截圖。
   - 編輯 `config.env`，將 `MEM_THRESHOLD=1`（或 `DISK_THRESHOLD=1`）後再執行 `./monitor.sh`，拍下狀態轉為 `WARNING` 與超標原因的截圖。測試完記得調回 `80`。
3. **主機離線測試（驗收 3-5、3-6、畫面 ④）**：
   - 讓排在中間的主機（例如 `vm2`）離線：在該 VM 執行 `sudo systemctl stop ssh.socket ssh` 或直接關機（單機模擬則改名該帳號的 `authorized_keys` 或加入 `ghost@127.0.0.1`）。
   - 執行 `./monitor.sh`，確認 `vm2` 標記為 `UNREACHABLE`，且**排在後面的 `vm3` 照常完成檢查**。
4. **自動化證明（驗收 2-6、4-3、4-4、畫面 ⑤）**：
   ```bash
   crontab -l
   tail -n 20 data/monitor.log
   head -n 20 data/metrics.csv
   ```

---

## 五、安全注意事項與常見排錯

- **嚴禁上傳或打包私鑰**：SSH 私鑰必須永遠放在 `~/.ssh/`，`.gitignore` 已預設排除 `id_ed25519*`、`*.pem`、`.env` 與 `data/`。繳交壓縮檔前請再次確認不含私鑰或 GitHub Token。
- **好好的機器被判 `UNREACHABLE`**：檢查是否已手動 `ssh <主機>` 信任主機金鑰、目標機是否有 `openssh-server` 監聽、VirtualBox 連接埠轉送與 Windows 防火牆是否放行。
- **除錯指令**：執行 `bash -x ./monitor.sh` 可逐行展開每個變數與指令實際執行結果。

---

## 六、環境架設與遇到的困難

本專題採用**教室多台實體電腦 Windows ＋ VirtualBox Ubuntu 24.04 虛擬機**跨網路實測（平時開發則搭配單機模式與自動化測試腳本驗證）：

1. **教室電腦重開機還原導致金鑰與主機指紋消失**：每次還原後 `~/.ssh` 與 `crontab` 皆被清空，`BatchMode=yes` 會因未記錄 `known_hosts` 直接判定 `UNREACHABLE`。解法是撰寫 `setup.sh`，開機後一鍵產生無密語 `ed25519` 金鑰、設定 VirtualBox NAT 連接埠轉送（`2222 -> 22`）對應的 `~/.ssh/config` 別名，並以 `StrictHostKeyChecking=accept-new` 自動完成首次指紋信任與排程寫入。
2. **教室 Ubuntu 桌面版未預裝 `curl` 導致 `ntfy` 無法推播**：實測發現乾淨 Ubuntu Desktop 僅內建 `wget` 而無 `curl`，且原本先檢查工具才過濾 `OK` 狀態，造成正常列也被警告洗版。解法是在 `lib/alert.sh` 先過濾 `OK` 與未變更狀態，並實作 `curl` 優先、自動切換 `wget` 備援推播。
3. **宿主機 `crontab` 與 Docker `monitor` 容器雙重排程衝突**：同時啟動宿主機排程與 `docker compose up -d` 時，容器內第二個 `cron` 因橋接網路連不到教室 VM 而寫入假 `UNREACHABLE`，並以 `root` 建立 `data/alert_state`。解法是確立單一排程原則（宿主機排程搭配 `docker compose up -d --no-deps grafana` 唯讀看圖），並在 `lib/alert.sh` 加上狀態檔寫入權限保護。
