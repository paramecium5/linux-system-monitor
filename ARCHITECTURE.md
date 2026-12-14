# `linux-system-monitor` 系統架構說明

## 1. 專案定位與整體架構

`linux-system-monitor` 是一套 **Agentless（免代理程式）、Pull-based（主動拉取）** 的多機 Linux 系統監控工具，完全以純 **Bash + OpenSSH + `cron`** 實作，並可選配 **Docker + Grafana（CSV Datasource 外掛）** 進行視覺化。

其核心架構原則有二：
1. **腳本與執行環境解耦**：所有監控邏輯僅依賴標準 Linux CLI 工具（`bash`、`ssh`、`df`、`free`、`pgrep`、`awk`、`sed`），無論直接跑在原生 Ubuntu 主機的 `cron` 或包進 Docker 容器，執行的都是同一份腳本。
2. **以 Append-only 檔案作為模組介面**：監控端將結果持續附加至 `data/metrics.csv`（結構化歷史資料）與 `data/monitor.log`（人類可讀日誌）；視覺化端（Grafana）不與監控程式直接通訊，僅以唯讀方式掛載並讀取 `data/metrics.csv`。

```text
                       ┌───────────────────────────────────────────────┐
                       │  Grafana 11.4 (marcusolsson-csv-datasource)   │
                       │  每 30s 自動刷新，直讀 /var/lib/grafana/csv/   │
                       └───────────────────────▲───────────────────────┘
                                               │ 只讀共用 ./data/metrics.csv
┌──────────────────────────────────────────────┴───────────────────────────────┐
│  監控端（原生 Ubuntu + user crontab，或 Docker monitor 容器 + /etc/cron.d）    │
│                                                                              │
│  [入口] monitor.sh ──source──▶ config.env + .env（門檻、路徑、告警設定）      │
│           │                    hosts.txt（目標主機清單，不進版控）             │
│           ├──▶ lib/collect.sh   (Stage 1: 單次 SSH / 本機收集 4 項純整數指標) │
│           ├──▶ lib/evaluate.sh  (Stage 2: 純整數門檻判定 OK / WARNING)        │
│           ├──▶ lib/record.sh    (Stage 2/3: 寫入 log、7 欄 CSV、終端機總表)   │
│           └──▶ lib/alert.sh     (進階告警: ntfy 推播 notify_host_status)      │
└─────────────────────────┬──────────────────────────┬─────────────────────────┘
                     SSH  │ (BatchMode, Timeout=5s)  │ SSH
                          ▼                          ▼
                  ┌──────────────┐           ┌──────────────┐
                  │ 目標主機 vm1 │           │ 目標主機 vm2 │  ...
                  └──────────────┘           └──────────────┘
```

---

## 2. 目錄結構與核心模組

