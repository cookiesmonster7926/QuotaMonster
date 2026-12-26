<div align="center">

<img src="docs/images/icon.png" width="128" alt="QuotaMonster">

# QuotaMonster

**看著 Claude Code 的額度與工作階段的 macOS 選單列 app。**
不出聲地待在選單列，只在真的有人在等你的時候才叫你。

[![License](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](LICENSE)
[![Platform](https://img.shields.io/badge/platform-macOS%2014%2B-lightgrey.svg)](#系統需求)
[![Arch](https://img.shields.io/badge/arch-Apple%20Silicon-orange.svg)](#系統需求)
[![Release](https://img.shields.io/github/v/release/cookiesmonster7926/QuotaMonster)](https://github.com/cookiesmonster7926/QuotaMonster/releases/latest)

### [⬇️ 下載最新版](https://github.com/cookiesmonster7926/QuotaMonster/releases/latest)

⚠️ 這顆按鈕**刻意**指向 Release 頁面，不是直接下載 .dmg。
下載之前有三件事一定要先知道（沒公證、只支援 Apple Silicon、必須裝 statusline tee），
那三件事寫在那一頁的最上面。跳過它們的人會拿到一個雙擊打不開的檔案。

</div>

---

## 它解決什麼問題

Claude Code 的額度資訊散在三個地方，而且每一個都不完整：

- **`~/.claude.json` 的 `cachedUsageUtilization`** —— 實測可以整整 16 小時不更新，
  而且已經重置的窗口還留在裡面。
- **狀態列** —— 是活的，但只看得到**你正在看的那一個** session。
- **磁碟上沒有任何地方**記錄額度**隨時間**的變化。Claude Code 只存「現在是多少」。

QuotaMonster 把這三件事收成一個選單列圖示：還剩多少、誰在跑、誰在等你。

<div align="center">
  <img src="docs/images/panel-full.png" width="420" alt="面板">
</div>

> 上面那張圖是舊版面（session 清單還沒分區）用 `--render-panel` 產出來的。⚠️ 它是**接**出來的：
> SwiftUI 的 `ImageRenderer` 畫不出 `ScrollView`，當時 session 列另外渲染再接回中段的空白帶。
> 沒有任何內容被蓋住，但它不是一張截圖。現在的清單分「需要你／執行中／閒置」三區，
> `--render-panel` 也直接畫出面板剛打開時的那一框。

---

## 選單列圖示

圖示本身就是儀表，不需要打開面板：

| 你看到的 | 意思 |
|---|---|
| **外弧** | 5 小時窗口還剩多少 |
| **內弧** | 7 天窗口還剩多少 |
| **只有一條弧** | 讀不到任何 5 小時窗口的帳號：7 天畫在外弧，面板也不畫 5 小時那一欄 |
| **顏色** | 藍 = 寬裕（>50%）、綠 = 偏緊（>20%）、紅 = 快沒了 |
| **單色不上色** | **讀數不可信**（沒有讀數，或已過期）。對不知道的值塗綠色是說謊 |
| **底部那排點** | 幾個 agent 在跑（4 個以上合併成一條橫槓） |
| **琥珀色滿環 + 箭頭**（會呼吸） | **有人在等你輸入。** 琥珀色只有這一個意思 |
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

## statusline tee（**必要**，不是加分項）

> ### ⚠️ 沒有它就沒有額度數字
> 〔實測 2026-09-21，單一機器〕`~/.claude.json` 的 `cachedUsageUtilization`
> **已經不再更新**：那個檔案還在被 Claude Code 持續重寫（mtime 是當下），
> 但裡面的 `fetchedAtMs` 凍在 **3.9 天前**。把 tee 的快取目錄移開實跑 `--dump`，
> 兩個額度窗口都變成「沒有讀數」。
>
> repo 的舊文件寫「實測可以整整 16 小時不更新」—— 現在是根本不再更新。
> 所以這一步不是加分項。**不裝的話，面板的額度欄位會是三個「—」。**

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

**這個 app 只發一種網路請求，而且關得掉：**每隔幾小時去 GitHub 問一次有沒有新版。

```
GET https://api.github.com/repos/cookiesmonster7926/QuotaMonster/releases/latest
```

送出去的就是這個請求本身 —— 沒有識別碼、沒有遙測、沒有崩潰回報。
它**不會**自動下載或自動安裝任何東西：有新版時面板上多一行字，點了用瀏覽器打開
release 頁面，要不要裝還是你決定。
偏好設定裡可以關掉，關掉之後它一個請求都不會發出。

〔實測〕`git grep -nE "URLSession|URLRequest|NWConnection|socket\(" -- Sources/`
只命中 `ReleaseChecker.swift` 一個檔案（0.3.0 以前是零命中）。
其餘它讀本機檔案、只寫自己的資料夾；裝了 Rex 的話另外定時問本機的 Rex（見下）。
完整清單見 [SECURITY.md](.github/SECURITY.md)。

**Rex（預設開）**：如果你用 Rex 終端機，app 開著時約每 3 秒執行一次 `rex`（唯讀腳本，
`--autostart=false` 不替你啟動 server），讀每個 pane 裡的 Claude 是在工作、做完了還是在等你。
只呼叫四個讀取類 API（`server.status`、`session.attach_all`、`session.list_blocks`、
`com.superlogical.terminal.program_status`），不讀畫面內容、分頁標題或訊息，不連網；
原始輸出短暫寫在 `~/Library/Application Support/QuotaMonster/rex/`，讀完就刪。
沒裝 Rex 就一次都不執行；不想要的話偏好設定 →「讀取 Rex 的 session 狀態」→ 關。

**遠端機器（預設關）**：如果你用 [herdr](https://herdr.dev) 連著其他電腦，偏好設定裡可以打開
「顯示 herdr 連著的遠端機器」，面板會多一區，每台機器一行計數，有 session 在等你回覆時把它列出來。
打開之後 app 會定期執行 herdr，由 herdr 用你自己設好的 SSH 去問那台機器 ——
app 本身沒有新增任何網路程式碼，但你那台機器上的 session 狀態會被讀回這台 Mac，所以它預設關。
只看得到 herdr 分頁裡的 session，而且只有狀態、目錄名與分頁標題（沒有 context、agent 或跑了多久）。

---

## 偏好設定

點面板右下的齒輪。**只有四項**，而那是設計不是省事：

音效 · 「靜音到明早」的明早是幾點 · context 的黃/紅門檻 · 額度的緊張門檻

這個 app 有將近三十個門檻，其餘的都不給調。判準是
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
