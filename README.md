<div align="center">

<img src="docs/images/icon.png" width="128" alt="QuotaMonster">

# QuotaMonster

**同時開十個 Claude Code，也知道該先去看哪一個。**

住在 macOS 選單列：額度剩多少、誰在跑、誰在等你，抬頭就看到。

[![License](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](LICENSE)
[![Platform](https://img.shields.io/badge/platform-macOS%2014%2B-lightgrey.svg)](#安裝)
[![Arch](https://img.shields.io/badge/arch-Apple%20Silicon-orange.svg)](#安裝)
[![Release](https://img.shields.io/github/v/release/cookiesmonster7926/QuotaMonster)](https://github.com/cookiesmonster7926/QuotaMonster/releases/latest)

### [⬇️ 下載最新版](https://github.com/cookiesmonster7926/QuotaMonster/releases/latest)

</div>

---

<div align="center">

# 0.5.0

## 從一個圖示，變成你的 Claude Code 控制台

<img src="docs/images/panel-full.png" width="380" alt="完整面板">
<img src="docs/images/panel-simple.png" width="380" alt="簡易面板">

<sub>畫面內容都是示範資料</sub>

</div>

## 全新功能

### 一眼看出誰在等你

等你決定的排最上面，做完的、還在跑的各歸各的。
最在意的 session 釘在頂端，現在不想處理的先放著。

### 全新的用量視窗

<div align="center">
  <img src="docs/images/window-usage.png" width="820" alt="用量視窗">
</div>

哪一天用最多？哪個專案最花 token？都在一扇視窗裡。

### 工單看板，連上選單列

<div align="center">
  <img src="docs/images/window-tickets.png" width="820" alt="工單時間軸">
</div>

Claude Code 裡的工單看板 mod，現在跟選單列聯動。
派出去的工作做到第幾張，面板上直接看；想知道每一張花了多久，打開時間軸。

<sub>工單看板 mod 還沒有公開。沒有它，其他功能都照常。</sub>

### 支援 Rex

點一下 session，直接跳到 Rex 裡的那個分頁。

### 支援多台電腦

透過 Rex 或 herdr，其他電腦上的 Claude Code 也出現在同一份清單裡。

### 支援多個帳號

每個帳號的額度分開看，哪個 session 用的是哪個帳號也標得清清楚楚。

## 更好用了

- **裝好就有額度**：不用再另外設定狀態列。
- **額度更準**：5 小時、7 天、各個模型，數字會自己更新。
- **更省記憶體**：對話紀錄再長，也不會一次吃掉大量記憶體。
- **面板不再被切掉**：session 再多，都收在螢幕裡，往下捲就好。
- **7 天額度的帳號也支援**：沒有 5 小時額度的帳號，現在也能正確顯示。

## 你的資料留在你的電腦

用量由 app 讀取本機的對話紀錄算出來，不保存對話內容，也不上傳。
額度每 5 分鐘透過你電腦上的 Claude Code 查詢一次，不花 token，可以關掉。
[完整的隱私說明](.github/SECURITY.md)

## 安裝

需要 Apple Silicon 的 Mac，macOS 14 以上。

1. [下載最新版](https://github.com/cookiesmonster7926/QuotaMonster/releases/latest)，把 QuotaMonster 拖進「應用程式」。
2. 打開它。這個 app 沒有經過 Apple 公證，第一次會被擋下來。
3. 到「系統設定 → 隱私權與安全性」，按「仍要打開」。

---

<div align="center">

[使用說明](docs/guide.md) · [更新紀錄](CHANGELOG.md) · [參與開發](CONTRIBUTING.md) · [Apache License 2.0](LICENSE)

</div>