| 路徑 | 角色與職責 |
| :--- | :--- |
| [monitor.sh](monitor.sh) | 主入口（CLI 與 `cron` 共用）。負責補齊 `PATH`、載入設定與函式庫、解析 `--local` 模式或逐行讀取 `hosts.txt`，編排每台主機的收集→判斷→記錄流程。 |
| [config.env](config.env) | 集中式設定檔。定義告警門檻（`DISK_THRESHOLD`、`MEM_THRESHOLD`、`LOAD100_THRESHOLD`）、目標程序（`TARGET_PROC`）、`SSH_TIMEOUT`、檔案路徑與 `ntfy` 告警參數（可由不進版控的 `.env` 覆蓋）。 |
| [lib/collect.sh](lib/collect.sh) | **指標收集層**。提供 `collect_metrics` 統一入口，依 `host` 是否為 `local` 分派至 `collect_local_metrics` 或 `collect_remote_metrics`，輸出 4 個純非負整數指標。 |
| [lib/evaluate.sh](lib/evaluate.sh) | **狀態評估層**。提供 `evaluate_metrics` 與 `format_load100`，依門檻計算 `OK` / `WARNING` 並組合異常原因字串。 |
| [lib/record.sh](lib/record.sh) | **持久化與輸出層**。提供 `init_storage`、`append_log`、`append_csv` 與終端機對齊總表輸出函式（`print_table_header` / `print_table_row` / `print_table_footer`）。 |
| [lib/alert.sh](lib/alert.sh) | **告警推播層**。實作 `notify_host_status`，在 `ALERT_ENABLED=true` 且設定 `NTFY_TOPIC` 時以 `curl` 發送 `ntfy` 異常通知（支援 `ALERT_ON_CHANGE_ONLY` 狀態去重與恢復通知）。 |
| [tests/verify.sh](tests/verify.sh) | **自我檢驗腳本**。逐項驗證題本 21 項驗收指標，於暫存目錄起臨時 `sshd` 模擬多機環境，不更動正式設定與資料。 |
| [tests/alert.sh](tests/alert.sh) | **告警測試**。以假的 `curl` 驗證 `ntfy` 推播、失敗補發與 `setup.sh` 的告警設定，不連外部網路。 |
| [tests/reset.sh](tests/reset.sh) | **還原測試**。以假的 `HOME`、`crontab`、`docker`、`sudo` 驗證 `reset.sh` 只刪除本專案的東西。 |
| [setup.sh](setup.sh) | 互動式環境初始化腳本（針對會還原的教室/測試機設計）：產生無密語 `ed25519` 金鑰、寫入 `~/.ssh/config` 與 `hosts.txt`、執行 `ssh-copy-id` 與首次主機金鑰信任、安裝使用者 `crontab`。 |
| [reset.sh](reset.sh) | 還原環境：先停止排程與 Docker，再備份，最後刪除 `setup.sh` 與執行期產生的檔案。備份失敗就中止。 |
| [hosts.txt.example](hosts.txt.example) | 主機清單範本（實際的 `hosts.txt` 已列入 [.gitignore](.gitignore)）。支援 SSH config 別名、`user@ip` 或特殊字面值 `local`。 |
| [docker-compose.yml](docker-compose.yml) | 編排 `monitor` 與 `grafana` 兩個服務，透過 `./data` bind mount 共享 CSV 資料。 |
| [docker/Dockerfile.monitor](docker/Dockerfile.monitor) | 基於 `ubuntu:24.04` 建立監控容器，安裝必要工具並寫入 `/etc/cron.d/linux-monitor`（每 5 分鐘執行）。 |
| [docker/entrypoint.sh](docker/entrypoint.sh) | 容器啟動腳本：複製宿主機 `~/.ssh` 並修正權限與 `IdentityFile` 路徑、立即執行初次巡邏，最後 `exec cron -f`。 |
| [docker/grafana/provisioning/datasources/csv.yaml](docker/grafana/provisioning/datasources/csv.yaml) | 自動佈建名為 `MonitorCSV`（`uid: monitor-csv`）的本地端 CSV 資料源，指向 `/var/lib/grafana/csv/metrics.csv`。 |
| [docker/grafana/provisioning/dashboards/dashboards.yaml](docker/grafana/provisioning/dashboards/dashboards.yaml) | 掛載 `/var/lib/grafana/dashboards` 為 Grafana 檔案型儀表板提供者。 |
| [docker/grafana/dashboards/system-monitor.json](docker/grafana/dashboards/system-monitor.json) | 預建 4 個 Panel 的儀表板定義（歷史紀錄總表 + 磁碟/記憶體/負載 3 張時序圖）。 |

---

## 3. 核心執行流程與資料流

### 3.1 啟動與模組載入（`monitor.sh`）
1. 在 [monitor.sh](monitor.sh) 啟用 `set -euo pipefail`，並於 [monitor.sh](monitor.sh) 明確重設標準 `PATH` 與計算絕對路徑 `SCRIPT_DIR`（確保在 `cron` 極簡環境下不依賴當前工作目錄）。
2. 依序 `source` 載入 `config.env`、本地覆蓋檔 `.env`（若存在，不進版控）、`lib/collect.sh`、`lib/evaluate.sh`、`lib/record.sh`。
3. **進階告警掛鉤**：若 `ALERT_ENABLED=true` 且 `lib/alert.sh` 存在，會動態載入 [lib/alert.sh](lib/alert.sh)，並在每台主機檢查結束後呼叫 `notify_host_status "$ts" "$host" "$HOST_STATUS" "$HOST_REASONS"`，以 `curl` 推播至 `ntfy`（失敗僅輸出 `[WARN]`，不中斷後續主機巡邏）。
4. `main()`（[monitor.sh](monitor.sh)）呼叫 `init_storage` 建立 `DATA_DIR`；僅在 `CSV_FILE` 不存在或為空（`[ ! -s "$CSV_FILE" ]`）時寫入單次 CSV 標題列（[lib/record.sh](lib/record.sh)）。
5. 主機清單解析（[monitor.sh](monitor.sh)）：逐行讀取 `HOSTS_FILE`，處理無結尾換行（`|| [ -n "$raw_line" ]`）、剝除 Windows CRLF（`${raw_line%$'\r'}`）、去除前後空白，並略過空行與 `#` 註解行。

