import Testing
import Foundation
@testable import QuotaMonsterCore

@Suite("AccountBoard")
struct AccountBoardTests {

    private let now = Date(timeIntervalSince1970: 1_000_000_000)
    private var reset: Date { now.addingTimeInterval(3600) }

    private let a = ClaudeAccount(configDir: nil, accountUUID: "uuid-a", planName: "Plan A")
    private let b = ClaudeAccount(configDir: URL(fileURLWithPath: "/tmp/qm-home/.claude-acct-b"),
                                  accountUUID: "uuid-b", planName: "Plan B")
    private let dirB = ProcessConfigDir.directory("/tmp/qm-home/.claude-acct-b")

    // MARK: 造資料

    /// `age`：數字是幾秒前量的。nil ＝ 沒有錨點。
    private func payload(_ id: String?, age: TimeInterval? = 10, five: Int? = nil,
                         seven: Int? = nil, resetsAt: Date? = nil) -> StatusLinePayload {
        StatusLinePayload(
            sessionId: id, capturedAt: now.addingTimeInterval(-(age ?? 10)),
            numbersAnchoredAt: age.map { now.addingTimeInterval(-$0) }, fiveHourDropped: false,
            fiveHour: five.map { UsageWindow(percent: $0, resetsAt: resetsAt ?? reset) },
            sevenDay: seven.map { UsageWindow(percent: $0, resetsAt: resetsAt ?? reset) })
    }

    private func row(_ kind: UsageReportRow.Kind, _ percent: Int?,
                     resetsAt: Date? = nil) -> UsageReportRow {
        UsageReportRow(kind: kind, percent: percent, resetsAt: resetsAt ?? reset, isActive: false)
    }

    /// 每個帳號的報表是幾秒前問的、內容是什麼。
    private func tracker(_ entries: [(ClaudeAccount, TimeInterval, [UsageReportRow])])
        -> UsageReportTracker {
        var tracker = UsageReportTracker()
        let ids = entries.map(\.0.id)
        for (account, age, rows) in entries {
            let asked = now.addingTimeInterval(-age)
            let id = tracker.next(accounts: ids, now: asked)
            #expect(id == account.id)
            tracker.finished(account.id, .success(UsageReport(rows: rows)), now: asked)
        }
        return tracker
    }

    private func board(_ accounts: [ClaudeAccount],
                       dirs: [String: ProcessConfigDir] = [:],
                       statusLine: [StatusLinePayload] = [],
                       claudeJSON: UsageSnapshot? = nil,
                       reports: UsageReportTracker = UsageReportTracker(),
                       nicknames: [String: String] = [:]) -> AccountBoard {
        AccountBoard(accounts: accounts, sessionDirs: dirs, statusLine: statusLine,
                     witnessed: [:], claudeJSON: claudeJSON, reports: reports,
                     nicknames: nicknames, now: now)
    }

    private func percents(_ usage: AccountUsage) -> [Int?] { usage.rows.map(\.percent) }
    private func kinds(_ usage: AccountUsage) -> [UsageReportRow.Kind] { usage.rows.map(\.kind) }

    // MARK: 歸戶

    @Test("兩個帳號、同一個重置時間、不同百分比，互不污染")
    func twoAccountsDoNotMix() {
        let out = board([a, b], dirs: ["sa": .default, "sb": .directory("/tmp/qm-home/.claude-acct-b/")],
                        statusLine: [payload("sa", age: 100, five: 10, seven: 11),
                                     payload("sb", age: 5, five: 70, seven: 71)])
        #expect(percents(out.accounts[0]) == [10, 11])
        #expect(percents(out.accounts[1]) == [70, 71])
    }

    @Test("多帳號：unknown、對不到帳號、已結束、沒有 sessionId 的都不歸給任何人")
    func unattributedPayloads() {
        let out = board([a, b],
                        dirs: ["su": .unknown, "so": .directory("/tmp/qm-home/.claude-other")],
                        statusLine: [payload("su", five: 91), payload("so", five: 92),
                                     payload("ended", five: 93), payload(nil, five: 94)])
        #expect(percents(out.accounts[0]) == [nil, nil])
        #expect(percents(out.accounts[1]) == [nil, nil])
        #expect(out.accounts.map(\.snapshot) == [nil, nil])
    }

