# QuotaMonster

macOS 選單列 app（Swift 6 / AppKit / SwiftPM），看 Claude Code 的額度與 session。

## 接手時第一件事

**讀 `docs/quotamonster.md`。** 它有 52 條不可違反的規矩、17 條寫下來的拒絕、
33 處「曾經這樣想、後來被資料推翻」，每一條都附證據與這個 repo 為它付過的代價。

⚠️ **不要拿 `docs/build-log.md` 當現況。** 那是施工紀錄，裡面有已知是錯的敘述
（哪些錯了，列在 `docs/quotamonster.md` 第三節）。

## 驗收指令

```bash
bash scripts/test.sh                        # ⚠️ 不可以直接 swift test（見規矩 27）
rm -rf .build && swift build -c release     # 增量建置的 Build complete 是假象
bash scripts/make_app.sh                    # 組 .app 並裝到 ~/Applications
```

2026-10-19 從 session 紀錄補的三條（出處 `~/.claude` 的 session 挖掘，c3929492 / a28a5af5）：
- **發版、或說「可以給朋友裝」之前**，跑一次「乾淨環境、第一次使用者」的路徑（沒 repo、沒 tee、沒自訂 statusLine、沒 `~/.claude.json` 來源）。
  〔實測 09-29〕「全部完成」之後一句「朋友能裝嗎」量出三個擋住新使用者的洞，其中一個是當天自己弄出來的。
- **診斷指令要跟出貨路徑共用建構點**：`--render-panel`／`--render-prefs`／`--probe-popover` 曾因不走 `DataStore.start()` 從沒看過使用者的偏好、
  `--render` 從沒畫過 2x —— 驗證變成安慰劑。新增任何使用者可見的東西，先確認診斷畫得出它（2x、深色、真偏好）。
- **跑突變驗證或平行 review 之前**先 `grep -rn "osascript\|Process()\|open -a\|say " Tests/`：測試裡的副作用會被乘上幾十倍（通知中心被洗版過）。

## 開發流程

**main 受保護：一律開分支、走 PR，`build + test (arm64)` 綠了才能 merge（只開 squash）。
連管理員也不能直推** —— 直推會被 `protected branch hook declined` 擋下來，那不是權限壞了。

- 推分支：`git push -u origin <分支>`。
  ⚠️ **永遠不用 `git push --all` 或 `--mirror`** —— 它們會把本機**所有**分支推上這個 public repo，
  包括不該公開的。
- 任務是這個 repo 的 issue；PR 內文用 `Fixes #N` 關掉它。
- 排程（日期、sprint、版本目標日）在維護者的私人 Project。
  **issue、PR、commit 訊息、文件裡都不寫排程日期** —— 寫了就等於公開了。

## 這個專案最容易踩的三個坑

1. **決策只能放 `QuotaMonsterCore`。**
   ⚠️ 這裡原本寫的理由是「`QuotaMonsterApp` 沒有測試 target（`Package.swift`
   只有一個 testTarget）」—— **那個理由已經過期**：commit 77cca48 之後有兩個
   testTarget，`QuotaMonsterAppTests` 確實存在
   （〔實測 2026-10-19，`wc -l`〕4 個檔、439 行、20 則 `@Test`；原本寫的「3 個檔、255 行」
   是過期的數字。要確認現況就自己數，不要信這裡）。
   規矩本身仍然成立，但**理由換了**：App 層的測試**技術上碰得到**判斷
   （`@testable import` 加上整個套件標 `@MainActor`），可是那個 target 約定只測
   繪圖與色彩這種 Core 碰不到的東西，不是拿來放決策的後門。
   ⚠️ 例外是 `DataStorePreferencesTests`：它直接建 `DataStore(home:)`（要假的家目錄），
   守的是「init 就要讀偏好、檔案不在或壞掉退回 `.standard`」那個洞 —— 那是補洞，不是先例。
   `AlertViewTests` 守的時間格式分支（小時、負數夾到 0）也算在「畫面怎麼印」裡。
   判斷要有便宜、不碰 AppKit 的測試守著，只有放 Core 才做得到。
   `docs/quotamonster.md` 第五節 C「App 層沒有測試 target —— 已補」那一條寫的就是這件事：
   「不是拿來放決策的後門」。（這裡原本寫行號 `:601`，文件長了之後那一行早就換成別的規矩。）
2. **`nil` 一律是「不知道」，不是零。** 缺資料回 nil、畫「—」，
   絕對不要回 0%、0 秒或 `Date()`。而且「看到它、但它不在那個狀態」
   與「整個沒看到它」是兩件事，要分兩層處理。
3. **註解裡「實測」「代理量測」「推論」「文件說」是四件不同的事，不可以混用。**
   這個 repo 每一條 ⚠️ 都被下一個人當成實測結果在信。

## 診斷

`docs/quotamonster.md` 第四節有完整對照表（哪一支回答哪一個問題）。
⚠️ 配色一律用 `--dark` 檢查，而且**判配色要看 2x**（Retina 的選單列是 2x）。