### 3.2 單機檢查管線（`check_one_host`）
每台主機在 [monitor.sh](monitor.sh) 依序經過四個階段：

1. **收集階段 — `collect_metrics`（[lib/collect.sh](lib/collect.sh)）**
   - 收集 4 項純整數指標並寫入全域變數：
     - `METRIC_DISK`：`df --output=pcent / | tail -n 1 | tr -dc '0-9'`（根目錄磁碟使用率 `0~100`）
     - `METRIC_MEM`：`free | awk 'NR==2 {printf "%.0f", $3*100/$2}'`（記憶體 `used/total` 四捨五入百分比）
     - `METRIC_LOAD100`：`awk '{printf "%.0f", $1*100}' /proc/loadavg`（1 分鐘 load average × 100 四捨五入，例如 `1.50` → `150`）
     - `METRIC_PROC`：`pgrep -x "$target_proc"` 是否命中（`1` = 存活，`0` = 未執行）
   - **遠端最佳化與安全性（[lib/collect.sh](lib/collect.sh)）**：
     - 先以正則 `^[a-zA-Z0-9._-]+$` 驗證 `target_proc`，防止遠端 shell injection。
     - 將 4 個指令組合成單一 `remote_cmd`，透過 **單次 SSH 連線** 一次取回 4 個以空白分隔的值，並以 `is_integer` 驗證 4 欄皆為純非負整數。
     - SSH 強制使用 `-n`（避免吃掉外層 `while read` 的 stdin）、`-o BatchMode=yes`（禁止互動詢問密碼或 host key）與 `-o ConnectTimeout="$ssh_timeout"`。
2. **失敗隔離（容錯）**
   - `collect_metrics` 放在 `if ...; then ... else ... fi` 條件中（[monitor.sh](monitor.sh)），因此任一主機離線、逾時、認證失敗或回傳非整數時，**不會觸發 `set -e` 中止整個腳本**，而是標記為 `UNREACHABLE` 並繼續巡邏後續主機。
3. **門檻判斷 — `evaluate_metrics`（[lib/evaluate.sh](lib/evaluate.sh)）**
   - 以純整數比較（`-gt` / `-ne`）檢查 `disk > DISK_THRESHOLD`、`mem > MEM_THRESHOLD`、`load100 > LOAD100_THRESHOLD`、`proc != 1`。
   - 任一超標即設 `HOST_STATUS="WARNING"` 並以 `;` 串接原因至 `HOST_REASONS`；全數正常則為 `OK`。
4. **記錄與輸出 — `lib/record.sh`**
   - **Log（`data/monitor.log`）**：以 `>>` 附加寫入時間戳紀錄（[lib/record.sh](lib/record.sh)），將 `load100` 轉為小數兩位、`proc` 轉為 `UP`/`DOWN`，異常時附上 `[reasons]`。
   - **CSV（`data/metrics.csv`）**：固定 7 欄 schema：`timestamp,host,status,disk,mem,load100,proc_running`（[lib/record.sh](lib/record.sh) 與 [lib/record.sh](lib/record.sh)）。離線主機亦會寫入一筆紀錄，但 4 個數值欄位留空（`${ts},${host},UNREACHABLE,,,,`）。
   - **終端機總表**：格式化對齊輸出至 `stdout`（`cron` 模式下會導向 `data/cron.log`），結尾由 `print_table_footer` 彙總正常/警告/無法連線台數。

