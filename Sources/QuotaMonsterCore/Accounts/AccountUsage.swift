import Foundation

/// 一個帳號的某一列讀數是哪裡來的。
public enum AccountUsageSource: Equatable, Sendable {
    /// 官方 `/usage` 報表。
    case report
    case statusLine
    case claudeJSON

    init(_ source: UsageSource) {
        switch source {
        case .statusLine: self = .statusLine
        case .claudeJSON: self = .claudeJSON
        }
    }
}

/// 畫面上的一列量表。
public struct AccountUsageRow: Equatable, Sendable {
    public let kind: UsageReportRow.Kind
    /// nil ＝ 不知道，不是 0。
    public let percent: Int?
    public let resetsAt: Date?
    /// 這一列是什麼時候的。nil ＝ 沒有任何讀數。
    public let measuredAt: Date?
    public let freshness: Freshness?
    public let source: AccountUsageSource?

    /// 不認得的 kind 留在模型裡，但不畫。
    public var isDrawn: Bool {
        if case .unknown = kind { return false }
        return true
    }
}

/// 一個帳號目前知道的額度。面板、選單列、歷史、通知都讀這一份。
public struct AccountUsage: Equatable, Sendable {
    public let account: ClaudeAccount
    public let name: String
    /// 有報表時照報表的順序；沒有時是 `QuotaColumn.totals`。
    public let rows: [AccountUsageRow]
    /// 兩個總量窗口，整份出自同一個來源。兩個都沒有數字時是 nil。
    /// 列與它永遠一致：沒有那一列的窗口，這裡也沒有。
    public let snapshot: UsageSnapshot?
    public let snapshotSource: AccountUsageSource?
    /// 最近一次問報表失敗的原因。上一次成功的列照樣留著。
    public let failure: UsageReportFailure?

    public var id: String { account.id }
    public var drawnRows: [AccountUsageRow] { rows.filter(\.isDrawn) }

    /// 這個帳號現在最高的百分比；一小時前的數字不算。nil ＝ 沒有讀數。
    public var peakPercent: Int? {
        drawnRows.compactMap { $0.freshness == .expired ? nil : $0.percent }.max()
    }
}

extension AccountUsage {

    /// 報表開著時，歷史與通知記底要等這個帳號的第一份報表；最多等這麼久。
    /// 要蓋過最慢的正常情況：兩個帳號排隊問、第一次都逾時（30 秒），重試各再 30 秒，
    /// 第二個帳號到 155 秒才有結果。
    public static let firstReportWait: TimeInterval = 180

    /// 第一份報表還沒到。在它之前手上只有狀態列與快取，可能比上次記下的舊 ——
    /// 記下去歷史會往回掉，通知會把同一次變差再喊一次。
    ///
    /// 失敗一次照等：剛開機網路常常還沒好，很快會重試；失敗兩次就不等了（下一次要五分鐘）。
    /// 沒裝 `claude` 不會有報表，不等。
    ///
    /// - Parameter since: 從什麼時候開始問報表；nil ＝ 沒在問，不必等。
    public static func awaitsFirstReport(_ state: UsageReportTracker.State?, since: Date?,
                                         now: Date) -> Bool {
        guard let since, now.timeIntervalSince(since) < firstReportWait else { return false }
        return state?.report == nil && state?.failure != .notInstalled && (state?.failures ?? 0) < 2
    }

    /// 報表的兩個總量也是一筆讀數；一個活的數字都沒有的不算（與 `pick` 同一條）。
    static func reportTotals(_ state: UsageReportTracker.State?, now: Date) -> UsageSnapshot? {
        func total(_ kind: UsageReportRow.Kind) -> UsageWindow? {
            guard let row = state?.report?.rows.first(where: { $0.kind == kind }),
                  let percent = row.percent,
                  WindowExpiry.accepts(resetsAt: row.resetsAt, now: now) else { return nil }
            return UsageWindow(percent: percent, resetsAt: row.resetsAt)
        }
        let five = total(.fiveHour)
        let seven = total(.sevenDay)
        guard let readAt = state?.readAt, five != nil || seven != nil else { return nil }
        return UsageSnapshot(fiveHour: five, sevenDay: seven, perModel: [:],
                             freshness: ClaudeJSONUsageReader.freshness(fetchedAt: readAt, now: now),
                             fetchedAt: readAt, hasNoFiveHourWindow: false)
    }

