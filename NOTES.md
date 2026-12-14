# 實作筆記與課程原理對照

這份文件整理本專案實作所依據的課程原理與常見陷阱，對應 [readme/introduction.docx](readme/introduction.docx) 的第 8 至 13 週重點與 21 項驗收指標。腳本本身只保留少量外部環境限制註解，完整說明集中在此。

## 第 8 週 純整數比較與指標擷取

Bash 的 `[ "$a" -gt "$b" ]` 只支援整數比較。直接拿小數比較會印出 `integer expression expected`，`if` 會走進 `else`，導致異常主機永遠被判成正常。

- 系統負載乘以 100 轉整數。[lib/collect.sh](lib/collect.sh) 讀取 `/proc/loadavg` 第一欄並以 `awk '{printf "%.0f", $1*100}'` 轉成整數（`1.50` 變成 `150`）。轉換使用 `%.0f` 四捨五入而不是 `%d`，因為二進位浮點誤差會讓 `0.29 * 100` 成為 `28.999...`，`%d` 會無條件捨去成 `28`。
- 磁碟使用率避免欄位錯位。[lib/collect.sh](lib/collect.sh) 使用 `df --output=pcent / | tail -n 1 | tr -dc '0-9'`，不依賴 `awk '{print $5}'`。當掛載的檔案系統名稱過長而換行時，`$5` 會抓錯欄位。
- 記憶體使用率直接以 `free` 第二行計算 `used * 100 / total`，同樣用 `%.0f` 取整數。
- 顯示給人看的負載數值由 [lib/evaluate.sh](lib/evaluate.sh) 的 `format_load100` 還原，只用 Bash 整數除法 `$((val / 100))` 與餘數 `$((val % 100))` 輸出兩位小數。

## 第 9 週 `set -euo pipefail`、退出碼與子行程

[monitor.sh](monitor.sh) 與 [setup.sh](setup.sh) 在第二行啟用 `set -euo pipefail`。指令回傳非零退出碼、讀取未定義變數或管線任一段失敗時，腳本都會立即中止。在這個模式下有四個容易踩到的陷阱：

- 遞增計數器避免 `((TOTAL_CNT++))`。當變數初值為 `0` 時，後置遞增回傳退出碼 `1`，會觸發 `set -e` 讓腳本直接退出。[monitor.sh](monitor.sh) 改用 `TOTAL_CNT=$((TOTAL_CNT + 1))`，算術展開賦值的退出碼固定為 `0`。
- `grep` 查無結果的退出碼是 `1`。[setup.sh](setup.sh) 移除舊排程時寫成 `crontab -l 2>/dev/null | grep -Fv "${SCRIPT_DIR}/monitor.sh" || true`，避免原本沒有排程時誤判失敗。
- 函式傳值不用命令替換 `$(...)`。`$(...)` 會建立子行程，子行程裡賦值的變數無法回到父行程。[lib/collect.sh](lib/collect.sh) 的 `collect_metrics` 與 [lib/evaluate.sh](lib/evaluate.sh) 的 `evaluate_metrics` 直接在當前行程執行，寫入 `METRIC_*`、`HOST_STATUS` 與 `HOST_REASONS`，並保留函式本身的退出碼給 `if` 判斷。
- 預期可能失敗的檢查放進 `if` 條件。`collect_metrics` 與 `pgrep -x` 都寫在 `if` 判斷式裡，連線失敗或程序未執行時不會觸發 `set -e`，腳本會走進 `else` 標記狀態並繼續下一台主機。

## 第 10 週 `cron` 環境、附加日誌與單次 CSV 標題

由 `cron` 啟動的腳本不是終端機的子行程。實測 `cron` 預設只給 `PATH=/usr/bin:/bin`，工作目錄是使用者家目錄，沒有互動終端機，也沒有使用者在 shell 裡 `export` 的變數。

- 腳本自行補齊 `PATH` 並計算絕對路徑。[monitor.sh](monitor.sh) 在開頭設定標準 `PATH`，再用 `SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"` 取得腳本目錄，所有設定檔與資料檔都從 `SCRIPT_DIR` 組合。
- 重導向順序必須把 `2>&1` 放在最後。[setup.sh](setup.sh) 寫入的排程格式如下：

