import Foundation
import QuotaMonsterCore

/// 額度區在多帳號下要畫的那一份：大欄是誰、畫哪幾格、寫什麼字。
/// 完整版面與簡易版面讀同一個（`DataStore.accountQuota`）。
///
/// 歸戶、挑來源、誰最緊都在 Core 的 `AccountBoard`，這裡只照著排版。
@MainActor
struct AccountQuota {
    struct Gauge: Equatable {
        let kind: UsageReportRow.Kind
        let title: String
        /// nil ＝ 不知道，畫「—」。
        let percent: Int?
        let caption: String
        /// `.help()` 的字；沒有話要說是空字串。
        let help: String
        /// 讀數超過一小時：數字照印、整格調暗。
        let dimmed: Bool
    }

    let board: AccountBoard
    let featured: AccountUsage
    /// 大欄是使用者點過來的。
    let picked: Bool

    var others: [AccountUsage] { board.accounts.filter { $0.id != featured.id } }
    var isMulti: Bool { board.accounts.count > 1 }
    /// 每日圖與預測的資料是歷史帳號的，大欄是別人時不畫。
    var showsHistory: Bool { featured.id == board.historyAccount?.id }

    /// 大欄右上角那句話。面板開著時最緊的可能換人，換了就不再說「目前最緊」。
    var badge: String? {
        guard isMulti else { return nil }
        if picked { return "手動選的" }
        return featured.peakPercent != nil && featured.id == board.tightest.id ? "目前最緊" : nil
    }

    /// 有沒有任何帳號的任何一列有數字。
    var hasRowReading: Bool {
        board.accounts.contains { $0.drawnRows.contains { $0.percent != nil } }
    }

    /// 簡易版面大讀數底下的一行：分模型的列（兩個總量已經是大讀數）。
    struct ScopedReading: Equatable {
        let title: String
        /// nil ＝ 不知道，畫「—」。
        let percent: Int?
        /// 新的讀數不寫。這一列只有報表有，可能比表頭那句舊。
        let age: String?
        let dimmed: Bool
    }

    func scopedReadings(now: Date) -> [ScopedReading] {
        featured.drawnRows.compactMap { row in
            guard case .scoped = row.kind else { return nil }
            return ScopedReading(title: Self.title(row.kind), percent: row.percent,
                                 age: row.percent == nil ? nil : Self.age(row, now: now),
                                 dimmed: row.freshness == .expired)
        }
    }

    // ── 大欄的格子 ─────────────────────────────────────────────

    /// - Parameters:
    ///   - now: 面板這一拍的「現在」。
    ///   - samples: 歷史帳號最近的取樣點，給燒量估計用。
    func gauges(now: Date, samples: [UsageSample]) -> [Gauge] {
        // 展望用大欄自己畫出來的那份讀數算，箭頭與百分比才是同一筆。
        let reading = showsHistory ? featured.snapshot : nil
        let fiveOutlook = reading.flatMap {
            UsageOutlook.fiveHour($0.fiveHour, freshness: $0.freshness,
                                  measuredAt: $0.fetchedAt, now: now, samples: samples)
        }
        let sevenOutlook = reading.flatMap {
            UsageOutlook.sevenDay($0.sevenDay, freshness: $0.freshness, measuredAt: $0.fetchedAt)
        }

        return featured.drawnRows.map { row in
            let countdown = ResetCaption.countdown(resetsAt: row.resetsAt, now: now)
            let caption: String
            var help = ""
            switch row.kind {
            case .fiveHour:
                caption = OutlookCaption.fiveHour(resetText: countdown, outlook: fiveOutlook)
                help = OutlookCaption.evidence(fiveOutlook)
            case .sevenDay:
                if let percent = row.percent, let reset = row.resetsAt, let at = row.measuredAt {
                    let average = UsagePace.dailyAverage(percent: percent, resetsAt: reset,
                                                         windowLength: UsagePace.sevenDay, now: at)
                    caption = OutlookCaption.sevenDay(resetText: Self.weekdayTime.string(from: reset),
                                                      dailyAverage: average, outlook: sevenOutlook)
                } else {
                    caption = " "
                }
                help = OutlookCaption.evidence(sevenOutlook)
            case .scoped, .unknown:
                // 這一列只有報表有，可能比表頭那句舊；舊了就自己寫年齡。
                if row.percent != nil, let age = Self.age(row, now: now) {
                    caption = age
                } else {
                    caption = row.resetsAt.map { Self.weekdayTime.string(from: $0) } ?? " "
                }
            }
            return Gauge(kind: row.kind, title: Self.title(row.kind), percent: row.percent,
                         caption: caption, help: help, dimmed: row.freshness == .expired)
        }
    }

    // ── 字 ─────────────────────────────────────────────────────

    static func title(_ kind: UsageReportRow.Kind) -> String {
        switch kind {
        case .fiveHour:          return "5 小時視窗"
        case .sevenDay:          return "7 天 · 全模型"
        case .scoped(let name):  return "7 天 · \(name?.uppercased() ?? "分模型")"
        case .unknown(let raw):  return raw
        }
    }

