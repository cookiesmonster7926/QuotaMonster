import AppKit
import SwiftUI
import Testing
@testable import QuotaMonsterApp
@testable import QuotaMonsterCore

/// 多帳號面板的幾條接線：簡易版的分模型行、圖示選哪個帳號、三格對齊、
/// 安裝提示、`--with-usage-report`。帳號、數字、時間全部是編的。
@Suite("面板 — 多帳號修正")
@MainActor
struct PanelFixesTests {

    let now = Date()
    let pixel = PanelQuotaWiringTests()

    // ── 造資料 ─────────────────────────────────────────────────

    func row(_ kind: UsageReportRow.Kind, _ percent: Int?) -> UsageReportRow {
        DemoAccounts.row(kind, percent, resetsIn: 2 * 3600 + 30, now: now)
    }

    func board(_ rows: [UsageReportRow], age: TimeInterval = 10) -> AccountBoard {
        DemoAccounts.board([DemoAccounts.Spec(folder: nil, plan: "Plan A", age: age, rows: rows)],
                           now: now)
    }

    var totals: [UsageReportRow] { [row(.fiveHour, 40), row(.sevenDay, 20)] }
    var fable: UsageReportRow { row(.scoped(name: "Fable"), 61) }

    /// - Parameter teeWritten: 快取目錄裡有 payload（於是永遠不出現安裝提示，當對照用）。
    func store(_ board: AccountBoard, style: PanelStyle = .full, reportOn: Bool = true,
               teeWritten: Bool = false) -> DataStore {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-fix-\(UUID().uuidString)")
        let store = DataStore(home: home)
        var p = store.preferences
        p.panelStyle = style
        p.readsUsageReport = reportOn
        store.setPreferences(p, persist: false)
        store.refresh()
        if teeWritten {
            store.seedSyntheticUsage(UsageSnapshot(
                fiveHour: nil, sevenDay: nil, perModel: [:], freshness: .live, fetchedAt: now,
                hasNoFiveHourWindow: false))
        }
        store.seedSyntheticAccounts(board, sessionAccounts: [:])
        return store
    }

    func full(_ store: DataStore) -> some View {
        PanelView(store: store, listState: PanelListState()).quota.frame(width: 380)
    }

    func simple(_ store: DataStore) -> some View {
        SimplePanelBody(store: store, onDark: true, counts: PanelSections([]),
                        listState: PanelListState(), select: { _ in })
            .frame(width: 380)
    }

    func height(_ view: some View) -> CGFloat {
        NSHostingController(rootView: view).view.fittingSize.height
    }

    /// 簡易版面標記右邊的讀數欄，避開右上角那句年齡。
    func readouts(_ store: DataStore) throws -> Data {
        try pixel.pixels(simple(store).frame(height: 320, alignment: .top),
                         crop: CGRect(x: 164, y: 40, width: 216, height: 200))
    }

    // ── 簡易版面的分模型行 ─────────────────────────────────────