```bash
*/5 * * * * /絕對路徑/monitor.sh >> /絕對路徑/data/cron.log 2>&1
```

如果寫成 `2>&1 >> cron.log`，標準錯誤會導向原本的標準輸出並被 `cron` 丟棄，出錯時 log 裡完全沒有訊息。
- 日誌一律附加寫入。[lib/record.sh](lib/record.sh) 的 `append_log` 與 `append_csv` 皆使用 `>>`，避免覆蓋歷史資料。
- CSV 標題列只寫一次。[lib/record.sh](lib/record.sh) 的 `init_storage` 先檢查 `[ ! -s "$CSV_FILE" ]`，只有檔案不存在或大小為 0 時才寫入標題列。

## 第 12 與 13 週 SSH 自動化、主機清單迴圈與離線處理

多機監控的核心要求是免密碼登入、不卡住、單台離線不影響其餘主機。

- 單次 SSH 取回全部指標。[lib/collect.sh](lib/collect.sh) 的 `collect_remote_metrics` 將四項指標組合成單一遠端指令一次取回，減少連線延遲，也避免四次連線途中斷線造成欄位不完整。組合指令前先用正則 `^[a-zA-Z0-9._-]+$` 檢查 `TARGET_PROC`，阻擋遠端 shell 注入。
- 遠端 SSH 必備三個選項：
	- `-n` 禁止 `ssh` 讀取標準輸入。若省略 `-n`，`ssh` 會吃掉外層 `while read ... < "$HOSTS_FILE"` 剩下的所有主機行，迴圈只跑第一台就結束。
	- `-o BatchMode=yes` 禁止互動詢問密碼或主機金鑰確認。金鑰失效或未信任主機時直接以退出碼 `255` 失敗，避免在 `cron` 背景永遠卡住。
	- `-o ConnectTimeout="$ssh_timeout"` 限制連線等待秒數，確保離線主機不會拖慢後續主機檢查。
- `ConnectTimeout` 只管連線階段。主機登入成功後才卡死時，`ssh` 會一直等待，所以外層再加 `timeout`，上限為 `SSH_TIMEOUT` 的 3 倍。
- 首次連線必須先信任主機金鑰。沒有在 `~/.ssh/known_hosts` 記錄對方指紋時，`BatchMode=yes` 會直接回傳 `Host key verification failed`，把正常主機誤判為 `UNREACHABLE`。[setup.sh](setup.sh) 在 `ssh-copy-id` 之後以 `StrictHostKeyChecking=accept-new` 完成首次連線驗證。
- `ssh-copy-id` 迴圈避免與 `while read` 搶標準輸入。[setup.sh](setup.sh) 先把 `hosts.txt` 讀進陣列 `hosts=()`，再以 `for` 迴圈逐台呼叫 `ssh-copy-id`，避免密碼輸入過程吃掉主機清單。
- 主機清單解析處理三種常見格式問題。[monitor.sh](monitor.sh) 使用 `while IFS= read -r raw_line || [ -n "$raw_line" ]`，確保檔案最後一行缺少換行時仍會被讀取。迴圈內用 `${raw_line%$'\r'}` 剝除 Windows 編輯器產生的 CRLF，再用 `sed` 去除前後空白並跳過空行與 `#` 註解行。
- 離線主機同樣保留完整 CSV 結構。[lib/record.sh](lib/record.sh) 的 `append_csv` 在 `UNREACHABLE` 時輸出 `${ts},${host},UNREACHABLE,,,,`，維持 7 欄格式並將四個數值欄留空。

## 容器環境與私鑰安全邊界