    @Test("單一帳號：unknown、已結束、沒有 sessionId 的全部歸它")
    func singleAccountTakesEverything() {
        for (id, dirs) in [("su", ["su": ProcessConfigDir.unknown]), ("ended", [:]),
                           (nil, ["sa": .default])] as [(String?, [String: ProcessConfigDir])] {
            let out = board([a], dirs: dirs, statusLine: [payload(id, five: 42)])
            #expect(percents(out.accounts[0]) == [42, nil])
        }
    }

    @Test("單一帳號但有 session 指到別的目錄 → 只歸對得上的")
    func singleAccountWithForeignSession() {
        let out = board([a], dirs: ["sa": .default, "sb": dirB, "su": .unknown],
                        statusLine: [payload("sa", age: 100, five: 10), payload("sb", age: 5, five: 70),
                                     payload("su", age: 1, five: 80)])
        #expect(percents(out.accounts[0]) == [10, nil])
    }

    @Test("唯一的帳號不是預設目錄時，default 的 session 就是別的目錄")
    func soleNonDefaultAccount() {
        let out = board([b], dirs: ["sa": .default],
                        statusLine: [payload("sa", five: 10), payload("ended", five: 20)])
        #expect(percents(out.accounts[0]) == [nil, nil])
    }

    @Test("找不到任何帳號時當成一個預設帳號，讀數照舊出得來")
    func noAccountsFound() {
        let out = board([], statusLine: [payload("ended", five: 33, seven: 44)])
        #expect(out.accounts.count == 1)
        #expect(out.accounts[0].account.configDir == nil)
        #expect(percents(out.accounts[0]) == [33, 44])
    }

    @Test("~/.claude.json 的讀數只給預設帳號")
    func claudeJSONBelongsToDefault() {
        let json = UsageSnapshot(fiveHour: UsageWindow(percent: 55, resetsAt: reset), sevenDay: nil,
                                 perModel: [:], freshness: .live,
                                 fetchedAt: now.addingTimeInterval(-20), hasNoFiveHourWindow: false)
        let out = board([a, b], claudeJSON: json)
        #expect(percents(out.accounts[0]) == [55, nil])
        #expect(percents(out.accounts[1]) == [nil, nil])
        #expect(out.accounts[0].snapshotSource == .claudeJSON)
    }

    // MARK: 列

    @Test("列照報表的順序")
    func reportOrder() {
        let out = board([a], reports: tracker([(a, 10, [row(.sevenDay, 1), row(.scoped(name: "M"), 2),
                                                        row(.fiveHour, 3)])]))
        #expect(kinds(out.accounts[0]) == [.sevenDay, .scoped(name: "M"), .fiveHour])
        #expect(percents(out.accounts[0]) == [1, 2, 3])
    }

    @Test("報表比較新 → 整份用報表")
    func newerReportWins() {
        let out = board([a], statusLine: [payload("s", age: 200, five: 10, seven: 11)],
                        reports: tracker([(a, 20, [row(.fiveHour, 30), row(.sevenDay, 31)])]))
        #expect(percents(out.accounts[0]) == [30, 31])
        #expect(out.accounts[0].rows.map(\.source) == [.report, .report])
        #expect(out.accounts[0].snapshot?.fiveHour?.percent == 30)
        #expect(out.accounts[0].snapshotSource == .report)
    }

    @Test("狀態列比較新 → 總量整份用狀態列；分模型列仍帶報表自己的時間")
    func newerStatusLineWins() {
        let out = board([a], statusLine: [payload("s", age: 20, five: 10, seven: 11)],
                        reports: tracker([(a, 600, [row(.fiveHour, 30), row(.sevenDay, 31),
                                                    row(.scoped(name: "M"), 32)])]))
        let usage = out.accounts[0]
        #expect(percents(usage) == [10, 11, 32])
        #expect(usage.rows.map(\.source) == [.statusLine, .statusLine, .report])
        #expect(usage.rows[2].measuredAt == now.addingTimeInterval(-600))
        #expect(usage.rows[2].freshness == .aging(minutes: 10))
        #expect(usage.rows[0].measuredAt == now.addingTimeInterval(-20))
        #expect(usage.rows[0].freshness == .live)
    }