### 3.3 視覺化資料流（Grafana）
- `grafana` 服務使用官方 `grafana/grafana:11.4.0` 映像檔，啟動時透過 `GF_INSTALL_PLUGINS=marcusolsson-csv-datasource` 與 `GF_PLUGIN_ALLOW_LOCAL_MODE=true` 啟用本地 CSV 外掛（[docker-compose.yml](docker-compose.yml)）。
- [system-monitor.json](docker/grafana/dashboards/system-monitor.json) 定義了 4 個面板並設為每 `30s` 自動刷新：
  1. **歷史紀錄總表（Table）**：依 `timestamp` 降冪排序，對 `status` 欄位套用綠/橘/紅底色對應。
  2. **磁碟使用率 (%)**、**記憶體使用率 (%)**、**系統負載 (`load100`)**：三張 Timeseries 圖表皆透過 Grafana `partitionByValues` transformation 依 `host` 欄位拆分為多條曲線。

---

## 4. 部署與初始化機制

系統支援兩種執行拓撲：

1. **原生 Linux + `crontab`**：
   - 執行 [setup.sh](setup.sh) 互動完成 5 步驟：建立 `~/.ssh/id_ed25519`（無密語）→ 產生 `~/.ssh/config` 與 `hosts.txt` → 逐台執行 `ssh-copy-id` 與 `StrictHostKeyChecking=accept-new` 預熱 `known_hosts` → 冪等寫入自訂間隔排程（1–59 分鐘，預設每 5 分鐘，`grep -Fv` 先移除同路徑舊排程再寫入）→ 選用的 `ntfy` 告警設定（寫入 `.env`）。
   - 注意 [setup.sh](setup.sh) 特意先將 `hosts.txt` 讀入陣列再跑 `for` 迴圈呼叫 `ssh-copy-id`，避免互動式密碼輸入搶走 `while read` 的 stdin。
2. **Docker Compose（監控端 + Grafana）**：
   - `monitor` 容器將宿主機 `${HOME}/.ssh` 以唯讀方式掛載到 `/root/.ssh-host`（[docker-compose.yml](docker-compose.yml)），啟動時由 [docker/entrypoint.sh](docker/entrypoint.sh) 複製到容器內 `/root/.ssh`、修正 `700`/`600`/`644` 權限（避開 Windows/WSL2 bind mount 權限 777 被 OpenSSH 拒用的問題），並用 `sed` 將 `config` 內的 `IdentityFile .../.ssh/` 重寫為 `/root/.ssh/`。
   - 容器啟動時會先同步執行一次 `/app/monitor.sh`（確保 `metrics.csv` 立刻有資料供 Grafana 讀取），接著 `exec cron -f` 交由 `/etc/cron.d/linux-monitor` 每 5 分鐘執行（[docker/entrypoint.sh](docker/entrypoint.sh)）。
   - `docker-compose.yml` 把 `.env` 的告警參數傳成容器環境變數。`cron` 不會把環境變數傳給腳本，所以 `entrypoint.sh` 再寫成 `/app/.env`。

---

## 5. 建置、測試與除錯現況

- **無編譯步驟，附帶獨立自我檢驗腳本**：[tests/verify.sh](tests/verify.sh) 可於暫存目錄以臨時 `sshd` 自動驗證 21 項驗收指標，不影響本機 `~/.ssh`、`crontab`、`hosts.txt` 或 `data/`。
- **現有驗證方式**（詳見 [README.md](README.md)）：
  - 本機快速煙霧測試：`./monitor.sh --local`
  - 路徑與告警參數覆寫：`config.env` 的路徑變數（`SCRIPT_DIR`、`HOSTS_FILE`、`DATA_DIR`、`LOG_FILE`、`CSV_FILE`）與告警參數（`ALERT_ENABLED`、`NTFY_*`、`ALERT_ON_CHANGE_ONLY`）皆使用 `${VAR:-default}`，可由環境變數或本地 `.env` 覆寫。
  - **注意**：門檻與巡邏參數（`DISK_THRESHOLD`、`MEM_THRESHOLD`、`LOAD100_THRESHOLD`、`TARGET_PROC`、`SSH_TIMEOUT`）在 `config.env` 仍為直接賦值，如需於本機覆寫可寫進 `.env`。
  - 靜態檢查與追蹤：`monitor.sh` 已標註 `# shellcheck source=...` 註解，可直接用 `shellcheck` 檢查；執行期除錯可用 `bash -x ./monitor.sh`。

---

## 6. 資深工程師必知的設計取捨與潛在坑點（Gotchas）

在修改或擴充本專案前，以下幾點需要特別留意：

