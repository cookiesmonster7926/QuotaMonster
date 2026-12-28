/// 一個 session 的工單進度。整個 nil ＝ 那一行不畫。
///
/// 本機的 session 由 `PanelTickets.progress` 給；列的高度估算靠它判斷有沒有那一行。
public struct RowTicketProgress: Equatable, Sendable {
    /// 完成幾張。
    public let done: Int
    /// 總共幾張。
    public let total: Int
    /// 在跑幾張。nil ＝ 不知道，不是 0。
    public let running: Int?

    public init(done: Int, total: Int, running: Int?) {
        self.done = done
        self.total = total
        self.running = running
    }
}
