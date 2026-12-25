import Foundation

/// 單一額度窗口的讀數。
public struct UsageWindow: Equatable, Sendable {
    /// 已使用的百分比，0–100。
    public let percent: Int
    /// 這個窗口何時重置。可能為 nil（伺服器未提供）。
    public let resetsAt: Date?

    public init(percent: Int, resetsAt: Date?) {
        self.percent = percent
        self.resetsAt = resetsAt
    }
}

/// 讀數的新鮮度。
///
/// 刻意是三態列舉而不是布林：UI 必須能區分
/// 「新鮮」/「有點舊（要顯示年齡）」/「過期（要灰化）」。
public enum Freshness: Equatable, Sendable {
    /// 5 分鐘內。這是 Claude Code 自己的寫入節流週期，所以這是可能的最新狀態。
    case live
    /// 5 到 60 分鐘。仍然可用，但 UI 必須顯示它有多舊。
    case aging(minutes: Int)
    /// 超過 60 分鐘。Claude Code 自己會在這個點丟棄它，我們沿用同一條線。
    case expired
}

/// 一次額度讀取的完整結果。
public struct UsageSnapshot: Equatable, Sendable {
    public let fiveHour: UsageWindow?
    public let sevenDay: UsageWindow?
    /// 每個模型各自的 7 天窗口，例如 seven_day_opus、seven_day_sonnet。
    public let perModel: [String: UsageWindow]
    public let freshness: Freshness
    /// 這組數字算是什麼時候的。`freshness` 就是拿它算的；例外是不知道年紀的
    /// `.expired`（見 `UsageSourceSelector`），那時它只是檔案寫入時間。
    public let fetchedAt: Date
    /// `fiveHour == nil` 有兩種意思，這個欄位把它們分開：
    ///   - true：判定這個帳號**沒有 5 小時窗口**。只有 `fiveHour == nil` 且
    ///     `freshness` 不是 `.expired` 時才可能是 true。
    ///   - false：**不能斷定沒有**（畫「—」）。它的意思不是「有 5 小時窗口」。
    ///
    /// ⚠️ 這是每一拍從當下的 payload 重新推出來的，不存磁碟，也不看方案名稱。
    ///
    /// ⚠️〔推論，未實測〕已知限制：true 可能是誤判。5 小時窗口重置後重新渲染的檔
    /// 連 `five_hour` 這個鍵都沒有，有這個窗口的帳號最長一小時會被判成沒有。
    /// 所以**下游只可以拿這個欄位「少畫一欄」，不可以拿它在畫面上宣稱
    /// 「這個方案沒有 5 小時」**。
    ///
    /// ⚠️ 刻意不給預設值：漏接線要是編譯錯誤，不是一個靜靜的 false。
    public let hasNoFiveHourWindow: Bool

    public init(fiveHour: UsageWindow?, sevenDay: UsageWindow?,
                perModel: [String: UsageWindow], freshness: Freshness, fetchedAt: Date,
                hasNoFiveHourWindow: Bool) {
        self.fiveHour = fiveHour
        self.sevenDay = sevenDay
        self.perModel = perModel
        self.freshness = freshness
        self.fetchedAt = fetchedAt
        self.hasNoFiveHourWindow = hasNoFiveHourWindow
    }
}