    /// 小行用的短名。
    static func shortTitle(_ kind: UsageReportRow.Kind) -> String {
        switch kind {
        case .fiveHour:          return "5 小時"
        case .sevenDay:          return "7 天"
        case .scoped(let name):  return name ?? "分模型"
        case .unknown(let raw):  return raw
        }
    }

    /// 一列讀數的年齡；新的、或根本沒有讀數是 nil。
    static func age(_ row: AccountUsageRow, now: Date) -> String? {
        switch row.freshness {
        case nil, .live:
            return nil
        case .aging(let minutes):
            return "\(minutes) 分鐘前"
        case .expired:
            // 狀態列過期的讀數，`measuredAt` 可能只是檔案寫入時間，不拿它算年紀。
            guard row.source != .statusLine, let at = row.measuredAt else { return "已過期" }
            let seconds = now.timeIntervalSince(at)
            if seconds >= 86400 { return "\(Int(seconds / 86400)) 天前" }
            if seconds >= 3600 { return "\(Int(seconds / 3600)) 小時前" }
            return "已過期"
        }
    }

    /// 小行上的年齡：有數字的列裡最舊的那一個。
    static func lineAge(_ account: AccountUsage, now: Date) -> String? {
        account.drawnRows
            .filter { $0.percent != nil && age($0, now: now) != nil }
            .min { ($0.measuredAt ?? .distantPast) < ($1.measuredAt ?? .distantPast) }
            .flatMap { age($0, now: now) }
    }

    /// 額度區右上角那一句，講的是大欄那個帳號。
    func headerText(now: Date, statusLinePayloadCount: Int) -> String {
        if let snapshot = featured.snapshot {
            let source: UsageSource?
            switch featured.snapshotSource {
            case .statusLine: source = .statusLine
            case .claudeJSON: source = .claudeJSON
            case .report, nil: source = nil
            }
            return UsageSourceCaption.text(usage: snapshot, source: source,
                                           statusLinePayloadCount: statusLinePayloadCount)
        }
        // 兩個總量都沒有數字，但別的列有（例如只有分模型）。
        if featured.drawnRows.contains(where: { $0.percent != nil }) {
            return Self.lineAge(featured, now: now) ?? "剛更新"
        }
        return isMulti ? "無讀數"
            : UsageSourceCaption.text(usage: nil, source: nil,
                                      statusLinePayloadCount: statusLinePayloadCount)
    }

    /// 「週六 下午1:59」。
    ///
    /// ⚠️ 不可以直接用 `Locale.current` 或 `Locale.preferredLanguages.first`。
    /// 這台機器的偏好語言是 `["en-TW", "zh-Hant-TW"]` —— 第一個是英文，
    /// 於是在一整排中文裡冒出一句「Sat 2:00 PM」。
    ///
    /// 這個 app 的介面字串全部是繁體中文（沒有在地化資源），所以日期也用中文，
    /// 但**地區**照使用者的，這樣 12/24 小時制、週起始日這些慣例才是對的。
    static let weekdayTime: DateFormatter = {
        let f = DateFormatter()
        let region = Locale.current.region?.identifier ?? "TW"
        f.locale = Locale(identifier: "zh-Hant-\(region)")
        f.setLocalizedDateFormatFromTemplate("EEE jmm")
        return f
    }()
}

extension DataStore {
    /// nil ＝ 還沒算過第一拍，畫面退回單一讀數的畫法。
    func accountQuota(_ state: PanelListState) -> AccountQuota? {
        guard let board = accountBoard else { return nil }
        let featured = state.featuredAccount(in: board)
        return AccountQuota(board: board, featured: featured, picked: state.pickedByUser)
    }

    /// 用指定的讀數畫那顆標記。選單列的 `glyph` 也走這裡。
    func glyph(for usage: UsageSnapshot?) -> GlyphState {
        GlyphState.from(usage: usage, sessions: sessions, runningAgents: runningAgents,
                        thresholds: quotaThresholds)
            // 勾選的別台電腦有 session 在等你，一樣要亮。
            .adding(blockedSessions: machineBoard.remoteCounts.needsYou)
            // ⚠️ `now` 用 `lastRefresh` 而不是 `Date()` —— 面板那一列也用它，
            // 兩邊必須對著同一個「現在」，否則鮮度線與選單列會各自衰退。
            .with(finishGlow: FinishGlow.menuBar(Array(finishes.values), now: lastRefresh))
    }

    /// 帳號短標。只有兩個以上帳號時才標，判不出帳號的不標。
    func taggingAccounts(_ items: [SessionListItem]) -> [SessionListItem] {
        guard let board = accountBoard, board.accounts.count > 1 else { return items }
        let names = Dictionary(board.accounts.map { ($0.id, $0.name) },
                               uniquingKeysWith: { first, _ in first })
        return items.map { item in
            var item = item
            item.account = sessionAccounts[item.id].flatMap { names[$0] }
            return item
        }
    }
}