1. **函式間透過全域變數傳遞狀態與隱性相依**：
   - `collect_metrics` 與 `evaluate_metrics` 刻意不使用 `$(...)` 回傳值（避免 subshell 遺失全域狀態與退出碼），而是直接修改全域變數 `METRIC_*`、`HOST_STATUS`、`HOST_REASONS`。
   - [lib/record.sh](lib/record.sh) 與 [lib/record.sh](lib/record.sh) 直接呼叫定義在 [lib/evaluate.sh](lib/evaluate.sh) 的 `format_load100`；`lib/*.sh` 皆假設由 `monitor.sh` 依序 `source` 載入，無法獨立執行。
2. **不可輕易更動的 Bash 防禦寫法**：
   - `TOTAL_CNT=$((TOTAL_CNT + 1))`（[monitor.sh](monitor.sh)）不可改成 `((TOTAL_CNT++))`——當初值為 `0` 時後置遞增回傳退出碼 `1`，在 `set -e` 下會直接中斷腳本。
   - `ssh -n`（[lib/collect.sh](lib/collect.sh)）絕對不可移除，否則在 `while read ... < "$HOSTS_FILE"` 迴圈中會吸乾標準輸入，導致第一台之後的主機全被靜默跳過。
3. **循序執行與無鎖定機制的擴展上限**：
   - `monitor.sh` 採單執行緒循序巡邏，沒有並行化也沒有 `flock` 防重入鎖。若主機數量大且多台離線（每台耗時 `SSH_TIMEOUT=5` 秒），單輪巡邏可能超過 5 分鐘 `cron` 週期，造成兩個實例重疊寫入 `data/metrics.csv` 與 `data/monitor.log`。
4. **CSV 無輪替（Rotation）與 Schema 強耦合**：
   - `data/metrics.csv` 與 `data/monitor.log` 皆為無限附加，長期運行後會持續膨脹並拖慢 Grafana 讀取整個本地 CSV 的速度。
   - 若調整 `metrics.csv` 欄位名稱或順序，必須同步更新 [system-monitor.json](docker/grafana/dashboards/system-monitor.json) 內全部 4 個 Panel 的 `schema`。此外 `append_csv` 未做 CSV 跳脫，隱含假設 `host` 名稱不含逗號。
   - Grafana 負載面板直接繪製原始 `load100` 數值（`100 = 1.00`），未再除以 100。
5. **被監控端 OS 相容性假設**：
   - [lib/collect.sh](lib/collect.sh) 假設目標機為具備 GNU `df --output=pcent`、procps `free`（第 2 行 `$3/$2`）、`/proc/loadavg`、`pgrep -x` 且預設 login shell 相容 POSIX 語法的 Linux（不支援 BusyBox/Alpine 精簡版 `df` 或 macOS/BSD，也不支援目標帳號使用非 POSIX shell 如 `fish`）。
6. **`setup.sh` 重複執行寫入 `~/.ssh/config` 的行為**：
   - [setup.sh](setup.sh) 會無條件附加新的 `Host <alias>` 區塊到 `~/.ssh/config` 尾端。因 OpenSSH 採「**先匹配者優先（first-match-wins）**」規則，若重複執行 `setup.sh` 並沿用同名別名（如 `vm1`）但改了新 IP，SSH 仍會連到舊的 IP，需手動清理舊區塊。
7. **Docker 部署細節與權限注意**：
   - [docker-compose.yml](docker-compose.yml) 掛載 `./hosts.txt:/app/hosts.txt:ro`。若宿主機尚未先建立 `hosts.txt` 就執行 `docker compose up`，Docker 會自動在宿主機建出一個名為 `hosts.txt` 的**空目錄**，導致 `monitor.sh` 啟動失敗。
   - `entrypoint.sh` 只在容器啟動時複製一次 `/root/.ssh-host`；若之後修改宿主機 `~/.ssh`（新增主機或更新 `known_hosts`），需重啟 `monitor` 容器才會生效。
   - `monitor` 容器內以 `root` 執行 `cron`，在原生 Linux 宿主機上寫入 `./data/` 的檔案擁有者會是 `root:root`。
   - Grafana 預設開啟免登入匿名檢視（`GF_AUTH_ANONYMOUS_ENABLED=true`）且首次啟動需連網下載 `marcusolsson-csv-datasource` 外掛，若用於正式環境需重新評估安全性與離線打包策略。
