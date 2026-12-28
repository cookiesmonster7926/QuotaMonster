import Foundation

/// context 壓力的兩個門檻（黃／紅）。
///
/// **權威不在這個 repo 裡，在使用者自己的狀態列腳本裡** —— 預設值抄的是那份腳本
/// （70% 黃、90% 紅），兩邊看起來才是同一個系統，而不是兩套各說各話的顏色。
///
/// ⚠️ 規矩 24（黃／琥珀只代表「要你輸入」）**唯一授權的例外就是這裡**，
/// 而授權的理由正是「它抄的是使用者自己的色階」。一旦這兩個數獨立於那份
/// 腳本漂走，那個例外就失去理由，面板上會出現一個沒有依據的黃色。
public struct ContextThresholds: Equatable, Sendable {
    public let yellow: Int
    public let red: Int

    /// ⚠️ **這是唯一的字面量定義處**（規矩 2）。搬移前住在
    /// `SessionRow.defaultContextYellow` / `.defaultContextRed`，
    /// 而 `?? 預設` 在面板、`--render-panel`、偏好視窗各寫了一次。
    public static let standard = ContextThresholds(yellow: 70, red: 90)

    /// 不夾限 —— 夾限在 `Preferences.sanitised()`（讀檔時）與偏好視窗的按鈕（UI）。
    public init(yellow: Int, red: Int) {
        self.yellow = yellow
        self.red = red
    }

    /// 偏好覆寫的解析：**兩格各自** `?? 預設`。
    ///
    /// ⚠️ 這與 `QuotaThresholds` 的「兩個要嘛都有、要嘛都沒有」不同 —— 這是搬移前的行為。
    /// 它留著一個邊角：手改偏好檔只設 `contextYellow: 95`，`sanitised()` 只在兩格都有時
    /// 才檢查黃 < 紅，於是解析成黃 95／紅 90。後果見 `ContextGauge.colouredNumber`。
    public init(_ prefs: Preferences) {
        self.init(yellow: prefs.contextYellow ?? Self.standard.yellow,
                  red: prefs.contextRed ?? Self.standard.red)
    }
}

/// ctx 細條是哪一級。App 層把它翻成綠／黃／紅。
public enum ContextPressure: Equatable, Sendable {
    case calm
    case warning
    case critical

    /// 邊界含等號：剛好 70 是黃、剛好 90 是紅。紅先判 —— 黃 > 紅時紅仍然贏。
    public init(percent: Int, thresholds: ContextThresholds) {
        self = percent >= thresholds.red ? .critical
            : percent >= thresholds.yellow ? .warning : .calm
    }
}

/// 面板 ctx 那一行要畫的全部東西。**建不出來（nil）＝整行不畫。**
///
/// 只有 statusline tee 拿得到這個數字 —— 磁碟上沒有別的地方記錄它。
/// 沒有讀數時整行不顯示，而不是顯示 0% 或一條空的長條：一條 0% 的長條看起來像
/// 「還很空」，但實際意思是「不知道」（規矩 3）。
public struct ContextGauge: Equatable, Sendable {
    public let percent: Int
    public let pressure: ContextPressure
    /// 百分比數字要不要跟著長條上色；false ＝ secondary。
    ///
    /// 判準是「≥ 黃門檻」，不是「`pressure != .calm`」—— 搬移前的寫法，兩者只在
    /// 黃 > 紅（見 `ContextThresholds.init(_:)`）時不同：那時介於紅與黃之間的讀數
    /// 長條是紅的、數字卻是 secondary。要修請另開一件事，不要在搬移裡順手改。
    public let colouredNumber: Bool
    /// context 裡現在有幾個 token（`total_input_tokens`）。
    ///
    /// ⚠️ 0 也是 nil：一次回覆不可能是 0 個輸入 token。〔實測，1 例〕剛壓縮完的 session
    /// 是百分比 0、token 0 —— 那是「還沒有讀數」。
    public let usedTokens: Int?
    /// `percent` 真正的分母，取整到整數萬；推不出來是 nil。
    ///
    /// ⚠️ **不是 `context_window_size`，推不出來時也不退回它。**〔實測，79 份快取〕
    /// 那一欄全寫 1,000,000，而有百分比的 41 份裡有 32 份的分母約 40 萬（auto-compact 窗口）。
    public let effectiveWindow: Int?

    /// 低於這個百分比不反推。百分比是整數，相對誤差約 0.5 ÷ 百分比：10 是 ±5%，再低就失真。
    private static let minimumPercentToInfer = 10

    public init?(_ payload: StatusLinePayload?, thresholds: ContextThresholds) {
        // 0% 而且沒有 token 數＝還沒有讀數。
        guard let used = payload?.contextUsedPercent,
              used != 0 || (payload?.totalInputTokens ?? 0) > 0 else { return nil }
        self.percent = used
        self.pressure = ContextPressure(percent: used, thresholds: thresholds)
        self.colouredNumber = used >= thresholds.yellow
        self.usedTokens = payload?.totalInputTokens.flatMap { $0 > 0 ? $0 : nil }
        self.effectiveWindow = usedTokens.flatMap { Self.window(tokens: $0, percent: used) }
    }

    /// 由 token 數與整數百分比反推窗口。
    ///
    /// 顯示 p% 代表真值在 p±0.5，所以分母是一個範圍。範圍裡有整十萬就用它
    /// （否則同一個 40 萬窗口會在 39／40／41 萬之間跳），沒有就四捨五入到整數萬。
    private static func window(tokens: Int, percent: Int) -> Int? {
        guard percent >= minimumPercentToInfer else { return nil }
        let exact = Double(tokens) * 100 / Double(percent)
        let low = Double(tokens) * 100 / (Double(percent) + 0.5)
        let high = Double(tokens) * 100 / (Double(percent) - 0.5)
        let round = (exact / 100_000).rounded() * 100_000
        let picked = round >= low && round <= high ? round : (exact / 10_000).rounded() * 10_000
        // 超出 Int 的回 nil，不 trap（規矩 10）。
        return Int(exactly: picked).flatMap { $0 > 0 ? $0 : nil }
    }

    /// 有效窗口，例如「40 萬」。nil ＝ 那一格不畫。面板與 `--dump` 共用（規矩 48）。
    public var windowLabel: String? {
        effectiveWindow.map { "\($0 / 10_000) 萬" }
    }

    /// context 裡的 token 數，例如「36 萬」。
    ///
    /// 無條件捨去：19 萬 9 千寫成「20 萬」會像是已經過了那條線。
    public var tokenLabel: String? {
        usedTokens.map { $0 < 10_000 ? "不到 1 萬" : "\($0 / 10_000) 萬" }
    }

    /// context 超過這麼多 token 之後，重讀的花費佔大宗。
    ///
    /// 出處〔使用者的量測，不是這個 repo 量的〕：context 過 20 萬之後佔 cache read 的 75%。
    public static let costLineTokens = 200_000

    /// 那條線在長條上的位置（0–1）。窗口不知道、或不大於那條線時是 nil（不畫線）。
    public var costLineFraction: Double? {
        guard let window = effectiveWindow, window > Self.costLineTokens else { return nil }
        return Double(Self.costLineTokens) / Double(window)
    }

    /// 過線了沒。token 數不知道時是 nil。
    ///
    /// ⚠️ **不可以用 `exceeds_200k_tokens`**〔實測，1 例〕：壓縮之後那個旗標仍是 true。
    public var isPastCostLine: Bool? {
        usedTokens.map { $0 >= Self.costLineTokens }
    }
}