    @Test("不拼欄位：比較新的那份缺 5 小時，就是不知道，不回頭拿報表的")
    func noSplicing() {
        let out = board([a], statusLine: [payload("s", age: 20, seven: 11)],
                        reports: tracker([(a, 600, [row(.fiveHour, 30), row(.sevenDay, 31)])]))
        #expect(percents(out.accounts[0]) == [nil, 11])
        #expect(out.accounts[0].snapshot?.fiveHour == nil)
        #expect(out.accounts[0].snapshot?.hasNoFiveHourWindow == false)
    }

    @Test("報表說沒有 5 小時窗口 → 沒有那一列，狀態列有也不畫")
    func reportDecidesRows() {
        let out = board([a], statusLine: [payload("s", age: 20, five: 10, seven: 11)],
                        reports: tracker([(a, 600, [row(.sevenDay, 31)])]))
        #expect(kinds(out.accounts[0]) == [.sevenDay])
        #expect(percents(out.accounts[0]) == [11])
        #expect(out.accounts[0].snapshot?.fiveHour == nil)
        #expect(out.accounts[0].snapshot?.hasNoFiveHourWindow == true)
    }

    @Test("報表勝出而沒有 5 小時列 → 快照也說沒有；報表超過一小時就不這樣說")
    func reportWithoutFiveHour() {
        let live = board([a], reports: tracker([(a, 10, [row(.sevenDay, 31)])])).accounts[0]
        #expect(live.snapshot?.hasNoFiveHourWindow == true)
        let stale = board([a], reports: tracker([(a, 7200, [row(.sevenDay, 31)])])).accounts[0]
        #expect(stale.snapshot?.hasNoFiveHourWindow == false)
        #expect(stale.rows.map(\.freshness) == [.expired])
    }

    @Test("只有分模型列的報表：有列、沒有總量")
    func scopedOnly() {
        let out = board([a], statusLine: [payload("s", five: 10)],
                        reports: tracker([(a, 10, [row(.scoped(name: "M"), 8)])])).accounts[0]
        #expect(percents(out) == [8])
        #expect(out.snapshot == nil)
        #expect(out.snapshotSource == nil)
    }

    @Test("沒有報表時退回 QuotaColumn.totals")
    func fallbackRows() {
        let both = board([a], statusLine: [payload("s", five: 10, seven: 11)])
        #expect(kinds(both.accounts[0]) == [.fiveHour, .sevenDay])
        let onlySeven = board([a], statusLine: [payload("s", seven: 11)])
        #expect(kinds(onlySeven.accounts[0]) == [.sevenDay])
        #expect(onlySeven.accounts[0].snapshot?.hasNoFiveHourWindow == true)
        let nothing = board([a])
        #expect(kinds(nothing.accounts[0]) == [.fiveHour, .sevenDay])
        #expect(percents(nothing.accounts[0]) == [nil, nil])
        #expect(nothing.accounts[0].rows.map(\.source) == [nil, nil])
        #expect(nothing.accounts[0].rows.map(\.freshness) == [nil, nil])
    }

    @Test("報表的量表是空的 → 沒有列，也沒有總量")
    func emptyLimits() {
        let out = board([a], statusLine: [payload("s", five: 10)], reports: tracker([(a, 10, [])]))
        #expect(out.accounts[0].rows.isEmpty)
        #expect(out.accounts[0].snapshot == nil)
    }

    @Test("過期的窗口：百分比是不知道，不是舊數字也不是 0")
    func expiredRows() {
        let gone = now.addingTimeInterval(-1)
        let broken = now.addingTimeInterval(WindowExpiry.horizon + 100)
        let out = board([a], reports: tracker([(a, 60, [row(.fiveHour, 88, resetsAt: gone),
                                                        row(.sevenDay, 12),
                                                        row(.scoped(name: "M"), 89, resetsAt: broken)])]))
        #expect(percents(out.accounts[0]) == [nil, 12, nil])
        #expect(out.accounts[0].rows[0].resetsAt == nil)
        #expect(out.accounts[0].snapshot?.fiveHour == nil)
    }

    @Test("狀態列帶著已重置的窗口也一樣不畫")
    func expiredStatusLineWindow() {
        let out = board([a], statusLine: [payload("s", five: 88, resetsAt: now.addingTimeInterval(-1))])
        #expect(percents(out.accounts[0]) == [nil, nil])
        #expect(out.accounts[0].snapshot == nil)
    }

