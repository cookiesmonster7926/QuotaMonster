/// 帳號層級的兩個總量窗口，以及「這一拍要畫哪幾個、哪一個佔主位」。
///
/// 面板的欄、簡易版面的讀數、選單列的弧都照 `totals(for:)` 回的清單畫，
/// 不各自判斷。分模型那一欄另有來源，不在這裡。
public enum QuotaColumn: Sendable {
    case fiveHour
    case sevenDay

    /// 要畫的窗口，依序；**第一個佔主位**（面板第一欄、簡易版面上面那格、選單列外弧）。
    /// 面板的兩個版面不直接呼叫這一支，讀 `QuotaBoard`。
    ///
    /// ⚠️ 只少畫、不宣稱：`hasNoFiveHourWindow` 可能在 5 小時窗口剛重置後誤報
    /// （見 `UsageSnapshot`），所以畫面上不出現「沒有 5 小時」這種字。
    public static func totals(for usage: UsageSnapshot?) -> [QuotaColumn] {
        usage?.hasNoFiveHourWindow == true ? [.sevenDay] : [.fiveHour, .sevenDay]
    }
}

/// 額度區要畫的那一份：欄位清單與主欄。完整版面與簡易版面讀同一個
/// （`DataStore.quotaBoard`），接線由 `PanelQuotaWiringTests` 拿畫出來的像素守著。
public struct QuotaBoard: Equatable, Sendable {
    /// 依序要畫的欄。
    public let columns: [QuotaColumn]
    /// 佔主位的那一欄（`columns` 的第一個）。
    public let primary: QuotaColumn

    public init(_ usage: UsageSnapshot?) {
        columns = QuotaColumn.totals(for: usage)
        primary = columns.first ?? .sevenDay
    }
}
