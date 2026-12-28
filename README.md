<div align="center">

<img src="docs/images/icon.png" width="128" alt="QuotaMonster">

# QuotaMonster

**同時開十個 Claude Code，也知道該先去看哪一個。**

住在 macOS 選單列：額度剩多少、誰在跑、誰在等你，抬頭就看到。

[![License](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](LICENSE)
[![Platform](https://img.shields.io/badge/platform-macOS%2014%2B-lightgrey.svg)](#系統需求)
[![Arch](https://img.shields.io/badge/arch-Apple%20Silicon-orange.svg)](#系統需求)
[![Release](https://img.shields.io/github/v/release/cookiesmonster7926/QuotaMonster)](https://github.com/cookiesmonster7926/QuotaMonster/releases/latest)

### [⬇️ 下載最新版](https://github.com/cookiesmonster7926/QuotaMonster/releases/latest)

⚠️ 這顆按鈕**刻意**指向 Release 頁面，不是直接下載 .dmg。
下載之前有三件事一定要先知道（沒公證、只支援 Apple Silicon、打開就會讀本機的對話紀錄算用量），
那三件事寫在那一頁的最上面。跳過它們的人會拿到一個雙擊打不開的檔案。

</div>

---

# 0.5.0：從一個圖示，變成你的 Claude Code 控制台

以前它告訴你額度剩多少。現在它還告訴你：哪個 session 卡在你身上、token 花去哪個專案、
派出去的工作做到第幾張，而且不只這台 Mac、不只一個帳號。

<div align="center">
  <img src="docs/images/panel-full.png" width="380" alt="完整面板：兩個帳號的額度、用量、釘選與分區的 session 清單">
  <img src="docs/images/panel-simple.png" width="380" alt="簡易面板：放大的圖示、兩個額度數字與釘選">
</div>

<div align="center"><sub>左：完整版面。右：簡易版面，一鍵切換。這一頁的畫面都由 app 自己畫出來，內容是示範資料。</sub></div>

### 先看等你的那一個

清單分成「等你」「執行中」「可以看」「閒置」。卡住的排最上面，做完的不再跟它混在一起。
最在意的 session 按圖釘，**最多 5 個固定在最上面**；現在不想處理的，按「先放著」。

### token 花到哪去了，一扇視窗看完

<div align="center">
  <img src="docs/images/window-usage.png" width="820" alt="用量頁：日曆熱度圖、各專案、每日用量、時段與 token 種類">
</div>

全新的主視窗。每一天、每個專案、每個時段、每種模型，主線與 subagent 各用多少，都從你電腦上的
對話紀錄算出來。**不上傳、不連網。**

### 派出去的工作，跟選單列連在一起

<div align="center">
  <img src="docs/images/window-tickets.png" width="820" alt="工單頁：每張工單的派工時間軸、模型、時間、呼叫數與 token">
</div>

工單看板（ticket-board）是一個跑在 Claude Code 裡的 mod，在終端機旁邊列出這個 session 派了哪些 subagent。
0.5.0 讓它跟選單列連動：

- 面板的 session 列直接寫「工單 9 / 10」，不用切回終端機數。
- 主視窗的工單頁把每一張畫成時間軸：誰先誰後、用哪個模型、花多久、哪一張呼叫超標。
- 看板清掉的舊紀錄，app 替你留 180 天。

> 工單看板**還沒有公開**，目前裝不到。沒有它，工單頁是空的，其他功能都照常。

### 點一下，就到那個 Rex 分頁

用 Rex 終端機的話，面板會標出哪些 session 開在裡面。點那一列，或按提醒卡上的「跳過去」，
Rex 就到前面、停在對的分頁。（要開著 Rex 的 Remote Control；只切這台 Mac 上的。）

### 好幾台電腦，同一份清單

勾選你在 Rex 或 herdr 設好的其他電腦，那邊的 Claude session 就併進來，每一列標著電腦名。
預設只看這台 Mac，沒勾的一次都不連。

### 好幾個帳號，額度各算各的

用得最兇的帳號放大欄，其他各一行，點一下就換過來。5 小時、7 天、分模型的額度都有，
每個 session 也標出算在誰頭上。

### 更省

最長的對話紀錄改成分段讀。讀紀錄的記憶體尖峰從 1,648 MB 降到 22 MB，每次更新從約 82 毫秒降到
15 毫秒〔實測，一台 Mac 的真資料，在加上用量功能之前量的〕。

### 更新前要知道的兩件事

- **打開就會讀 `~/.claude/projects` 底下全部的對話紀錄算用量，沒有開關。** 對話內容不取、不存，也不連網。
- **預設每 5 分鐘替每個帳號執行一次 `claude -p /usage`** 拿官方額度，不花 token，可以關掉。

讀了什麼、存了什麼、怎麼刪，見[隱私](#隱私)。每一項變更見 [CHANGELOG](CHANGELOG.md)。

---

## 它解決什麼問題

Claude Code 的額度資訊散在幾個地方，而且每一個都不完整：

- **`~/.claude.json` 的 `cachedUsageUtilization`** —— 不會自己更新（打過 `/usage` 之後看得到它被寫回〔推論〕），
  而且已經重置的窗口還留在裡面。
- **狀態列** —— 是活的，但只看得到**你正在看的那一個** session。
- **`/usage`** —— 有分模型的列，但要自己打，一次一個帳號。
- **磁碟上沒有任何地方**記錄額度**隨時間**的變化。Claude Code 只存「現在是多少」。

QuotaMonster 把這些收成一個選單列圖示。

---

## 清單：釘選與先放著

> 0.5.0 起才有。

清單把「卡住等你」與「做完了，有空再看」分開：

- **等你**：在等你批准、在問你問題，或回覆的第一行寫「需要你決定：」。
- **可以看**：第一行寫「需要你看：」，或剛做完、你還沒看。

兩個動作：

- **釘選**：滑過一列按圖釘，它就固定在清單最上面，簡易版面也看得到。最多 5 個，照釘的先後排。
  重開 app 還在；在同一個終端機裡 `/clear` 之後仍認得是它。session 關掉時留著位置、寫「已關閉」，
  按圖釘取消。別台電腦的 session 不能釘。
- **先放著**：這一則回覆現在不想處理，按了就移到「閒置」。它有新的回覆、又開始跑、或真的在等你回答時，
  自動失效。正在等你批准或問你問題的 session 沒有這顆鍵。目前沒有「取消先放著」。

這兩樣存在本機的 `pins.json`，存了什麼見 [SECURITY.md](.github/SECURITY.md)。

---

## 選單列圖示

圖示本身就是儀表，不需要打開面板：

| 你看到的 | 意思 |
|---|---|
| **外弧** | 5 小時窗口還剩多少 |
| **內弧** | 7 天窗口還剩多少 |
| **只有一條弧** | 讀不到任何 5 小時窗口的帳號：7 天畫在外弧，面板也不畫 5 小時那一欄 |
| **有多個帳號時** | 兩條弧是 5 小時／7 天用得最兇的那個帳號（分模型的列不參與）；滑鼠停在圖示上看得到每個帳號 |
| **顏色** | 藍 = 寬裕（>50%）、綠 = 偏緊（>20%）、紅 = 快沒了 |
| **單色不上色** | **讀數不可信**（沒有讀數，或已過期）。對不知道的值塗綠色是說謊 |
| **底部那排點** | 幾個 agent 在跑（4 個以上合併成一條橫槓） |
| **琥珀色滿環 + 箭頭**（會呼吸） | **有人在等你輸入**（含你勾選的別台電腦）。琥珀色只有這一個意思 |
| **生物染成丁香紫** | 剛剛有一個長工作結束了 |

---

## 系統需求

- **macOS 14 或以上**（binary 的 `minos` 是 14.0）。
  ⚠️〔推論，非實測〕開發機是 macOS 27，**我沒有在 14/15/16 上實際跑過**。
  如果你在較舊的系統上遇到問題，開一個 issue 告訴我。
- **Apple Silicon 專屬**（`lipo -info` → `arm64`）。Intel Mac 跑不起來 ——
  這是刻意的取捨，不是疏漏。
- 不需要 Xcode（用 Command Line Tools 就能從原始碼建置）。

---

## 安裝

### 方法一：下載 DMG

> ### ⚠️ 這個 DMG 沒有經過 Apple 公證，所以 Gatekeeper 會擋它
>
> 作者只有免費的 Apple ID，簽章等級是 *Apple Development*，
> **不是** Developer ID —— 而公證需要付費的 Apple Developer Program 帳號。
> 〔實測〕`spctl -a -vvv QuotaMonster.app` 現在就回 `rejected`。
>
> 這不是「應該沒問題」的情況，是「一定會被擋」。你有兩個選擇：

把 `QuotaMonster.app` 拖進「應用程式」之後，**擇一**：

```bash
# A. 在 Finder 裡對著 app 按右鍵 →「打開」→ 再按一次「打開」
#    （雙擊不會給你這個選項，一定要右鍵）

# B. 自己拿掉隔離屬性
xattr -d com.apple.quarantine /Applications/QuotaMonster.app
```

如果你不信任一個沒有公證的 binary —— **那是對的反應**。用方法二。

### 方法二：自己建置（推薦）

```bash
git clone <this repo>
cd usage
bash scripts/make_app.sh          # 建置 + 組 .app + 裝到 ~/Applications
open ~/Applications/QuotaMonster.app
```

`make_app.sh` 會用 `CODESIGN_IDENTITY` 這個環境變數簽章；沒設就走 ad-hoc 簽章
（自己建置的 app 不會被 Gatekeeper 擋，因為它沒有隔離屬性）。

---

## 額度從哪裡來

兩個主要來源，外加一個不能指望的舊快取：

1. **官方 `/usage` 報表**（預設開）。app 開著時，每個帳號每 5 分鐘執行一次（一次只問一個帳號；
   第一次失敗 1 分鐘後重試，接著失敗就改成 5、10、20 分鐘，最長 30 分鐘；超過 30 秒收掉）：

   ```
   claude -p /usage --output-format stream-json --verbose --no-session-persistence --setting-sources "" --strict-mcp-config
   ```

   〔實測，Claude Code 2.1.358〕不花 token。連到 Anthropic 的是 `claude`，不是這個 app。
   執行它時，`claude` 所在的資料夾（連結本身與它指過去的那個）會補在 `PATH` 最前面 ——
   用 npm 裝的 `claude` 是一支要靠 `PATH` 找 `node` 的腳本。
   有哪幾個窗口（5 小時、7 天、分模型）照報表回的列畫，不從方案名稱推。分模型的列只有這裡有。
   偏好設定 → 更多設定 →「每個帳號的額度報表」→ 關，就一次都不執行。
2. **statusline tee**（選用，見下一節）：跟著 API 回應更新，也是唯一拿得到每個 session
   context 壓力的地方。
3. `~/.claude.json` 的 `cachedUsageUtilization`：〔實測，單一機器〕它不會自己更新，整個欄位也可能不在；
   執行過 `/usage` 之後又出現〔推論，時間吻合〕。寫它的是 Claude Code，不是這個 app。

5 小時與 7 天這兩個總量，報表與另外兩個來源之間整份取一邊（沒過期的優先，再比誰新），不混欄位。

> 額度報表 0.5.0 起才有；更早的版本一定要裝 tee。

---

## 多個帳號

用 `CLAUDE_CONFIG_DIR` 分開登入的帳號，面板各算各的額度。

- **怎麼找到帳號**：`~/.claude.json` 與 `~/.claude-*/.claude.json`，裡面有登入資料（`oauthAccount`）
  的各算一個；同一個帳號登入兩個資料夾只算一個。放在別處的設定資料夾找不到。
- **叫什麼**：暱稱 → 方案名稱 → 資料夾名 →「預設」，撞名會補上資料夾名。不讀也不顯示 email。
  暱稱在偏好設定 → 更多設定裡改（兩個以上帳號才出現，最多 24 字）。
- **面板**：大欄是目前用得最兇的帳號，其他帳號各一行；點小行可以換到大欄，面板關掉就回到預設選法。
  歷史、每日圖與預測只記預設帳號（`~/.claude.json` 那一個），大欄是別人時不畫。
  沒有登入預設帳號、只用 `CLAUDE_CONFIG_DIR` 指到別的資料夾的話，沒有歷史圖，也沒有預測。
  額度門檻通知每個帳號各自判斷。
- **session 是哪個帳號的**：app 讀那個 `claude` 行程的環境變數 `CLAUDE_CONFIG_DIR`。
  判不出來就**不標**：桌面 App、別台電腦、環境讀不到、指到沒被找到的資料夾。只有一個帳號時一律不標。
- ⚠️ session 清單與 transcript **只讀 `~/.claude/` 底下的**。別的設定資料夾如果有自己獨立的
  `sessions`、`projects`（沒有用符號連結指回 `~/.claude`），那個帳號的 session 不會出現在清單裡，
  額度照樣問得到。
- tee 的安裝腳本只改 `~/.claude/settings.json`。

---

## 多台電腦

偏好設定 →「顯示哪幾台電腦」。**預設只有這台 Mac，沒勾的電腦一次都不連。**

- 清單來自 `rex hosts`（[Rex](#隱私) 裡設好的主機）與 herdr 連著的機器（herdr 那一格打開時）。
- 勾了之後約每 10 秒經 Rex 連過去一次（連不上拉長到最多 60 秒），讀那台上 Claude session 的
  **分頁標題與狀態**。需要「讀取 Rex 的 session 狀態」是開的。
- **勾選記的是那台在 Rex 或 herdr 裡的 id，不是名字**：改名之後勾選還在，另一台改叫那個名字
  不會因此被連到。名字只記來顯示（清單裡找不到那台時）。
- **只用 `https://` 位址**。只有 `ssh://` 位址的主機會列出來但不能勾：經 ssh 連線時，對方沒有
  Rex server 的話 Rex 會在對方機器上啟動一個〔文件說〕，而清單裡可能有別人的共用機器。
  勾過之後位址才變成這樣的，不再連、面板寫出原因，勾選可以取消。
- **herdr 照舊**（「顯示 herdr 連著的遠端機器」，預設關）。Rex 與 herdr 各只有一台叫同一個名字
  （不分大小寫）時併成一列、只算一份：Rex 讀得到就用 Rex，否則用 herdr。因為 herdr 開著而已經打勾的
  機器，app 不會自己改用 Rex 去連；要取消再勾一次。
- **Rex 與 herdr 取了不同名字時認不出是同一台，會列兩份**（兩份都勾著的話，session 也算兩次）。
  同一邊有兩台同名時各自一列，名字後面加 id 末 4 碼。
- 遠端的 session 併進同一份清單，照狀態分區，列上標電腦名；表頭與選單列的計數只算勾選的電腦。
- 遠端列**點了不能跳過去**，沒有 context、agent、時間與帳號（目錄名只有 herdr 給得出來），
  **也不跳通知**。讀不到的電腦另外出一行「連不上」。
- 這台 Mac 也可以取消勾選：本機 session 就不列、不計數、不通知，額度照常。

---

## 主視窗：用量、工單、設定

> 0.5.0 起才有。

一扇視窗三個分頁（⌘1／⌘2／⌘3 切換，⌘W 關）。點面板的用量段、偏好小視窗的「更多設定…」、
或 app 開著時在 Finder 再打開一次，都會打開它。

- **用量**：每天用了多少 token、花在哪些專案、哪些時段；重讀快取、寫入快取＋新輸入、模型輸出各多少，
  主線與 subagent 各多少。
  這是從本機對話紀錄算的 token 數，不是額度百分比，也不是帳單。只算 `~/.claude/projects` 底下的，
  不分帳號（紀錄裡沒有帳號）。
- **工單**：派過工單的 session、完成張數與派工時間軸。資料來自工單看板（ticket-board）這個
  Claude Code mod 寫的共用檔（mod 還沒公開）；沒裝它，這一頁沒有東西可列，其他功能照常。「呼叫超標」只看呼叫數。
- **設定**：原本「更多設定…」那一頁，多一類「用量」：

  | 項目 | 選項（第一個是預設） |
  |---|---|
  | 專案怎麼歸類 | 依 repo（同一個 repo 的工作樹算在一起）／依資料夾 |
  | 數字的單位 | 「萬／億」或「K／M／B」 |
  | 在面板顯示用量 | 開／關 |

**面板的用量段**（完整版面才有）：今天、這 7 天、近 14 天的小長條。螢幕高度不夠時先收起它：
畫了它之後，釘選仍全部露得出來、「需要你」露得出第一張、「執行中」不縮成一行、展開的區露得出兩列，
才畫。清單要用捲的沒關係。

---

## statusline tee（建議裝）

不裝也有額度數字（靠上面的報表，5 分鐘一次）。裝了之後數字跟著每次回應更新，session 列上才有
context 壓力。把報表關掉的人**要裝它**，否則通常沒有額度數字。

做法是在 Claude Code 與你的狀態列腳本之間夾一支 wrapper：payload 收下來寫進快取，
然後**一個 byte 不差**地交棒給你原本的腳本。

```bash
bash scripts/install_statusline_tee.sh              # 只印 diff，什麼都不改
bash scripts/install_statusline_tee.sh --apply      # 真的安裝
bash scripts/install_statusline_tee.sh --uninstall --apply   # 逐 byte 還原
```

**你還沒有設定過狀態列也沒關係。** 這種情況下它會幫你從零建立一條，
wrapper 自己印出 `Opus 5 (1M context) · ctx 26% · 5h 31% · 7d 15%`。
之後想換成自己的，用 `/statusline` 設好，再 `--uninstall --apply` 然後重裝。

它對你的環境做什麼，以及為什麼可以信任它，寫在 [SECURITY.md](.github/SECURITY.md)。
簡短版：**只動 `~/.claude/settings.json` 裡 `statusLine.command` 一個字串**
（從零建立時是插入一段，其餘 byte 一個都不動），動手前留時間戳備份，
原始命令原樣存起來，`--uninstall` 逐 byte 還原。

## 隱私

**app 自己的程式碼只發一種網路請求，而且關得掉：**每隔幾小時去 GitHub 問一次有沒有新版。

```
GET https://api.github.com/repos/cookiesmonster7926/QuotaMonster/releases/latest
```

送出去的就是這個請求本身 —— 沒有識別碼、沒有遙測、沒有崩潰回報。
它**不會**自動下載或自動安裝任何東西：有新版時面板上多一行字，點了用瀏覽器打開
release 頁面，要不要裝還是你決定。

〔實測〕`git grep -nE "URLSession|URLRequest|NWConnection|socket\(" -- Sources/`
只命中 `ReleaseChecker.swift` 一個檔案（0.3.0 以前是零命中）。

**但它執行的外部程式裡，有些會連網：**

| 程式 | 什麼時候 | 連到哪裡 | 怎麼關 |
|---|---|---|---|
| `claude` 的 `/usage` | 預設開，每個帳號 5 分鐘一次 | Anthropic | 「每個帳號的額度報表」→ 關 |
| `rex -S <https 位址>` | 只有你勾了別台電腦 | 那台電腦 | 取消勾選 |
| herdr | 預設關 | herdr 用你設好的 SSH 連到你的機器 | 「顯示 herdr 連著的遠端機器」保持關 |

更新檢查、額度報表、herdr 都關著，而且沒有勾任何別台電腦，就沒有網路請求。
另外它讀本機檔案與 `claude` 行程的 `CLAUDE_CONFIG_DIR`，自己只寫
`~/Library/Application Support/QuotaMonster/`。完整清單見 [SECURITY.md](.github/SECURITY.md)。

**Rex（預設開）**：如果你用 Rex 終端機，app 開著時約每 3 秒執行一次 `rex`（唯讀腳本，
`--autostart=false` 不替你啟動 server），讀**本機**每個 pane 裡的 Claude 是在工作、做完了還是在等你。
這支腳本只呼叫四個讀取類 API（`server.status`、`session.attach_all`、`session.list_blocks`、
`com.superlogical.terminal.program_status`），不讀畫面內容、分頁標題或訊息，不連網。
另外每分鐘用 `rex hosts` 讀一次本機的主機清單。勾了別台電腦時跑的是另一支腳本，多讀分頁標題
（`com.superlogical.terminal.title`）；標題只留在記憶體裡畫面板，原始輸出短暫寫在
`~/Library/Application Support/QuotaMonster/rex/`，讀完就刪。
沒裝 Rex 就一次都不執行；不想要的話偏好設定 → 更多設定 →「讀取 Rex 的 session 狀態」→ 關。

**「跳過去」會切 Rex 的分頁**：按提醒卡的「跳過去」，或點面板上本機 Rex session 的列，會把 Rex
叫到前面並切到那個分頁。上面那些掃描只讀不改，**這一步會改 Rex 現在顯示哪個分頁**；只在你按下去時
發生、只切這台 Mac 上的 Rex app。需要 Rex 開著 Remote Control〔文件說〕；沒開、認不出是哪一個分頁，
或「讀取 Rex 的 session 狀態」是關的，就只把 Rex 叫到前面。

**用量（沒有開關）**：app 開著就會讀 `~/.claude/projects` 底下**所有**的 `.jsonl` 對話紀錄
（含 subagent 的），不只活著的 session。每一則用量只留下時間、四種 token 數、模型、工作目錄、
是不是 subagent、訊息與請求的編號；**對話內容不取、不存**。為了把工作樹算進同一個 repo，會從工作目錄
往上找 `.git`（到家目錄為止）。結果存在 `~/Library/Application Support/QuotaMonster/token-ledger/`，
**裡面有專案的完整路徑**，只在本機。第一次整份讀，之後只讀新增的部分：用量頁或面板的用量段有人在看時
約每分鐘一次，沒人看時約每 15 分鐘一次。不連網。「在面板顯示用量」關掉只是不畫。

**工單**：讀 `~/Library/Application Support/ticket-board/sessions/`（看板 mod 寫的，app 只讀），
另外在 `~/Library/Application Support/QuotaMonster/board-history/` 存一份派工紀錄（專案名、分支名、
每張工單的描述與數字），因為看板會清掉舊檔。保留 180 天。

**刪掉這些資料**：先結束 app，再刪上面的 `token-ledger/`、`board-history/`。下次打開會從還在的對話紀錄
與看板檔重建；那些已經被清掉的部分回不來。

**herdr（預設關）**：打開「顯示 herdr 連著的遠端機器」之後 app 會定期執行
[herdr](https://herdr.dev)，由 herdr 去問那台機器。只看得到 herdr 分頁裡的 session，
只有狀態、目錄名與分頁標題。

---

## 偏好設定

點面板右下的齒輪：小視窗只有常用的（版面、顯示哪幾台電腦、音效），其餘按「更多設定…」。
**項目刻意很少**，而那是設計不是省事：

- 開關與清單：版面、更新檢查、額度報表、帳號暱稱、herdr、Rex、顯示哪幾台電腦、圖表樣式、登入時啟動、
  專案怎麼歸類、數字的單位、在面板顯示用量
- 其餘：音效 · 「靜音到明早」的明早是幾點 · context 的黃/紅門檻 · 額度的緊張門檻

這個 app 有將近三十個門檻，可以調的只有最後那一行裡的幾個。判準是
**「這個量測是一條曲線，還是一條界線」** —— 曲線可以調（動它只是沿著量過的線移動），
界線不行（動它讓量測作廢）。而且**使用者親自選過不等於它是口味**：
調壞的方向如果是**無聲**的，就不該做成旋鈕。

---

## 診斷

```bash
QuotaMonster.app/Contents/MacOS/QuotaMonsterApp --dump           # 資料層：讀到什麼、從哪讀的、為什麼選它
QuotaMonsterApp --render-panel out.png                           # 面板版面
QuotaMonsterApp --render ./glyph-out [--dark]                    # 選單列圖示的所有狀態（1x/2x/8x）
QuotaMonsterApp --render-icon ./AppIcon.iconset                  # app icon
QuotaMonsterApp --trace-alerts 120                               # 通知決策的影子量測
QuotaMonsterApp --probe-login                                    # 開機自動啟動的狀態
QuotaMonsterApp --render-panel out.png --with-usage-report       # ⚠️ 真的替每個帳號執行一次 /usage
QuotaMonsterApp --render-panel out.png --demo-accounts 3         # 合成的多帳號版面（1–3）
QuotaMonsterApp --render-panel out.png --demo-machines two       # 合成的多台電腦（two|offline|loading|off|long）
```

⚠️ **配色一律用 `--dark` 檢查，而且判配色要看 2x** —— Retina 的選單列是 2x，
1x 是最壞情況（外接非 Retina 螢幕）。完整對照表在 `docs/quotamonster.md` 第四節。

---

## 開發

```bash
bash scripts/test.sh                        # ⚠️ 不可以直接 swift test
rm -rf .build && swift build -c release     # ⚠️ 增量建置的 Build complete 是假象
bash scripts/test_statusline_tee.sh         # shell 層：狀態列一個 byte 都不能變
bash scripts/test_install_statusline_tee.sh
```

**接手前請讀 [`docs/quotamonster.md`](docs/quotamonster.md)** —— 52 條不可違反的規矩、
17 條寫下來的拒絕、33 處「曾經這樣想、後來被資料推翻」，每一條都附證據。

> ⚠️ **`docs/build-log.md` 是施工紀錄，不是現況。** 它裡面有**已知是錯的敘述**
> （哪些錯了列在 `docs/quotamonster.md` 第三節）。不要拿它當文件讀。

想送 PR 的話，[CONTRIBUTING.md](CONTRIBUTING.md) 把這個 repo 幾條不尋常的規矩講清楚了。

---

## 授權

[Apache License 2.0](LICENSE)