    @Test("年紀不知道的狀態列，檔案再新也贏不過沒過期的報表")
    func expiredReadingCannotBeatLiveReport() {
        let out = board([a], statusLine: [payload("s", age: nil, seven: 11)],
                        reports: tracker([(a, 600, [row(.sevenDay, 31)])]))
        #expect(percents(out.accounts[0]) == [31])
    }

    @Test("報表超過一小時、狀態列沒超過 → 用狀態列")
    func staleReportLoses() {
        let out = board([a], statusLine: [payload("s", age: 1800, seven: 11)],
                        reports: tracker([(a, 7200, [row(.sevenDay, 31)])]))
        #expect(percents(out.accounts[0]) == [11])
    }

    @Test("報表的總量一個數字都沒有時，不可以蓋掉狀態列")
    func emptyNumbersDoNotWin() {
        let out = board([a], statusLine: [payload("s", age: 600, five: 10, seven: 11)],
                        reports: tracker([(a, 10, [row(.fiveHour, nil), row(.sevenDay, nil)])]))
        #expect(percents(out.accounts[0]) == [10, 11])
    }

    @Test("不認得的 kind 留在模型裡，但不畫、不算最緊")
    func unknownKindIsKeptNotDrawn() {
        let out = board([a, b], reports: tracker([
            (a, 20, [row(.sevenDay, 40)]),
            (b, 10, [row(.unknown("future"), 99), row(.sevenDay, 5)]),
        ]))
        #expect(kinds(out.accounts[1]) == [.unknown("future"), .sevenDay])
        #expect(out.accounts[1].drawnRows.map(\.kind) == [.sevenDay])
        #expect(out.tightest.id == a.id)
    }

    @Test("兩個帳號的報表各歸各的，失敗原因也是")
    func reportsAndFailuresPerAccount() {
        var reports = UsageReportTracker()
        _ = reports.next(accounts: [a.id, b.id], now: now)
        reports.finished(a.id, .success(UsageReport(rows: [row(.sevenDay, 7)])), now: now)
        _ = reports.next(accounts: [a.id, b.id], now: now)
        reports.finished(b.id, .failure(.timedOut), now: now)
        let out = board([a, b], reports: reports)
        #expect(percents(out.accounts[0]) == [7])
        #expect(out.accounts.map(\.failure) == [nil, .timedOut])
        #expect(percents(out.accounts[1]) == [nil, nil])
    }

    // MARK: 名稱

