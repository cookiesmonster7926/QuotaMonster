# 安全性與隱私

你要裝的是一個**沒有沙盒、沒有經過 Apple 公證**的選單列 app，而且它會去讀
`~/.claude/` 底下的東西。下面把「它讀什麼、寫什麼、送不送東西出去」逐條寫出來，
每一條都給你可以自己跑一次的查證方式。

這份文件沿用整個 repo 的用詞規矩（`docs/quotamonster.md` 規矩 5）：

| 標記 | 意思 |
|---|---|
| 〔讀碼〕 | 對照原始碼、或對整個 repo grep 得到的 |
| 〔實測〕 | 在一台機器上真的跑過、看到輸出 |
| 〔推論〕 | 沒有量過，是推出來的 |

本文標〔實測〕的環境：macOS 27.0（build 26A428）、arm64、2026-09-21。
**其他版本／其他機器上會不會一樣，我沒有量過** —— 所以那些地方請當成〔推論〕讀。

---

## 一分鐘版本

- **app 自己的程式碼送出去的東西：一個 HTTP GET，而且關得掉。**
  它執行的外部程式另外會連網，列在下面第二點。
  ⚠️ **這一條在 0.4.0 變了**（0.3.0 以前是「沒有網路連線」）。
  現在 app 每隔幾小時會去問一次 GitHub 有沒有新版：

  ```
  GET https://api.github.com/repos/cookiesmonster7926/QuotaMonster/releases/latest
  ```

  **送出去的內容就是這個請求本身** —— 沒有任何識別碼、沒有版本號、沒有查詢參數、
  沒有 cookie、沒有 User-Agent 以外的東西。GitHub 看得到的是你的 IP 與時間
  （任何一次瀏覽 github.com 也一樣）。回應只被讀四個欄位：
  `tag_name` / `html_url` / `draft` / `prerelease`。
  **仍然沒有**遙測、沒有崩潰回報、沒有自動下載或自動安裝，
  也沒有任何地方會去讀你的 API key。
  **關掉的方法**：偏好設定 → 更多設定 →「每隔幾小時看看有沒有新版」→ 關。
  〔讀碼〕全 repo 只有 `Sources/QuotaMonsterApp/App/ReleaseChecker.swift` 一個檔案
  碰得到網路 API，而它只在那個偏好是開的時候才會被呼叫。
