import SwiftUI
import QuotaMonsterCore

/// 偏好設定的**小視窗**：只放常用的三項，其餘在「更多設定…」開的設定頁（`SettingsPage`）。
///
/// ### ⚠️ 這裡的格子很少，而那是設計不是省事
/// 這個 app 有將近三十個門檻。被擋在外面的理由寫在 `Preferences` 的檔頭：
/// 有量測撐著的界線不給調，兩個方向都無聲的常數也不給調。
/// **一個好的設定介面的價值一半在於它拒絕暴露什麼。**
///
/// 第五格（圖表樣式，2026-09-22 加）過得了那一關，是因為它**不是門檻**：
/// 它不改變任何判斷，只改變同一份資料畫成哪一種圖，而且選錯會**當場看見** ——
/// 上面那條「調了會安靜地壞掉」的判準對它不成立。
///
/// ### ⚠️ 三個元件在這裡是禁用的，理由都是「它會讓診斷說謊」
/// - **`Menu`** —— 離屏渲染下畫成一個紅色禁止符號（`MutePolicy` 檔頭已記）。
/// - **`Picker`** —— 預設樣式就是 `.menu`，所以是同一個洞的加重版：
///   登入按鈕那個洞是「整個不畫」（沉默），這個是**產出一張看起來很正常、
///   但那個角落是假的圖**。
/// - **`ScrollView`** —— 在 `ImageRenderer` 底下畫成空的
///   （`RenderPanel` 已為此另外渲染一份 `panel-rows.png`）。
/// - **`Stepper`** —— 〔實測 2026-09-19，`--render-prefs` 第一版〕
///   **它也畫成紅色禁止符號。** 這個 repo 原本只為 `Menu` 記下這件事，
///   實際上那是「AppKit 包裝的控制項在 `ImageRenderer` 底下不畫」的通則。
///   ⚠️ 這一條是**診斷自己抓到的** —— 我先避開了 Menu 與 Picker，
///   還是踩到第三個。
///
/// 所以控制項**只用 `Button` 與 `Text`**（`Settings/PreferenceControls.swift`），
/// 這個小視窗也不捲動。設定頁有 `ScrollView` 與暱稱的 `TextField`，
/// 它的圖要走視窗取圖（`--render-settings`），不可以用 `ImageRenderer`。
struct PreferencesView: View {

    @Bindable var store: DataStore
    /// 音效清單。⚠️ 由呼叫端抓一次傳進來，不要每次重繪都掃目錄。
    let sounds: [String]
    var maxHeight: CGFloat? = nil
    /// 「更多設定…」。由 `PreferencesWindow` 接上。
    var openSettings: @MainActor () -> Void = {}
    var play: @MainActor () -> Void = SoundControl.playSound

    /// 視窗給了上限（`maxHeight`）時內容可捲：電腦的數量沒有上限，
    /// 放不下時捲，不是把字縮小。沒給上限的是 `--render-prefs`（`ImageRenderer` 畫不出捲動區）。
    var body: some View {
        if let maxHeight {
            CappedHeight(cap: maxHeight) {
                ScrollView(.vertical) { form }
            }
            .frame(width: 380)
        } else {
            form
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("偏好設定").font(.system(size: 13, weight: .semibold))

            section("下拉面板的版面", "簡易＝放大的標記＋兩個讀數；完整＝連 session 一起看") {
                PanelStyleControl(store: store)
            }
            Divider().opacity(0.5)
            section("顯示哪幾台電腦", "勾了就會定時連過去讀；沒勾的一次都不連") {
                MachineChecklist(store: store, detailed: false)
            }
            Divider().opacity(0.5)
            section("有人在等你時的音效", "轉到哪一個就試聽哪一個") {
                SoundControl(store: store, sounds: sounds, play: play)
            }
            Divider().opacity(0.5)
            Button { openSettings() } label: {
                HStack {
                    Text("更多設定…").font(.system(size: 11))
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("pref.more")
        }
        .padding(18)
        .frame(width: 380, alignment: .leading)
    }

    private func section(_ title: String, _ note: String,
                         @ViewBuilder control: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 11, weight: .medium))
                Text(note).font(.system(size: 9.5)).foregroundStyle(.tertiary)
            }
            control()
        }
    }
}