    /// - Parameters:
    ///   - state: 這個帳號的報表狀態。
    ///   - selected: 這個帳號歸戶後 `UsageSourceSelector.pick` 的結果。
    static func make(account: ClaudeAccount, name: String, state: UsageReportTracker.State?,
                     selected: SelectedUsage?, now: Date) -> AccountUsage {
        let report = state?.report
        let readAt = state?.readAt
        let reportFreshness = readAt.map { ClaudeJSONUsageReader.freshness(fetchedAt: $0, now: now) }

        func live(_ window: UsageWindow?) -> UsageWindow? {
            window.flatMap { WindowExpiry.accepts(resetsAt: $0.resetsAt, now: now) ? $0 : nil }
        }
        let fromReport = reportTotals(state, now: now)

        // 整份取一邊。比法與 `UsageSourceSelector.pick` 挑兩個來源時相同：
        // 過期的贏不過沒過期的，同級比誰新。多一條：年紀沒有根據的贏不過沒過期的報表。
        var pickedWins = false
        if let selected {
            let picked = selected.snapshot
            if let fromReport {
                let expired = picked.freshness == .expired
                let reportExpired = fromReport.freshness == .expired
                pickedWins = expired == reportExpired
                    ? picked.fetchedAt > fromReport.fetchedAt
                    : !expired
                if !selected.grounded, !reportExpired { pickedWins = false }
            } else {
                pickedWins = true
            }
        }
        let chosen = pickedWins ? selected?.snapshot : fromReport
        let chosenSource = pickedWins
            ? selected.map { AccountUsageSource($0.source) }
            : fromReport.map { _ in .report }

        // 有哪幾列：報表說了算；沒有報表才退回 `QuotaColumn.totals`。
        let listed: [UsageReportRow.Kind] = report?.rows.map(\.kind)
            ?? QuotaColumn.totals(for: chosen).map { $0 == .fiveHour ? .fiveHour : .sevenDay }

        let rows: [AccountUsageRow] = listed.enumerated().map { index, kind in
            let isTotal = kind == .fiveHour || kind == .sevenDay
            if isTotal, pickedWins || report == nil {
                let value = live(kind == .fiveHour ? chosen?.fiveHour : chosen?.sevenDay)
                return AccountUsageRow(kind: kind, percent: value?.percent, resetsAt: value?.resetsAt,
                                       measuredAt: chosen?.fetchedAt, freshness: chosen?.freshness,
                                       source: chosenSource)
            }
            // 走到這裡一定有報表，`listed` 就是它的列。
            let row = report!.rows[index]
            let accepted = WindowExpiry.accepts(resetsAt: row.resetsAt, now: now)
            return AccountUsageRow(kind: kind, percent: accepted ? row.percent : nil,
                                   resetsAt: accepted ? row.resetsAt : nil,
                                   measuredAt: readAt, freshness: reportFreshness, source: .report)
        }

        let five = listed.contains(.fiveHour) ? live(chosen?.fiveHour) : nil
        let seven = listed.contains(.sevenDay) ? live(chosen?.sevenDay) : nil
        var snapshot: UsageSnapshot?
        if let chosen, five != nil || seven != nil {
            // 沒有報表時沿用挑選器的判定；有報表時由它的列決定。
            let noFive = report == nil
                ? chosen.hasNoFiveHourWindow
                : !listed.contains(.fiveHour) && chosen.freshness != .expired
            snapshot = UsageSnapshot(fiveHour: five, sevenDay: seven, perModel: [:],
                                     freshness: chosen.freshness, fetchedAt: chosen.fetchedAt,
                                     hasNoFiveHourWindow: noFive)
        }

        return AccountUsage(account: account, name: name, rows: rows, snapshot: snapshot,
                            snapshotSource: snapshot == nil ? nil : chosenSource,
                            failure: state?.failure)
    }
}