- 私鑰絕不進入專案目錄。[setup.sh](setup.sh) 以 `ssh-keygen -t ed25519 -N ""` 在 `~/.ssh/` 建立無密語金鑰並設目錄權限為 `700`。設定空密語是因為 `cron` 背景執行時無人可輸入密語。
- Windows 與 WSL2 掛載權限問題。將宿主機 `~/.ssh` 直接掛載進容器時，權限常顯示為 `777`，OpenSSH 會直接拒絕使用私鑰。[docker-compose.yml](docker-compose.yml) 將宿主機目錄唯讀掛載至 `/root/.ssh-host`，再由 [docker/entrypoint.sh](docker/entrypoint.sh) 複製到容器內 `/root/.ssh`，重設目錄 `700`、私鑰與設定檔 `600`、公鑰 `644`，並將 `config` 中的宿主機 `IdentityFile` 路徑改寫為 `/root/.ssh/`。

## 驗收清單與實作位置對照

| 編號 | 驗收項目 | 對應實作位置 |
| :--- | :--- | :--- |
| 1-1 | 取得磁碟使用率 | [lib/collect.sh](lib/collect.sh) `collect_local_metrics`、`collect_remote_metrics` |
| 1-2 | 取得記憶體使用率 | [lib/collect.sh](lib/collect.sh) `collect_local_metrics`、`collect_remote_metrics` |
| 1-3 | 取得系統負載 | [lib/collect.sh](lib/collect.sh) 讀取 `/proc/loadavg` |
| 1-4 | 檢查指定程序是否存在 | [lib/collect.sh](lib/collect.sh) `pgrep -x "$target_proc"` |
| 1-5 | 數值為純整數且可比較 | [lib/collect.sh](lib/collect.sh) `is_integer`、[lib/evaluate.sh](lib/evaluate.sh) `-gt` 與 `-ne` |
| 2-1 | 門檻值以變數定義 | [config.env](config.env) `DISK_THRESHOLD`、`MEM_THRESHOLD`、`LOAD100_THRESHOLD` |
| 2-2 | 調低門檻觸發異常 | [lib/evaluate.sh](lib/evaluate.sh) `evaluate_metrics` |
| 2-3 | Log 每行含時間戳記 | [lib/record.sh](lib/record.sh) `append_log` |
| 2-4 | Log 使用附加寫入 | [lib/record.sh](lib/record.sh) `>> "$LOG_FILE"` |
| 2-5 | CSV 歷史數據與單一標題列 | [lib/record.sh](lib/record.sh) `init_storage`、`append_csv` |
| 2-6 | `cron` 絕對路徑與輸出導向 log | [setup.sh](setup.sh) 與 [docker/Dockerfile.monitor](docker/Dockerfile.monitor) |
| 3-1 | SSH 無密碼金鑰登入 | [setup.sh](setup.sh) `ssh-keygen`、`ssh-copy-id` |
| 3-2 | 獨立主機清單檔 | [hosts.txt.example](hosts.txt.example)、[monitor.sh](monitor.sh) 讀取 `HOSTS_FILE` |
| 3-3 | 迴圈逐台收集狀態 | [monitor.sh](monitor.sh) `main` 迴圈呼叫 `check_one_host` |
| 3-4 | 輸出多機彙整總表 | [lib/record.sh](lib/record.sh) `print_table_header`、`print_table_row`、`print_table_footer` |
| 3-5 | 離線主機標示為無法連線 | [monitor.sh](monitor.sh) `check_one_host` `else` 分支 |
| 3-6 | 單台失敗不影響其餘主機 | [lib/collect.sh](lib/collect.sh) `-n`、`BatchMode=yes`、`ConnectTimeout` |
| 4-1 | 程式碼齊全且可於乾淨環境執行 | [README.md](README.md)、[setup.sh](setup.sh)、[hosts.txt.example](hosts.txt.example) |
| 4-2 | 成果說明、架構與環境紀錄 | [README.md](README.md)、[ARCHITECTURE.md](ARCHITECTURE.md)、[NOTES.md](NOTES.md) |
| 4-3 | 實際執行紀錄 log 與 CSV | 執行 `./monitor.sh` 後產生於 `data/monitor.log` 與 `data/metrics.csv` |
| 4-4 | `crontab -l` 輸出 | 執行 [setup.sh](setup.sh) 後以 `crontab -l` 取得 |
