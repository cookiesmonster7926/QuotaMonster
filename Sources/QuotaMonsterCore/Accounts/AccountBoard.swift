import Foundation

/// 所有帳號的額度，一拍一份。「現在」由外面傳進來。
///
/// 每個帳號各自一份，不跨帳號合併（沒有「總和」）。
public struct AccountBoard: Equatable, Sendable {
    /// 預設帳號在前，其餘照資料夾名。永遠至少一個。
    public let accounts: [AccountUsage]

    /// - Parameters:
    ///   - accounts: `ClaudeAccount.discover` 的結果。空的就當成一個沒有資料的預設帳號。
    ///   - sessionDirs: 還活著的 session → 設定目錄。
    ///   - witnessed: `ReadingWitness` 看**全部** payload 的結果。
    ///   - claudeJSON: `~/.claude.json` 的讀數。
    public init(accounts: [ClaudeAccount], sessionDirs: [String: ProcessConfigDir],
                statusLine: [StatusLinePayload], witnessed: [String: Date],
                claudeJSON: UsageSnapshot?, reports: UsageReportTracker,
                nicknames: [String: String], now: Date) {
        let found = accounts.isEmpty
            ? [ClaudeAccount(configDir: nil, accountUUID: nil, planName: nil)]
            : accounts
        let ordered = found.sorted {
            ($0.configDir?.lastPathComponent ?? "") < ($1.configDir?.lastPathComponent ?? "")
        }
        let assigned = AccountUsageAttribution.assign(accounts: ordered, sessionDirs: sessionDirs,
                                                      statusLine: statusLine)
        let names = AccountUsageName.names(for: ordered, nicknames: nicknames)
        self.accounts = zip(ordered, names).map { account, name in
            // `~/.claude.json` 是預設帳號的檔；只有一個帳號時它就是那一個。
            let own = account.configDir == nil || ordered.count == 1 ? claudeJSON : nil
            let selected = UsageSourceSelector.pick(claudeJSON: own,
                                                    statusLine: assigned[account.id] ?? [],
                                                    witnessed: witnessed, now: now)
            return AccountUsage.make(account: account, name: name,
                                     state: reports.state(account.id), selected: selected, now: now)
        }
    }

    /// 用得最兇的那個帳號。平手取順序在前的；全都沒有讀數時是第一個。
    public var tightest: AccountUsage {
        highest(\.peakPercent)
    }

    /// 選單列圖示畫誰。圖示只畫得出 5 小時與 7 天兩條弧，拿分模型列去比，
    /// 會挑到兩條弧都很鬆的帳號。平手與沒有讀數的規則同 `tightest`。
    public var iconAccount: AccountUsage {
        highest { account in
            account.drawnRows
                .filter { ($0.kind == .fiveHour || $0.kind == .sevenDay) && $0.freshness != .expired }
                .compactMap(\.percent).max()
        }
    }

    private func highest(_ percent: (AccountUsage) -> Int?) -> AccountUsage {
        accounts.dropFirst().reduce(accounts[0]) { best, next in
            (percent(next) ?? -1) > (percent(best) ?? -1) ? next : best
        }
    }

    /// 大欄放誰。
    ///
    /// - Parameter pinned: 打開面板那一刻選定的帳號 id。開著的時候換人，
    ///   使用者正在看的那一欄會在手指下移走。
    public func featured(pinned: String?) -> AccountUsage {
        accounts.first { $0.id == pinned } ?? tightest
    }

    /// 歷史、每日圖、預測記的那一個：預設帳號（現有的歷史檔就是它的），沒有就第一個。
    public var historyAccount: AccountUsage {
        accounts.first { $0.account.configDir == nil } ?? accounts[0]
    }
}
