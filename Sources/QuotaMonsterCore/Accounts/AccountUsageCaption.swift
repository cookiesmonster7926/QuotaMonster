/// 額度報表沒拿到時畫面上講什麼。
public enum AccountUsageCaption {

    public static func text(for failure: UsageReportFailure) -> String {
        switch failure {
        case .notInstalled: return "找不到 claude 指令"
        case .launchFailed: return "claude 啟動不了"
        case .timedOut:     return "claude 太久沒有回應"
        case .exited(let code):
            return code.map { "claude 異常結束（代碼 \($0)）" } ?? "claude 異常結束（沒有代碼）"
        case .noReport:     return "claude 沒有回額度報表"
        case .badJSON:      return "額度報表讀不懂"
        case .noLimits:     return "報表裡沒有額度資料"
        }
    }
}