    @Test("分模型行：每個 scoped 列一行；新的不寫年齡、舊的寫、過期調暗")
    func scopedReadings() throws {
        func readings(_ rows: [UsageReportRow], age: TimeInterval = 10) throws
            -> [AccountQuota.ScopedReading] {
            try #require(store(board(rows, age: age)).accountQuota(PanelListState()))
                .scopedReadings(now: now)
        }
        let two = totals + [fable, row(.scoped(name: "Other"), nil), row(.unknown("x"), 99)]
        #expect(try readings(two) == [
            .init(title: "7 天 · FABLE", percent: 61, age: nil, dimmed: false),
            .init(title: "7 天 · OTHER", percent: nil, age: nil, dimmed: false),
        ])
        #expect(try readings(totals).isEmpty)
        #expect(try readings([fable], age: 12 * 60).map(\.age) == ["12 分鐘前"])
        #expect(try readings([fable], age: 3 * 3600 + 60)
            == [.init(title: "7 天 · FABLE", percent: 61, age: "3 小時前", dimmed: true)])
    }

    @Test("簡易版面畫得出分模型行；沒有 scoped 列就不佔高度")
    func theSimplePanelDrawsScopedRows() throws {
        func drawn(_ rows: [UsageReportRow], age: TimeInterval = 10) -> DataStore {
            store(board(rows, age: age), style: .simple)
        }
        let none = height(simple(drawn(totals)))
        let one = height(simple(drawn(totals + [fable])))
        let two = height(simple(drawn(totals + [fable, row(.scoped(name: "Other"), 5)])))
        #expect(one > none + 10)
        #expect(two > one + 10)
        // 不佔高度：跟「還沒有帳號資料」那條舊路一樣高。
        let before = drawn(totals)
        before.seedSyntheticUsage(try #require(before.accountBoard?.accounts[0].snapshot))
        #expect(height(simple(before)) == none)
        // 數字與年齡真的畫出來。
        #expect(!pixel.same(try readouts(drawn(totals + [fable])),
                            try readouts(drawn(totals + [row(.scoped(name: "Fable"), 12)]))))
        // 不放 5 小時那一列：它的註腳帶投射，年齡一變字就跟著變，蓋掉這裡要看的那幾個字。
        let week = [row(.sevenDay, 20), fable]
        #expect(!pixel.same(try readouts(drawn(week, age: 12 * 60)),
                            try readouts(drawn(week, age: 14 * 60))))
    }

    // ── 選單列圖示 ─────────────────────────────────────────────

    @Test("圖示不挑只有分模型列很高的帳號")
    func theGlyphIgnoresScopedRows() {
        let made = DemoAccounts.board([
            DemoAccounts.Spec(folder: nil, plan: "Plan A",
                              rows: [row(.fiveHour, 10), row(.sevenDay, 10),
                                     row(.scoped(name: "Fable"), 95)]),
            DemoAccounts.Spec(folder: ".claude-b", plan: "Plan B",
                              rows: [row(.fiveHour, 60), row(.sevenDay, 20)]),
        ], now: now)
        let s = store(made)
        #expect(made.tightest.name == "Plan A")
        #expect(abs((s.glyph.fiveHourRemaining ?? -1) - 0.4) < 0.001)
        #expect(abs((s.glyph.sevenDayRemaining ?? -1) - 0.8) < 0.001)
        // 面板大欄仍是最緊的那個。
        #expect(s.accountQuota(PanelListState())?.featured.name == "Plan A")
    }

    // ── 三格對齊 ───────────────────────────────────────────────

    @Test("註腳長到要縮字時，那一格的高度不變")
    func gaugeHeightDoesNotFollowTheCaption() {
        func gauge(_ caption: String) -> CGFloat {
            height(QuotaGauge(title: "7 天 · 全模型", percent: 41, accent: .green, caption: caption)
                .frame(width: 110))
        }
        let short = gauge("週六 下午1:59")
        #expect(gauge("週六 下午1:59 · 均 13%/天 · 照這樣撐不到重置") == short)
        #expect(gauge(" ") == short)
    }

    // ── 安裝提示 ───────────────────────────────────────────────

    enum Version: CaseIterable { case full, simple }

    /// 提示有沒有畫出來：跟「tee 有寫過」的同一份比高度。
    func showsHint(_ version: Version, _ board: AccountBoard, reportOn: Bool) -> Bool {
        let style: PanelStyle = version == .full ? .full : .simple
        func measure(teeWritten: Bool) -> CGFloat {
            let s = store(board, style: style, reportOn: reportOn, teeWritten: teeWritten)
            return version == .full ? height(full(s)) : height(simple(s))
        }
        return measure(teeWritten: false) > measure(teeWritten: true) + 10
    }

    @Test("報表開著：有讀數就不提示（過期的、只有分模型的也算），一個數字都沒有才提示",
          arguments: Version.allCases)
    func theHintFollowsTheReport(_ version: Version) {
        let expired = board(totals, age: 2 * 3600)
        #expect(!showsHint(version, expired, reportOn: true))
        #expect(showsHint(version, expired, reportOn: false))
        #expect(!showsHint(version, board([fable]), reportOn: true))
        #expect(showsHint(version, board([]), reportOn: true))
        // 大欄那個帳號沒有讀數、另一個帳號有（過期的不算最緊，大欄還是第一個）。
        let otherHasIt = DemoAccounts.board([
            DemoAccounts.Spec(folder: nil, plan: "Plan A", rows: []),
            DemoAccounts.Spec(folder: ".claude-b", plan: "Plan B", age: 2 * 3600, rows: [fable]),
        ], now: now)
        #expect(otherHasIt.tightest.name == "Plan A")
        #expect(!showsHint(version, otherHasIt, reportOn: true))
    }

    // ── --with-usage-report ────────────────────────────────────

    final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var ids: [String] = []
        func add(_ id: String) { lock.withLock { ids.append(id) } }
        var all: [String] { lock.withLock { ids } }
    }

    /// 走真的 `UsageReportMonitor`，只換掉找帳號、找執行檔、執行那三件。不啟動任何行程。
    func asking(_ asked: Asked, reportOn: Bool = true) -> (DataStore, URL, [ClaudeAccount]) {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-ask-\(UUID().uuidString)")
        let accounts = [
            ClaudeAccount(configDir: nil, accountUUID: "uuid-a", planName: "Plan A"),
            ClaudeAccount(configDir: home.appendingPathComponent(".claude-acct-b"),
                          accountUUID: "uuid-b", planName: "Plan B"),
        ]
        let store = DataStore(home: home)
        var p = store.preferences
        p.readsUsageReport = reportOn
        store.setPreferences(p, persist: false)
        store.discoverAccounts = { _ in accounts }
        let report = UsageReport(rows: [row(.fiveHour, 33), row(.sevenDay, 22)])
        store.makeUsageReportMonitor = { home in
            UsageReportMonitor(home: home, discover: { _ in accounts },
                               find: { _ in URL(fileURLWithPath: "/nonexistent/claude") },
                               ask: { _, account, _, _ in
                                   asked.add(account.id)
                                   return account.configDir == nil
                                       ? .failure(.timedOut) : .success(report)
                               })
        }
        return (store, home, accounts)
    }

    @Test("--with-usage-report：每個帳號各問一次、畫面拿得到、不寫歷史")
    func oneShotReports() throws {
        let asked = Asked()
        let (store, home, accounts) = asking(asked)
        store.refresh()
        let note = RenderPanel.readUsageReports(store, arguments: ["x", "--with-usage-report"])
        #expect(note != nil)
        #expect(asked.all.sorted() == accounts.map(\.id).sorted())
        let board = try #require(store.accountBoard)
        #expect(board.accounts.map(\.failure) == [.timedOut, nil])
        #expect(board.accounts[1].rows.map(\.percent) == [33, 22])
        // 之後面板的 `.task` 再重讀也留著。
        store.refresh()
        #expect(store.accountBoard?.accounts[1].rows.map(\.percent) == [33, 22])
        #expect(!FileManager.default.fileExists(atPath: UsageHistory.defaultURL(home: home).path))
        #expect(!FileManager.default.fileExists(atPath: WatchLog.defaultURL(home: home).path))
    }

    @Test("沒帶旗標、偏好關掉、或搭配合成帳號：一次都不問")
    func noFlagNoAsking() {
        let asked = Asked()
        let (on, _, _) = asking(asked)
        #expect(RenderPanel.readUsageReports(on, arguments: ["x", "--dark"]) == nil)
        #expect(RenderPanel.readUsageReports(
            on, arguments: ["x", "--with-usage-report", "--demo-accounts", "2"]) != nil)
        let (off, _, _) = asking(asked, reportOn: false)
        #expect(RenderPanel.readUsageReports(off, arguments: ["x", "--with-usage-report"]) != nil)
        #expect(asked.all.isEmpty)
    }
}