- **執行的外部程式：最多四個。** 通知用 `/usr/bin/osascript`。
  另外三個都有開關，沒裝那個工具就一次都不執行：
  - **claude**（Claude Code 本身）：**預設會執行**，app 開著時每個帳號每 5 分鐘一次
    `claude -p /usage`，拿那個帳號的額度報表。**`claude` 會連到 Anthropic。** 不花 token。
    偏好設定 → 更多設定 →「每個帳號的額度報表」→ 關，就一次都不執行。
  - **rex**（Rex 終端機的命令列工具）：**裝了 Rex 的話預設會執行**，app 開著時約每 3 秒一次，
    用唯讀腳本問本機的 Rex 每個 pane 裡的 Claude 在做什麼，不連網；每分鐘另外讀一次本機的主機清單。
    **只有你在偏好設定裡勾了別台電腦時**，它才經 https 連到那台，讀 session 的分頁標題與狀態。
    **只有你按「跳過去」時**，它另外切本機 Rex 的分頁 —— 這一個指令會改 Rex 的畫面，不是唯讀。
    偏好設定 → 更多設定 →「讀取 Rex 的 session 狀態」→ 關，以上全部都不執行。
  - **herdr**：**只有你打開「顯示 herdr 連著的遠端機器」（預設關）時**，
    它執行 [herdr](https://herdr.dev) 問它連著的其他機器上有哪些 Claude session：
    每台機器每 10 秒左右一次（連不上時拉長到最多 60 秒），另外每分鐘讀一次機器清單。
    是 herdr 用你自己設好的 SSH 去問。

  三者的細節在第 4 節。
- **要完全不連網**：更新檢查、額度報表、herdr 都關掉，而且不勾任何別台電腦。
- **讀：** `~/.claude.json` 與 `~/.claude-*/.claude.json`（找帳號）、`~/.claude/sessions/`、
  `~/.claude/projects/` 底下**所有**的 `.jsonl`（算用量，只留數字那些欄位，不只活著的 session；
  面板另外讀活著的 session 的 transcript，細節在第 1 節）、工作目錄往上的 `.git`（分專案用）、
  工單看板 mod 的共用檔、本機 `claude` 行程的環境變數（只取 `CLAUDE_CONFIG_DIR`），
  加上它自己的 Application Support 目錄。
- **寫：** app 自己只寫 `~/Library/Application Support/QuotaMonster/` 底下（更新檢查的那個請求，
  macOS 另外會替它留網路快取，見第 2 節）。裡面的用量帳本**含專案的完整路徑**、派工紀錄
  **含工單描述**。它執行的 `claude`
  會照 Claude Code 自己的習慣更新自己的檔案（見第 4 節）。
- **動到 `~/.claude/settings.json` 的只有** statusline tee 的安裝腳本，它只改
  `statusLine.command` 一個字串，動手前留時間戳備份，
  而且要你自己加 `--apply` 才會執行 → 第 5 節。
- 它**過不了 Gatekeeper** → 第 7 節。

---

## 1. 它讀哪些東西

| 路徑 | 讀出來做什麼 | 讀法 |
|---|---|---|
| `~/.claude.json` | `cachedUsageUtilization`：5 小時／7 天額度百分比、重置時間、分模型窗口；`oauthAccount` 的 `accountUuid` 與 `planDisplayName`（分辨帳號） | 整份讀進來解析，只取這幾格。app 從不寫 |
| `~/.claude-*/.claude.json`（用 `CLAUDE_CONFIG_DIR` 分開的其他帳號） | 只有 `oauthAccount` 的 `accountUuid` 與 `planDisplayName`。**不讀 email、姓名、組織名** | 每分鐘列一次家目錄的名字找這些資料夾，整份讀進來解析，只取這兩格。app 從不寫 |
| 本機 `claude` 行程的啟動參數與環境（`sysctl KERN_PROCARGS2`） | 只取 `CLAUDE_CONFIG_DIR` 的值，決定 session 算在哪個帳號。只對 session 註冊表裡、不是桌面 App 的行程讀 | 核心回的是**整塊啟動參數與環境變數，裡面可能有金鑰**；程式只把 `CLAUDE_CONFIG_DIR` 的值轉成字串，其餘解析完就丟，不存、不記錄 |
| `~/.claude/sessions/<pid>.json` | session 註冊表：pid、sessionId、`cwd`、啟動時間、狀態，以及（有的話）session 名稱與 Claude Code 版本 | 只讀 |
| `~/.claude/projects/<slug>/<sessionId>.jsonl` | transcript。subagent 的下場、這一輪講完了沒有、回覆第一行的標記、它在等你批准什麼、自動標題 | 只讀。活著的 session 那一份**整份讀一次**，之後約每 3 秒讀新增的部分；另有幾個時刻只讀檔尾。見下一小節 |
| `~/.claude/projects/<slug>/<sessionId>/` 底下的 `agent-*.meta.json`、`workflows/*.json`、`journal.jsonl` | subagent 樹（含每個 agent 的任務描述）與 workflow 狀態 | 只讀。畫這棵樹時 `agent-*.jsonl` 只看修改時間，不開檔（算用量時會開，下一列） |
| `~/.claude/projects/` 底下**所有**的 `.jsonl`（含路徑裡有 `subagents` 的） | 算用量。只看 `type` 是 `assistant`、有 `message.usage` 的行，取：`timestamp`、`cwd`、`message.model`、`message.id`、`requestId`、四種 token 數，再加「是不是 subagent」（看路徑） | 只讀。提到 `usage` 的行整行解析成 JSON（那一行含對話內容），只取左邊這些，其餘不取、不存。第一次整份讀，之後只讀新增的部分。見下一小節第 3 點 |
| 用量紀錄裡出現過的工作目錄往上的 `.git` | 把同一個 repo 的子資料夾與工作樹算成一個專案 | 只看有沒有 `.git`，往上到家目錄或根目錄就停；`.git` 是檔案時讀它的第一行，再讀它指向的資料夾裡的 `commondir`。不執行 `git`。「專案怎麼歸類」選「依資料夾」時也照讀 |
| `~/Library/Application Support/ticket-board/sessions/<session id>.json` | 工單看板（ticket-board，一個 Claude Code mod）寫的共用檔：專案名、分支名、兩個上限，每張工單的描述、類型、模型、狀態、呼叫數、token、有沒有寫檔、開始與結束時間 | 只讀，app 不寫也不刪這個資料夾。app 開著時約每 60 秒一次，工單分頁看得到時約每 5 秒。沒裝那個 mod 就沒有東西可讀 |
| `~/Library/Application Support/QuotaMonster/**` | 它自己的快取、偏好、額度歷史 | 讀寫，見第 2 節 |
| `~/Library/Sounds`、`/System/Library/Sounds` | **只列檔名**，給偏好設定的音效下拉選單用 | 只列目錄，不開檔 |
| 行程表（`kill(pid, 0)`、`sysctl KERN_PROC`、`proc_pidpath`） | 註冊表裡那個 pid 還活著嗎；擁有這個 session 的終端機是哪個 app；父行程鏈上的執行檔路徑（分辨 session 是從 Rex、herdr、桌面 App 還是終端機開的） | 不送訊號 |
| `claude -p /usage` 的輸出（**額度報表偏好沒關掉時**） | 每一列量表的種類、百分比、重置時間、模型名稱 | 執行 `claude`、讀它印出來的 JSON。解析後的結果只留在記憶體裡；原文在執行期間會短暫寫進暫存檔（第 2 節） |
| 本機 rex 的輸出（**裝了 Rex 且偏好沒關掉時**） | 每個 pane 的 session／window／block／host id，以及 Claude Code 回報給終端機的紀錄：**狀態**、種類、紀錄 id、程式名、更新時間、回報它的 pid。**分頁標題與訊息內容在腳本裡就丟掉**，不會輸出。另外 `rex hosts` 的主機清單：名稱、id、位址 | 執行 `rex`、讀它印出來的 JSON。解析後的結果只留在記憶體裡；原文在執行期間會短暫寫進暫存檔再讀回來（第 2 節） |
| 勾選的別台電腦上的 rex 輸出（**只有你勾了才讀**） | 上面那些 id 與狀態，**再加 Claude session 的分頁標題**（沒有 claude-code 紀錄的終端機，標題不讀；訊息內容與目錄不讀） | 經 https 連過去（第 4 節）。標題只留在記憶體裡、畫在面板上，不寫進紀錄或通知；原文在執行期間會短暫寫進暫存檔（第 2 節） |
| herdr 的輸出（**只在偏好打開時**） | `herdr machine list --json`：你在 herdr 裡設好的機器（id、名字、有沒有啟用）。`herdr --machine <id> agent list`：那台機器上每個 Claude session 的**狀態**（執行／等你／完成／閒置）、**目前目錄的最後一段**、**分頁標題** —— 其餘欄位（包括 herdr 裡其他程式寫的東西）不讀 | 執行 herdr、讀它印出來的 JSON。**解析後的結果**只留在記憶體裡、畫在面板上，不另外保存；herdr 印出來的**原文**在執行期間會短暫寫進暫存檔再讀回來（第 2 節） |
| `CGSessionCopyCurrentDictionary`、IOKit HID 閒置時間 | 螢幕鎖了沒、螢幕睡了沒、你離開鍵盤多久 —— 決定要不要開浮窗／要不要出聲 | 這三個訊號都**不需要任何授權**，也拿不到你按了什麼 |

**沒有讀的東西**（明確講出來，因為這些是你會擔心的）〔讀碼〕：

- **不讀 `~/.claude/settings.json`。** app 從來不開這個檔；只有 tee 的安裝腳本會，
  而那是你自己跑的（第 5 節）。
- 不讀鑰匙圈、不讀剪貼簿、不讀其他 app 的視窗內容。
- 不裝任何 Claude Code hook（`docs/quotamonster.md` 寫下來的拒絕第 8 條）。
- 不解析你的 API key／OAuth token，也不讀帳號的 email；那些對它沒有用途。
  分辨帳號只用上表那兩格與 `CLAUDE_CONFIG_DIR`。

### 關於 transcript：它到底看了你多少內容

transcript 裡是你的整段對話，所以講細一點〔讀碼〕。

**讀多少、多久讀一次**

1. 面板與通知只讀**還活著的 session** 的 transcript（算用量另外讀全部，第 3 點）。
   app 啟動後第一次更新（或新 session 出現時）
   把那一份**從頭整份讀一次**，之後每次更新（約每 3 秒）只讀新增的部分。檔案被換掉、
   變短或開頭變了，就再從頭讀一次。
2. 另外有幾個時刻只讀檔尾（64KB）：要開等待浮窗時；transcript 安靜 90 秒、判斷這一輪
   講完沒有時（64KB 裡一則 assistant 都沒有才擴到 256KB）；session 沒有自己取名字時，
   讀 Claude Code 寫下的自動標題（每個 session 最多每 60 秒一次）。
3. **算用量讀全部**：`~/.claude/projects/` 底下每一個 `.jsonl`，不管 session 還活不活著，沒有開關。
   app 啟動就做；之後用量頁或面板的用量段有人在看時約每 60 秒一輪，沒人看時約每 15 分鐘一輪。
   檔案大小與 inode 沒變的不開。只取第 1 節那一列寫的欄位。只看 `~/.claude/projects/`，
   別的設定資料夾自己獨立的 `projects` 不算。

**面板這邊從裡面留下什麼**（每一行解析完，只留下面這些；session 結束就放掉。算用量留什麼、
存在哪，見第 2 節的 `token-ledger/`）

- 出現過的工具呼叫 id，以及每個 subagent 的下場（完成／失敗／被停掉）與時間。
- 回合資訊：最後一則真人訊息的**時間**、判斷回合用的訊息 id。
- 最後一則回覆文字的第一行，**只有在它以「需要你決定」「需要你看」「不需要你」開頭時**，
  留下冒號後面那段字，以及那一輪停了沒有。
- 接著讀下去要用的：檔案開頭 256 byte（發現整份被重寫），以及還沒換行的半行。
- 在等你的時候：工具名稱、Claude 問你的那一題，或工具輸入裡的一行說明與指令／路徑
  （分別截斷到 120 與 200 字）。
- 自動標題。

**這些字會出現在哪裡**

- 回覆第一行的「需要你決定／需要你看」那段字：只畫在面板上。不寫進任何檔案、
  不放進通知、不傳出去。
- 等待的說明：畫在你自己螢幕上的浮窗；**只在你看不到浮窗時**，那一行標題會成為本機通知
  的內文（交給系統的通知中心，之後的保存由系統決定）。
- 自動標題與 agent 的任務描述：畫在面板上。
- app 自己**不把對話的訊息內容寫進任何檔案，也不送出這台機器**。但有兩種從對話來的短字串
  會寫進它自己的資料夾（第 2 節）：釘選的 session 的標題（`pins.json`，可能是自動標題），
  與工單描述（`board-history/`；那是派工時寫的一句話，沒有取名的 workflow agent 是它 prompt 的開頭
  〔文件說，看板 mod 的說明〕）。

你自己在終端機跑的診斷指令用同一套讀法。`--dump` 不印回覆的文字（只印分類），但會印
session 名稱與自動標題；`--render-panel` 產生的圖就是面板的樣子，面板上看得到的字圖裡
也有；`--measure-ranfor` 會把 `~/.claude/projects/` 底下**所有** transcript 整份讀一次，
只印統計數字。`--dump-tokens` 也讀全部，只印每天的 token 數與計數（`--projects-summary` 改印
專案歸類的比例），不印名字與路徑；沒給 `--store` 時帳本寫在暫存資料夾、結束就刪。
`--render-window` 走跟 app 一樣的讀法畫主視窗，**圖裡有你的專案名與工單描述**；帳本（沒給
`--store` 時）與看板檔的複本放暫存資料夾，結束就刪。`--render-usage`、`--render-panel-usage`、
`--render-tickets` 只用合成資料。

---

## 2. 它寫哪些東西

app 的程式碼自己指定路徑寫的檔全部在 `~/Library/Application Support/QuotaMonster/` 底下，
它一個 byte 都不寫到 `~/.claude/`〔讀碼〕。它執行的 `claude` 是另一個程式，寫什麼由 Claude Code
決定（第 4 節）。另外，更新檢查用的是系統的網路 API，macOS 會替它寫
`~/Library/Caches/com.cookiesmonster.QuotaMonster/` 與
`~/Library/HTTPStorages/com.cookiesmonster.QuotaMonster/`〔實測：資料夾在，內容沒有打開看；
是那個 API 寫的屬〔推論〕〕。

| 檔案 | 內容 | 誰寫的 |
|---|---|---|
| `statusline/<session_id>.json` | Claude Code 餵給狀態列的那份 payload **原文**，一個 byte 不改 | statusline tee 這支 shell script（第 5 節） |
| `preferences.json` | 你在偏好設定裡選的東西（音效名稱、門檻、開關），包括**帳號暱稱**（依設定資料夾名記）與**勾過或取消過的電腦**（那台在 Rex 或 herdr 裡的 id，加上勾的當下它叫什麼） | app |
| `preferences.json.bad` | 只有 `preferences.json` 整份不是 JSON 物件（例如手改壞了）、而 app 又要寫偏好時才出現：原檔改名留一份，下一次再發生就蓋掉。內容就是那份原檔 | app |
| `token-ledger/ledger.tsv` | 用量帳本，一則訊息一筆：訊息與請求的編號、時間、**工作目錄的完整路徑**、模型、是不是 subagent、四種 token 數、一格留給帳號（目前空著）。**沒有對話內容**。對話紀錄被刪掉之後，這裡的歷史還在，不會過期 | app |
| `token-ledger/progress.json` | 每個紀錄檔讀到哪裡：**檔案路徑**、位移、大小、inode、開頭 256 byte 的雜湊（不是原文） | app |
| `token-ledger/projects.json` | 工作目錄對到哪個 repo（兩邊都是完整路徑），只記 `.git` 確認過的；工作樹刪掉後靠它歸類。記了不刪 | app |
| `token-ledger/` 其他 | `lock`（空檔）。讀不懂或版本較新的上面三個檔會改名成 `*.corrupt*`／`*.newer*` 留著。寫入中短暫多一個 `.tmp`。資料夾 0700、檔案 0600〔讀碼〕 | app |
| `board-history/<session id>.json` | 派工紀錄：看板共用檔的內容（第 1 節那一列）併起來存一份，因為看板會清掉舊檔。依內容最後變動的時間保留 180 天，app 開著時一天清一次。讀不懂的舊紀錄改名成 `.broken` 留著，不會自動刪。資料夾 0700、檔案 0600〔讀碼〕 | app |
| `pins.json` | 釘選與「先放著」：session id、行程的 pid 與啟動時間、設定資料夾、**session 的標題**（名稱或自動標題）、工作目錄名；先放著的（最多 100 筆）記 session id、回覆的種類、第一行那段字的雜湊與訊息編號（或完成時間），不記內容。0600。解不開時，下一次要寫才改名成 `pins.json.bad`（已經有一份就再加一段編號），不會自動刪。寫入中短暫多一個 `.tmp-*`〔讀碼〕 | app |
| `notify-state.json` | 只有 `mutedUntil`（靜音到什麼時候） | app |
| `update-state.json` | 更新檢查**成功**後寫，只有一個時間（上次問到是什麼時候） | app |
| `usage-history.jsonl` | 額度時間序列，一行就是 `{時間, 5h%, 7d%}`，**沒有任何文字內容**。清舊資料時短暫多一個 `.qm-tmp` 暫存檔 | app |
| `watch-log.jsonl` | **只有時間戳與一個 `hb`／`boot` 標記**，沒有任何額度數字、路徑或內容。用途是分辨「那天你沒用」與「那天 app 沒開」——每日長條圖靠它才不會把後者畫成前者。300 秒一行，保留 30 天。清舊資料時短暫多一個 `.tmp` 暫存檔 | app |
| `trace-usage.log` | 選用的量測記錄。**預設完全不寫** —— 只有你自己 `touch trace-usage.on` 才會開始記 | statusline tee |
| `herdr/<隨機>/out`、`err` | 執行 herdr 時它印出來的**原文**（第 1 節那兩份清單的完整輸出，包括 app 不讀的欄位，例如 herdr 記的 SSH 目標）。資料夾 0700、檔案 0600。正常情況**每次執行完整個資料夾立刻刪掉**；app 在 herdr 跑到一半時被結束或當掉的話會留下，**下次打開這個功能時清掉**（超過 1 分鐘的）。只在「遠端機器」那一格打開時才有。用檔案而不是 pipe，是因為 herdr 背後常駐的 ssh 可能拿著 pipe 不放，app 會等它 | app |
| `rex/<隨機>/out` | 執行 `rex` 時它印出來的原文：本機掃描是 id、狀態、pid（沒有標題與訊息）；主機清單是名稱與位址；**勾了別台電腦時，那台的掃描結果含 session 的分頁標題**。資料夾 0700、檔案 0600。正常情況**每次執行完整個資料夾立刻刪掉**；app 在 rex 跑到一半時被結束或當掉的話會留下，**下次啟動這個掃描時清掉**（超過 1 分鐘的）。`rex` 的 stderr 直接丟掉（只有 `--probe-rex` 會暫存到同一個資料夾的 `err`，只印長度、跟著一起刪） | app |
| `usage-report/<隨機>/out` | 執行 `claude -p /usage` 時它印出來的整份 stdout（包括 app 不讀的行）。資料夾 0700、檔案 0600。執行完整個資料夾立刻刪掉；中途當掉留下的，下次啟動時清掉（超過 1 分鐘的）。stderr 直接丟掉 | app |
| `usage-report-cwd/` | 執行 `claude` 時的工作目錄。app 不往裡面寫東西，固定用同一個，不刪 | app |

⚠️ **`statusline/<session_id>.json` 是這些檔案裡最敏感的一個**，因為它是 payload 原文。
〔實測 2026-09-21〕這台機器上那份 payload 的欄位包含：`session_id`、`transcript_path`、
`cwd`、`session_name`、`model`、`workspace.project_dir`、`cost.*`、`context_window.*`、
`rate_limits.*` —— 也就是**你的專案路徑會在裡面**，但**對話內容不在裡面**。
〔實測 2026-09-21〕那個檔案的權限是 `-rw-------`（0600）—— wrapper 在 `mkdir`
之前設 `umask 077`。⚠️ 但同一次實測裡，**`statusline/` 這個目錄本身是 0755**，
所以同機器的其他使用者列得出檔名（＝session id），讀不到內容。
〔推論，沒有查證〕那多半是因為這個目錄建立於「umask 設在 mkdir 之後」那個
bug 修好之前，早一步用寬權限建出來了；新建的目錄應該是 0700，我沒有在乾淨的
機器上驗過。要自己收緊：`chmod 700 ~/Library/Application\ Support/QuotaMonster/statusline`。

不喜歡這件事的話：不要裝 tee。額度數字改由額度報表提供（預設開，5 分鐘一次）；
少掉的是每次回應就更新，以及 session 列上的 context 壓力。

### 診斷指令會寫檔嗎

會，但只寫到**你自己在命令列上指定的那個路徑**：`--render` / `--render-icon` /
`--render-panel`（完整版面另外在旁邊寫一張 `panel-rows.png`）/ `--render-alert` /
`--render-prefs` / `--render-settings` / `--render-usage` / `--render-panel-usage` / `--render-tickets` /
`--render-window` 會把 PNG 寫到你給的目錄或檔名；`--dump-tokens --store <資料夾>` 把帳本寫在那裡
（`.claude` 底下的位置會拒絕）〔讀碼〕。
`--render-panel` / `--render-prefs` / `--render-settings` 加上 `--demo-accounts`／`--demo-machines`
時，另外在系統暫存資料夾建一個
`qm-demo-accounts-<隨機>/` 放合成資料，指令結束時刪掉（中途被強制結束的會留下）。
例外是會真的執行外部程式的那幾支，暫存檔與 app 本身同一個位置、執行完就刪：
`--probe-remote` 執行一次 herdr（`herdr/<隨機>/`）；`--probe-rex` 執行一次 `rex`
（`rex/<隨機>/`，它是你主動下的指令，不受偏好設定影響）；`--dump` 在
「讀取 Rex 的 session 狀態」沒關掉時執行兩次本機的 `rex`（掃描與主機清單），不連任何別台電腦；
`--render-panel --with-usage-report` 在額度報表沒關掉時替每個帳號執行一次 `claude`
（`usage-report/<隨機>/`，**會連網**）。

⚠️ 誠實補一條：`Sources/QuotaMonsterApp/main.swift` 裡還留著一段 Stage 0 探針的
程式碼，它會寫 `~/Library/Logs/QMProbe-*.log`。〔讀碼：對 `Sources/` grep `Probe()`
沒有任何命中〕現行的啟動路徑不會走到它，所以那個檔案不會被建出來 ——
但程式碼還在檔案裡，你 grep 的時候會看到它，所以先說。

---

## 3. 它刪哪些東西

會刪掉**資料**的有兩個地方，都只刪 app 自己資料夾裡的東西：派工紀錄超過 180 天的
`board-history/<session id>.json`（`BoardHistory`，讀不懂的不刪），與 `StatusLineCachePruner`。
其餘刪的是它自己寫到一半的暫存檔。用量帳本不會自己刪。

`StatusLineCachePruner`〔讀碼〕：

- 只在**它自己的** `~/Library/Application Support/QuotaMonster/statusline/` 裡動手，
  永遠不會走進 `~/.claude/`。
- 只認兩種檔名：`.tmp.*`（寫了一半的孤兒，300 秒寬限）與非 dotfile 的 `*.json`。
- **只刪一般檔案** —— 一個叫 `adir.json` 的**目錄**不會被碰（`removeItem` 是遞迴的）。
- 每分鐘至多跑一次。

`--uninstall` **不會**清這個目錄，因為刪使用者的東西要你自己決定；要清就自己 `rm -rf` 它。

App 層另外只刪自己的暫存資料夾（第 2 節的 `herdr/`、`rex/`、`usage-report/` 底下那些）。

**要自己清掉用量與派工紀錄**：先結束 app，再刪 `~/Library/Application Support/QuotaMonster/` 底下的
`token-ledger/` 與 `board-history/`（釘選是 `pins.json`）。下次打開 app 會從還在的對話紀錄與看板檔
重建前兩個；已經被清掉的紀錄回不來。看板 mod 自己的 `ticket-board/` 資料夾不歸這個 app 管。

---

## 4. 它送出哪些東西

**app 自己的程式碼只發一個 HTTP GET，關得掉。** 它執行的 `claude`（預設開）、
勾了別台電腦時的 `rex`、打開之後的 herdr 會另外連網，下面分節寫。
app 自己的網路程式碼的查證方式（你自己跑一次）：

```bash
git grep -nE 'URLSession|URLRequest|NSURLConnection|import Network|NWConnection|socket\(' -- Sources scripts
```

⚠️ **應該只命中 `Sources/QuotaMonsterApp/App/ReleaseChecker.swift`。**
（0.3.0 以前這裡是 0 筆命中。這一條在 0.4.0 變了 —— 見「一分鐘版本」。）
命中任何**第二個**檔案都是一個回報給我們的理由。

那個請求是 `GET https://api.github.com/repos/cookiesmonster7926/QuotaMonster/releases/latest`，
每隔至少 6 小時一次，只在偏好設定裡那一格是開的時候才發。
它不下載也不安裝任何東西 —— 有新版的時候面板上多一行字，點了會用瀏覽器打開
release 頁面，之後就跟今天一樣由你自己決定要不要裝。

其餘離開 app 行程的資料是**本機通知**：`/usr/bin/osascript` 的
`display notification`，三個欄位（內文、標題、副標題），送進你自己機器的通知中心。
兩件相關的事：

- 通知的署名會顯示成**「指令碼編輯器」**，不是 QuotaMonster —— 那個身分是
  StandardAdditions 指派給所有 `osascript` 腳本的，這個版本改不掉。
  所以你在通知中心看到「指令碼編輯器」的橫幅時，那就是它。
- 標題**永遠是常數字串** `QuotaMonster`，而且交給 `osascript` 的參數陣列裡，
  使用者可控的字串前面一定有 `--`。這不是風格問題：少了它就是可以被
  transcript 裡的一段文字觸發的 RCE（一個被 prompt injection 的 agent、
  或一個惡意 MCP server 的工具描述，都寫得進 transcript）。
  〔讀碼 2026-09-21〕`Tests/QuotaMonsterCoreTests/OSAScriptCommandTests.swift`
  會**真的餵那個 payload 跑一次 `osascript`**，然後斷言 sentinel 檔案沒有被建出來；
  旁邊還有一則控制組（同一個 payload 拿掉 `--` 就真的會執行），
  用來證明前一則有牙齒 —— 只試引號逸出的測試在有漏洞的版本上也會過。
  ⚠️ `docs/quotamonster.md` 第三節第 17 條說「這樣的測試不存在」。
  那是 2026-09-19 的快照，那一則測試在同一天稍後補上了（commit `b7d2790`）。

通知裡會出現的帳號資訊：有兩個以上帳號時，額度門檻通知帶帳號的顯示名稱（暱稱、方案名稱或資料夾名）。

### 額度報表（`claude -p /usage`）—— 預設開，可以關

- **什麼時候、多久一次：** 只有真的在跑的 app。每個帳號每 5 分鐘一次，同時最多一個；
  第一次失敗 1 分鐘後重試，接著失敗就改成 5、10、20 分鐘，最長 30 分鐘；超過 30 秒收掉（只送 SIGTERM）。
- **執行哪個檔案**（不靠 PATH，取第一個可執行的）：`~/.local/bin/claude`、`~/.claude/local/claude`、
  `/opt/homebrew/bin/claude`、`/usr/local/bin/claude`。
- **帶什麼參數**（〔讀碼〕`UsageReportCommand.arguments`，沒有任何外部輸入拼進去）：
  `-p /usage --output-format stream-json --verbose --no-session-persistence --setting-sources "" --strict-mcp-config`
- **環境與工作目錄：** 從 app 的環境拿掉 `CLAUDE*`、`ANTHROPIC*`、`REX_*`；非預設帳號再設
  `CLAUDE_CONFIG_DIR`。工作目錄固定是 app 自己的 `usage-report-cwd/`。
- **`PATH`：** 在原本的前面補上 `claude` 所在的資料夾與它符號連結指過去的資料夾（原本沒有 `PATH`
  時接 `/usr/bin:/bin`），因為用 npm 裝的 `claude` 要靠 `PATH` 找 `node`。也就是說，那兩個資料夾裡的
  程式在這個子行程裡優先於系統的。
- **它不會出現在 session 清單裡：** 執行的那幾秒 `claude` 會在 `~/.claude/sessions/` 登記自己
  〔實測，Claude Code 2.1.358〕；app 用工作目錄認出來、略過。你自己跑的 `claude -p` 照樣列出。
- **網路：** 連到 Anthropic 的是 `claude`，用它自己存的登入。app 不讀、不碰那組憑證。
- **花費與寫入：** 〔實測，Claude Code 2.1.358〕token 與費用都是 0，跑完 `~/.claude/projects` 與
  `sessions` 的項目數不變。那個帳號的 `.claude.json` 裡的 `cachedUsageUtilization` 會跟著更新
  〔推論，時間吻合〕—— 寫入的是 Claude Code，不是這個 app。它還寫了什麼，沒有逐一查過。
- **關掉：** 偏好設定 → 更多設定 →「每個帳號的額度報表」→ 關。正在跑的那一次會被收掉，之後一次都不執行。
  關掉之後 app 仍然會找帳號、讀 `CLAUDE_CONFIG_DIR`（分 session 用）。

### 別台電腦（`rex -S`）—— 只有你勾了才連

偏好設定 →「顯示哪幾台電腦」。預設只有這台 Mac。

- **只連勾過的。** 清單裡可能有別人的共用機器；沒勾的一次 `rex -S` 都不執行。
  勾選認的是主機在 `rex hosts` 裡的 id，不是名字（名字會改、會重複）；記下的名字只用來顯示。
  同一個 id 的位址換了，之前讀到的丟掉，在途那一次的結果不收。
- **只用 `https://` 位址**，不用主機標籤、不用 `ssh://`：經 ssh 連線時，對方沒有 Rex server 的話
  Rex 會在對方機器上啟動一個〔文件說 `rex skill show`〕。〔實測 Rex 1.0.1〕給 https 位址而連不上時，
  Rex 不會自己改走 ssh。位址進參數前要過檢查（`https://`、有主機名、沒有帳密、只有可見的 ASCII）。
- **帶什麼參數：** `--autostart=false --timeout 8s -S <位址> do -e <腳本> --json`，整個行程最多 15 秒。
  每台約每 10 秒一次，連不上時拉長到最多 60 秒。
- **只呼叫五個讀取類 API：** 下一節那四個，加上 `com.superlogical.terminal.title`。
- **帶回什麼：** id、狀態、pid，以及 Claude session 的分頁標題。標題剝掉控制字元、截到 200 字，
  只畫在面板上，不寫進紀錄、不放進通知。遠端的 session 不跳通知。
- **暫存檔：** 原文（含標題）短暫寫在 `rex/<隨機>/out`（第 2 節）。
- **關掉：** 取消勾選（正在跑的那一次會被收掉），或把「讀取 Rex 的 session 狀態」關掉。

### 遠端機器（herdr）—— 預設關

偏好設定 → 更多設定裡「顯示 herdr 連著的遠端機器」打開之後，app 會執行 herdr
（找 `~/.local/bin/herdr`、`/opt/homebrew/bin/herdr`、`/usr/local/bin/herdr`，不靠 PATH）：

- **app 自己沒有新增任何網路程式碼** —— 上面那個 grep 照樣只命中 `ReleaseChecker.swift`。
  連到其他機器的是 herdr，用的是**你自己在 herdr 裡設好的 SSH 連線**；app 不碰 SSH、不碰金鑰、
  不傳任何東西給 herdr，只有兩句固定的指令（`machine list --json`、`--machine <id> agent list`）。
- 但這件事的**性質**是「你那台機器上有哪些 session、各自在做什麼」被讀回這台 Mac、畫在面板上，
  所以它跟更新檢查一樣：**預設關，關掉之後一次 herdr 都不執行**。
- 交給 herdr 的唯一變數是機器 id（herdr 自己給的），進 argv 之前過白名單：
  英數開頭（不會被當成旗標）、只有英數與 `_ . -`、最長 64。參數陣列不經 shell。
- 讀回來的標題與目錄名是**別台機器**給的字串，畫之前剝掉控制字元（終端機跳脫序列、換行）、截到 200 字。
- 在「顯示哪幾台電腦」取消勾選的 herdr 機器（認 herdr 給的機器 id，改名不影響），
  不再讀它的 session（機器清單照讀）。
  因為這一格開著而看得到的機器，app 不會自己改用 `rex -S` 去連，要你明確勾過。

### 本機的 Rex —— 預設開，可以關

裝了 Rex（終端機）的話，app 開著時會定時問本機的 Rex：哪個 pane 裡的
Claude 在工作、做完了、在等你。沒裝 Rex 就一次都不執行。

- **什麼時候、多久一次：** 只有真的在跑的 app（不是診斷指令的離屏渲染），約每 3 秒一次；
  上一次還沒回來就跳過；一次最多 5 秒就收掉；找不到 `rex` 時停用，每 60 秒再找一次。
- **執行哪個檔案**（不靠 PATH，取第一個存在的）：
  `~/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex`、
  `/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex`。
- **帶什麼參數：** `--autostart=false --timeout 3s do -e <腳本> --json`；另外約每 60 秒一次
  `--autostart=false hosts --json` 讀主機清單（本機指令，不連任何機器〔實測〕，沒勾別台電腦也會讀）。
  `--autostart=false` 表示沒有 Rex server 時**不會**替你啟動一個。腳本是
  `Sources/QuotaMonsterCore/Rex/RexCommand.swift` 裡的常數字串，沒有任何外部輸入拼進去；
  參數陣列不經 shell，環境變數 `REX_*` 先拿掉。
- **定時掃描只呼叫四個讀取類 API：** `server.status`、`session.attach_all`、`session.list_blocks`、
  `com.superlogical.terminal.program_status`。〔讀碼〕`RexCommandTests` 守著這份清單。
  用 `attach_all` 而不是 `attach`：它不加入任何 session、不出現在 client 清單
  〔文件說；另外實測 Rex 1.0.1 呼叫前後 client 數不變〕。
- **網路：** app 自己沒有新增任何網路程式碼；這兩句的參數裡沒有指定任何遠端 server。
- **關掉：** 偏好設定 → 更多設定 →「讀取 Rex 的 session 狀態」→ 關。正在跑的那一次會被收掉，之後一次都不執行
  （勾過的別台電腦也一起停）；
  每個 session 是從哪裡開的改成只靠父行程鏈與 session 註冊表判斷。
#### 「跳過去」：唯一會改 Rex 畫面的指令

- **什麼時候：** 只有你按提醒卡的「跳過去」，或點面板上本機 Rex session 的列。先用系統 API 把 Rex
  叫到前面，再在背景切分頁。
- **執行什麼**（〔讀碼〕`RexJump`、`RexJumper`），三步、每一步都帶 `--autostart=false --timeout 3s`，
  沒有指定任何遠端 server：
  1. 重掃一次（上面那支唯讀腳本），找出那個 session 在哪個分頁。
  2. `client ls --json`：找掛著它的 client。app 只取 id、種類、它掛著的 session、連線方式；
     原文短暫寫在 `rex/<隨機>/out`，讀完就刪。
  3. `-C <client> do session.select`：切到那個分頁。**這一步不是唯讀。**
- **只切這台 Mac 上的 Rex app**（連線方式是 `unix` 的）。掛著它的 app 沒有或不只一個、認不出是哪個
  分頁、超過 5 秒，就停在「Rex 已在前面」，不重試。
- **需要 Rex 的 Remote Control 開著**〔文件說 `rex skill show`〕（Rex 預設關）。沒開就被拒絕，
  app 不改 Rex 的設定。
- **關掉：**「讀取 Rex 的 session 狀態」關掉時只叫到前面，一次 `rex` 都不執行。

---

---

## 5. statusline tee：唯一會改到你 Claude Code 設定的東西

**如果你只想讀一段，就讀這一段。**

Claude Code 寫進 `~/.claude.json` 的額度快取不是每回合刷新
（〔repo 先前記錄的實測〕可以整整 16 小時不動；〔實測 2026-09-21〕我這次跑 `--dump`
時，那份快取是 **92 小時前**抓的，裡面 5 小時窗口的重置時間早就過去了 ——
它描述的是一個已經不存在的窗口）。現在的來源有兩個：額度報表（預設開，5 分鐘一次，第 4 節），
以及旁聽 Claude Code 餵給狀態列腳本的 payload（跟著每次回應更新）。後者的
做法是在你原本的狀態列腳本外面包一層 wrapper（tee），而這需要改
`~/.claude/settings.json` 裡的 `statusLine.command`。

**這是選用的。** 不裝，app 照樣能跑，只是額度數字更新得比較慢；額度報表也關掉的話，通常就沒有數字。
安裝腳本只改 `~/.claude/settings.json`。

### 它到底改了什麼

```bash
bash scripts/install_statusline_tee.sh              # 只印 diff，什麼都不改
bash scripts/install_statusline_tee.sh --apply      # 真的裝
bash scripts/install_statusline_tee.sh --uninstall --apply   # 還原
```

〔讀碼 + 126 項 shell 測試，見 `scripts/test_install_statusline_tee.sh`〕：

- **只有 `statusLine.command` 這一個字串會變**，檔案其餘 byte 完全不動
  （包含縮排、註解風格、CRLF、`\uXXXX` 跳脫寫法）。
  你的 hooks、plugin 設定、主題一個字都不會被碰到。
- 改成的樣子是：`QM_STATUSLINE_INNER="$HOME/<你原本的腳本>" "$HOME/.claude/quotamonster-tee.sh"`。
- **動手前一定留備份**：`~/.claude/settings.json.bak-<YYYYmmdd-HHMMSS>`，與原檔逐 byte 相同。
- 你原本的命令字串原樣存進 `~/.claude/quotamonster-tee.original`，
  `--uninstall` 就是拿它**逐 byte 還原**。
- **看不懂就拒絕，不猜**：`type` 不是 `"command"`、`statusLine` 是 `null`、
  命令不是一個可執行檔、JSON 壞掉或最外層不是物件、`settings.json` 的位置上不是一個檔案
  （資料夾、或連到不存在的資料夾的 symlink）、或那個字串在檔案裡出現不只一次 ——
  全部直接中止，不動任何 byte。連 `~/.claude` 這個資料夾都沒有時也中止，不幫你建。
- **完全沒有 `statusLine` 時是從零建立一條**（不是拒絕；這一條原本寫反了）：
  在檔案最前面插入一段，其餘 byte 不動；`quotamonster-tee.original` 存成空的，
  `--uninstall` 把那一段原樣拿掉。
- **連 `settings.json` 都沒有時會新建這個檔**，裡面只有 `statusLine` 一段（預覽會先印出來）。
  這時沒有東西可以備份，所以不留備份；另外留一個空的記號檔
  `~/.claude/quotamonster-tee.created-settings`。`--uninstall` 看到記號、而且拿掉
  `statusLine` 之後檔案裡什麼都不剩時，**把這個檔刪掉**（回到原本沒有的狀態，
  刪之前照樣留一份備份）；你之後在那一段**後面**加了別的設定的話，只拿掉 `statusLine`，檔留著。
  ⚠️ 那一段本身被改過、或前面被插了別的設定時，它認不出自己插的東西，
  會**拒絕動手**並請你自己把 `statusLine` 那一段刪掉 —— 不猜。
- 檔案權限會**保留原本的**（〔實測 2026-09-21〕修掉過一個 bug：原本 0600 的
  settings.json 裝完會變成 0644）。備份檔也是同一個權限
  （〔實測 2026-12-26〕又修掉一個：原本 0600 的檔，備份是 0644）。
- `settings.json` 是 symlink（stow / chezmoi / yadm）時，讀寫都走 realpath，
  不會把你的 symlink 換成普通檔。
- 它也會把 `quotamonster-tee.sh` 複製到 `~/.claude/` 底下（wrapper 本體），
  `--uninstall` 會把它與 `.original`、`.created-settings` 一起移除。

### wrapper 執行時做什麼

每次 Claude Code 渲染狀態列時：把 stdin 的 payload 完整收下來 → 盡力寫快取
（失敗全吞）→ **一個 byte 不差地**交棒給你原本的腳本，並用它的離開碼當離開碼。

- 你的狀態列輸出不會變（67 項對照測試在釘這件事：同一份 payload 直接餵內層
  vs 餵 wrapper，stdout / stderr / 離開碼三者任一不同就算失敗）。
- 快取的每一步都可以失敗，**狀態列不可以** —— 所以它刻意沒有 `set -euo pipefail`。
- 它不送任何東西出去、不改你的 payload、也不看 payload 裡的 token 或 key。

---

## 6. 權限、沙盒、TCC

- 〔實測 2026-09-21〕`codesign -d --entitlements -` 對這個 .app 印不出任何
  entitlement：**沒有 App Sandbox、沒有任何特殊權限**。
  也就是說它以你的使用者身分跑，能讀到的東西就是你自己能讀到的東西 ——
  這正是它讀得到 `~/.claude/` 的原因，也是你應該讀完這份文件再決定裝不裝的原因。
- 不要求輔助使用（Accessibility）、不要求螢幕錄製、不要求完全磁碟取用權限。
- 通知走 `osascript`，所以**不會**跳 QuotaMonster 自己的通知授權對話框。
- 「開機自動啟動」走 `SMAppService.mainApp`：註冊的是**這個 .app 本身**，
  app 不安裝任何 helper bundle、也不自己寫 LaunchAgent plist（註冊交給系統做）。
  你可以用 `--probe-login` 看它現在的真實狀態；不加 `--register` / `--unregister`
  它就只看不動手。

---

## 7. 簽章與公證：這個版本過不了 Gatekeeper，而且短期內不會改

講白：這個專案只有**免費 Apple ID 的 Apple Development 憑證**，**沒有 Developer ID**。
公證（notarization）需要 Developer ID，所以：

**這個 .app 與任何由它做出來的 DMG，都不可能通過公證。**

〔實測 2026-09-21〕`spctl -a -vvv` 對裝好的 .app 回的就是 `rejected`。

你有兩條路：

1. **自己 build**（建議）。〔實測 2026-09-21〕這個 repo 裡沒有任何預先編好的
   執行檔（`git ls-files` 只有原始碼、文件與幾張證據 PNG），
   所以你跑的就是你剛剛看過的原始碼。
   `bash scripts/make_app.sh` **預設走 ad-hoc 簽章**；要用自己的
   Apple Development 憑證就設環境變數
   （`CODESIGN_IDENTITY="…" bash scripts/make_app.sh`，
   名稱用 `security find-identity -v -p codesigning` 查）。
   ⚠️ 兩種都過不了公證 —— 差別在 ad-hoc 沒有穩定的簽章身分，
   〔推論，這份文件沒有量過〕重建之後通知授權可能要重新給一次。
2. 用 release 的 DMG、或別人給你的 .app：第一次打開會被擋，要到
   系統設定 → 隱私權與安全性 → 「仍要打開」（macOS 15 起不能再用右鍵 → 打開）。
   ⚠️ 這個動作對任何 app 都是同一個動作，所以**只對你自己 build 或你真的信任來源的東西做**。

---

## 8. 自己查證的指令

```bash
# 它碰哪些路徑
git grep -n 'claude\|Application Support' -- Sources scripts

# 有沒有網路（應該只命中 ReleaseChecker.swift 一個檔案；0.3.0 以前是 0 筆）
git grep -nE 'URLSession|URLRequest|import Network|NWConnection|socket\(' -- Sources scripts

# 有沒有碰鑰匙圈（應該 0 筆）
git grep -niE 'keychain|SecItem' -- Sources scripts

# 把 find-generic-password 也加進去，就只會命中 capture_fixtures.py 裡
# 那段「不准這樣做」的註解 —— 那條規矩是為一次已經發生的外洩補的
git grep -niE 'keychain|SecItem|find-generic-password' -- Sources scripts

# 它會啟動哪些外部行程（應該只有四處：/usr/bin/osascript 的通知、
# UsageReportMonitor.swift 的 claude —— 「每個帳號的額度報表」沒關掉時執行、
# RemoteMonitor.swift 的 herdr —— 只在「顯示 herdr 連著的遠端機器」打開時才執行、
# RexMonitor.swift 的 rex —— 裝了 Rex 且「讀取 Rex 的 session 狀態」沒關掉時執行；
# 別台電腦的那些也走這一處）
git grep -n 'executableURL\|launchPath' -- Sources

# 它寫／刪哪些檔
git grep -nE 'write\(to|createFile|removeItem|replaceItem|unlink\(|rename\(|O_CREAT' -- Sources

# 資料層真的看到了什麼（這支會印出你自己的路徑與 session，貼出來前先看一眼）
~/Applications/QuotaMonster.app/Contents/MacOS/QuotaMonsterApp --dump
```

---

## 9. 回報安全問題

**請不要開公開 issue。**

用 GitHub 的私密回報：這個 repo 的 **Security → Report a vulnerability**
（Private vulnerability reporting）。那條路只有維護者看得到。

請盡量附上：

- 受影響的版本與 macOS 版本。版本號目前只寫在 bundle 裡（app 本身沒有「關於」視窗）：
  `plutil -extract CFBundleShortVersionString raw ~/Applications/QuotaMonster.app/Contents/Info.plist`
  〔實測 2026-09-21 回 `0.1.0`〕
- 重現步驟。如果需要一份會觸發問題的 transcript 或 payload，
  **請先把裡面的內容換掉**再貼（`scripts/capture_fixtures.py` 有現成的去識別化流程，
  而且它看到 `sk-ant-` 開頭的字串會直接拒絕寫出）
- 你認為的影響範圍

回報後會發生什麼：這是一個人維護的業餘專案，**沒有 SLA**。
會盡快確認收到並告訴你判斷結果；修好之後會在 release notes 裡註明，
你不想被提到的話說一聲。

⚠️ 反過來也請你注意：**不要在 issue、PR 或討論裡貼未經處理的 `--dump` 輸出**。
那份輸出裡有你的家目錄路徑、專案名、session 名稱、帳號的顯示名稱與額度百分比、你的電腦名稱，
以及 subagent 的任務描述。
