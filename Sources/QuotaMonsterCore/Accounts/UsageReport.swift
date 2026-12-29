import Foundation

/// 官方 `/usage` 報表裡的一列量表。
public struct UsageReportRow: Equatable, Sendable {

    /// 依伺服器的 `kind` 分類，不看任何標籤文字
    /// 〔文件說 Agent SDK `SDKUsageReport`：Classify a row on this, never on a label〕。
    public enum Kind: Equatable, Sendable {
        /// `session`
        case fiveHour
        /// `weekly_all`
        case sevenDay
        /// `weekly_scoped`。名字是伺服器給的模型名（沒有就用 surface 名）；兩個都沒有是 nil。
        case scoped(name: String?)
        /// 不認得的 kind，原字串留著；沒有 `kind` 的是空字串。
        case unknown(String)
    }

    public let kind: Kind
    /// 已使用百分比。nil ＝ 不知道，不是 0。
    public let percent: Int?
    public let resetsAt: Date?
    /// 伺服器挑給「只能畫一個數字」的指示器用的那一列〔文件說〕。
    public let isActive: Bool

    public init(kind: Kind, percent: Int?, resetsAt: Date?, isActive: Bool) {
        self.kind = kind
        self.percent = percent
        self.resetsAt = resetsAt
        self.isActive = isActive
    }
}

/// 一次詢問為什麼沒拿到報表。「沒有量表」（空陣列）**不在這裡**，那是成功。
public enum UsageReportFailure: Error, Equatable, Sendable {
    /// 找不到 `claude` 執行檔。
    case notInstalled
    case launchFailed
    case timedOut
    /// nil ＝ 收不掉，沒有離開碼。
    case exited(Int32?)
    /// 輸出裡沒有帶 `usage_report` 的那一行（API key 登入、舊版本〔文件說〕）。
    case noReport
    /// 有解不開的行，而且沒有找到報表。
    case badJSON
    /// 有報表，但 `rate_limits`／`limits` 是 null 或形狀不對。
    case noLimits
}

/// 一個帳號的額度報表：伺服器給的列，照伺服器的順序。
///
/// ⚠️ 〔文件說〕這個型別是 experimental，形狀可能改。
/// ⚠️ 解析不看時間：`resetsAt` 已經過去的列照樣留著，畫之前要自己過 `WindowExpiry`。
public struct UsageReport: Equatable, Sendable {
    public let rows: [UsageReportRow]

    public init(rows: [UsageReportRow]) { self.rows = rows }

    /// `--output-format stream-json` 的整份 stdout：一行一個 JSON。
    public static func parse(_ data: Data) -> Result<UsageReport, UsageReportFailure> {
        var sawBadLine = false
        for line in data.split(separator: UInt8(ascii: "\n")) {
            guard let object = try? JSONSerialization.jsonObject(with: Data(line)) else {
                sawBadLine = true
                continue
            }
            guard let root = object as? [String: Any],
                  root["type"] as? String == "assistant",
                  let report = root["usage_report"] as? [String: Any]
            else { continue }
            guard let limits = (report["rate_limits"] as? [String: Any])?["limits"] as? [Any]
            else { return .failure(.noLimits) }
            return .success(UsageReport(rows: limits.map(row)))
        }
        return .failure(sawBadLine ? .badJSON : .noReport)
    }

    /// 子行程的下場。沒正常結束的不看它印了什麼。
    public static func outcome(_ run: HerdrRun) -> Result<UsageReport, UsageReportFailure> {
        if run.launchFailed { return .failure(.launchFailed) }
        if run.timedOut { return .failure(.timedOut) }
        guard run.exitCode == 0 else { return .failure(.exited(run.exitCode)) }
        return parse(run.stdout)
    }

    private static func row(_ any: Any) -> UsageReportRow {
        let entry = any as? [String: Any] ?? [:]
        let kind: UsageReportRow.Kind
        switch entry["kind"] as? String ?? "" {
        case "session": kind = .fiveHour
        case "weekly_all": kind = .sevenDay
        case "weekly_scoped": kind = .scoped(name: scopeName(entry["scope"]))
        case let other: kind = .unknown(other)
        }
        let resetsAt = (entry["resets_at"] as? String)
            .flatMap { try? ResetTimestamp.parse(.iso8601($0)) }
        return UsageReportRow(kind: kind,
                              percent: percent(entry["percent"]),
                              resetsAt: resetsAt,
                              isActive: entry["is_active"] as? Bool ?? false)
    }

    private static func scopeName(_ scope: Any?) -> String? {
        let scope = scope as? [String: Any]
        return ["model", "surface"].lazy
            .compactMap { (scope?[$0] as? [String: Any])?["display_name"] as? String }
            .first { !$0.isEmpty }
    }

    /// ⚠️ JSON 的 `true` 也是 `NSNumber`，要先擋掉，否則會變成 1%。
    static func percent(_ any: Any?) -> Int? {
        guard let number = any as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID()
        else { return nil }
        let value = number.doubleValue
        guard value.isFinite, value >= 0 else { return nil }
        return Int(min(value, 1000).rounded())
    }
}