    @Test("名稱：暱稱 → 方案 → 目錄名去掉點 → 預設")
    func names() {
        let bare = ClaudeAccount(configDir: nil, accountUUID: nil, planName: nil)
        let bareB = ClaudeAccount(configDir: b.configDir, accountUUID: "uuid-b", planName: nil)
        #expect(board([bare, bareB]).accounts.map(\.name) == ["預設", "claude-acct-b"])
        #expect(board([a, b]).accounts.map(\.name) == ["Plan A", "Plan B"])
        #expect(board([a, b], nicknames: ["default": "甲", ".claude-acct-b": "乙"])
            .accounts.map(\.name) == ["甲", "乙"])
        #expect(board([a, b], nicknames: ["default": "  "]).accounts.map(\.name) == ["Plan A", "Plan B"])
    }

    @Test("兩個帳號同名時都補上目錄名")
    func duplicateNames() {
        let same = ClaudeAccount(configDir: b.configDir, accountUUID: "uuid-b", planName: "Plan A")
        #expect(board([a, same]).accounts.map(\.name) == ["Plan A（預設）", "Plan A（claude-acct-b）"])
        #expect(board([a, b], nicknames: [".claude-acct-b": "Plan A"]).accounts.map(\.name)
                == ["Plan A（預設）", "Plan A（claude-acct-b）"])
    }

    // MARK: 整塊

    @Test("順序固定：預設在前，其餘照目錄名")
    func order() {
        let c = ClaudeAccount(configDir: URL(fileURLWithPath: "/tmp/qm-home/.claude-acct-c"),
                              accountUUID: "uuid-c", planName: "Plan C")
        #expect(board([c, b, a]).accounts.map(\.id) == [a.id, b.id, c.id])
    }

    @Test("最緊的帳號：百分比最高；平手取前面的；沒有讀數取第一個")
    func tightest() {
        #expect(board([a, b]).tightest.id == a.id)
        #expect(board([a, b], reports: tracker([(a, 20, [row(.sevenDay, 40)]),
                                                (b, 10, [row(.sevenDay, 41)])])).tightest.id == b.id)
        #expect(board([a, b], reports: tracker([(a, 20, [row(.sevenDay, 40)]),
                                                (b, 10, [row(.fiveHour, 40)])])).tightest.id == a.id)
        // 分模型列也算。
        #expect(board([a, b], reports: tracker([(a, 20, [row(.sevenDay, 40)]),
                                                (b, 10, [row(.sevenDay, 1),
                                                         row(.scoped(name: "M"), 90)])])).tightest.id == b.id)
        // 一小時前的數字不算。
        #expect(board([a, b], reports: tracker([(a, 20, [row(.sevenDay, 40)]),
                                                (b, 7200, [row(.sevenDay, 99)])])).tightest.id == a.id)
        // 有讀數的贏沒讀數的，即使是 0%。
        #expect(board([a, b], dirs: ["sb": dirB],
                      statusLine: [payload("sb", seven: 0)]).tightest.id == b.id)
    }

    @Test("圖示的帳號只比沒過期的 5 小時與 7 天")
    func iconAccount() {
        // 分模型列讓 a 成為最緊的，但圖示畫不出分模型，所以畫 b。
        let scoped = board([a, b], reports: tracker([
            (a, 20, [row(.fiveHour, 10), row(.sevenDay, 10), row(.scoped(name: "M"), 95)]),
            (b, 10, [row(.fiveHour, 60), row(.sevenDay, 20)])]))
        #expect(scoped.tightest.id == a.id)
        #expect(scoped.iconAccount.id == b.id)
        // 任一個總量窗口高就算。
        #expect(board([a, b], reports: tracker([(a, 20, [row(.fiveHour, 40)]),
                                                (b, 10, [row(.sevenDay, 41)])])).iconAccount.id == b.id)
        #expect(board([a, b], reports: tracker([(a, 20, [row(.sevenDay, 40)]),
                                                (b, 10, [row(.fiveHour, 41)])])).iconAccount.id == b.id)
        // 過期的不算。
        #expect(board([a, b], reports: tracker([(a, 20, [row(.sevenDay, 40)]),
                                                (b, 7200, [row(.sevenDay, 99)])])).iconAccount.id == a.id)
        // 平手取前面的；全都沒讀數取第一個；有讀數的贏沒讀數的。
        #expect(board([a, b], reports: tracker([(a, 20, [row(.sevenDay, 40)]),
                                                (b, 10, [row(.sevenDay, 40)])])).iconAccount.id == a.id)
        #expect(board([a, b]).iconAccount.id == a.id)
        #expect(board([a, b], reports: tracker([(a, 20, [row(.scoped(name: "M"), 90)]),
                                                (b, 10, [row(.sevenDay, 0)])])).iconAccount.id == b.id)
    }

    @Test("大欄照外部選定的帳號；那個帳號不見了才退回最緊的")
    func featured() {
        let out = board([a, b], reports: tracker([(a, 20, [row(.sevenDay, 40)]),
                                                  (b, 10, [row(.sevenDay, 41)])]))
        #expect(out.featured(pinned: a.id).id == a.id)
        #expect(out.featured(pinned: "gone").id == b.id)
        #expect(out.featured(pinned: nil).id == b.id)
    }

    @Test("歷史只記預設帳號，不跟著最緊的換人；預設帳號不在就沒有")
    func historyAccount() {
        let out = board([a, b], reports: tracker([(a, 20, [row(.sevenDay, 4)]),
                                                  (b, 10, [row(.sevenDay, 90)])]))
        #expect(out.tightest.id == b.id)
        #expect(out.historyAccount?.id == a.id)
        let c = ClaudeAccount(configDir: URL(fileURLWithPath: "/tmp/qm-home/.claude-acct-c"),
                              accountUUID: "uuid-c", planName: nil)
        #expect(board([c, b]).historyAccount == nil)
    }
}
