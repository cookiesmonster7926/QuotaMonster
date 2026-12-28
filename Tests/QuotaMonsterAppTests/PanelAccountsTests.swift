import AppKit
import SwiftUI
import Testing
@testable import QuotaMonsterApp
@testable import QuotaMonsterCore

/// 多帳號額度與 session 帳號標接到畫面上的那幾條線。帳號、數字、時間全部是編的。
@Suite("面板 — 多帳號版面")
@MainActor
struct PanelAccountsTests {

    let now = Date()

    // ── 造資料 ─────────────────────────────────────────────────

    func row(_ kind: UsageReportRow.Kind, _ percent: Int?,
             resetsIn: TimeInterval = 2 * 3600 + 30) -> UsageReportRow {
        DemoAccounts.row(kind, percent, resetsIn: resetsIn, now: now)
    }

    func spec(_ folder: String?, _ plan: String, _ rows: [UsageReportRow],
              age: TimeInterval = 10, failure: UsageReportFailure? = nil) -> DemoAccounts.Spec {
        DemoAccounts.Spec(folder: folder, plan: plan, age: age, rows: rows, failure: failure)
    }

    func board(_ specs: [DemoAccounts.Spec]) -> AccountBoard {
        DemoAccounts.board(specs, now: now)
    }

    /// 三個帳號：第二個最緊。`cPercent` 調高就換第三個最緊。
    func three(cPercent: Int = 4) -> AccountBoard {
        board([spec(nil, "Plan A", [row(.sevenDay, 20)]),
               spec(".claude-b", "Plan B", [row(.fiveHour, 62), row(.sevenDay, 41)]),
               spec(".claude-c", "Plan C", [row(.fiveHour, cPercent), row(.sevenDay, 11)])])
    }

    func store(_ board: AccountBoard, sessions: [String: String] = [:],
               style: PanelStyle = .full) -> DataStore {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-acct-\(UUID().uuidString)")
        let store = DataStore(home: home)
        var p = store.preferences
        p.panelStyle = style
        store.setPreferences(p, persist: false)
        store.refresh()
        store.seedSyntheticUsage(UsageSnapshot(
            fiveHour: nil,
            sevenDay: UsageWindow(percent: 20, resetsAt: now.addingTimeInterval(3 * 86400)),
            perModel: [:], freshness: .live, fetchedAt: now, hasNoFiveHourWindow: true))
        store.seedSyntheticAccounts(board, sessionAccounts: sessions)
        return store
    }

    // ── 畫 ─────────────────────────────────────────────────────

    let pixel = PanelQuotaWiringTests()

    func quota(_ store: DataStore, _ state: PanelListState = PanelListState()) -> some View {
        PanelView(store: store, listState: state).quota.frame(width: 380)
    }

    func height(_ view: some View) -> CGFloat {
        NSHostingController(rootView: view).view.fittingSize.height
    }

    func pixels(_ view: some View, height: CGFloat = 600) throws -> Data {
        try pixel.pixels(view.frame(width: 380, height: height, alignment: .top),
                         crop: CGRect(x: 0, y: 0, width: 380, height: height))
    }

    // ── 燒量取樣點接到大欄 ─────────────────────────────────────

    /// 歷史檔裡有 14 個取樣點的 store；`step` 是 5 小時那一格每 3 分鐘漲多少。
    private func store(fiveHourStep step: Int, style: PanelStyle) throws -> DataStore {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-acct-burn-\(UUID().uuidString)")
        let file = UsageHistory.defaultURL(home: home)
        for i in 0..<14 {
            #expect(UsageHistory().append(try #require(UsageSample(UsageSnapshot(
                fiveHour: UsageWindow(percent: 46 - (13 - i) * step, resetsAt: nil),
                sevenDay: UsageWindow(percent: 11, resetsAt: nil), perModel: [:],
                freshness: .live, fetchedAt: now, hasNoFiveHourWindow: false),
                at: now.addingTimeInterval(Double(i - 13) * 180))), to: file))
        }
        let s = DataStore(home: home)
        var p = s.preferences
        p.panelStyle = style
        s.setPreferences(p, persist: false)
        s.refresh()
        s.seedSyntheticAccounts(board([spec(nil, "Plan A", [row(.fiveHour, 46)])]),
                                sessionAccounts: [:])
        return s
    }

    @Test("兩個版面的 5 小時註腳都拿得到歷史取樣點", arguments: [PanelStyle.full, .simple])
    func burnSamplesReachTheFeaturedColumn(style: PanelStyle) throws {
        let rising = try store(fiveHourStep: 2, style: style)
        let flat = try store(fiveHourStep: 0, style: style)
        // 前提：同一份讀數，只有取樣點讓註腳不同。
        #expect(rising.recentSamples.count == 14)
        func caption(_ s: DataStore) throws -> String {
            try #require(s.accountQuota(PanelListState()))
                .gauges(now: s.lastRefresh, samples: s.recentSamples)[0].caption
        }
        #expect(try caption(rising).hasSuffix("↑"))
        #expect(try !caption(flat).hasSuffix("↑"))

        func drawn(_ s: DataStore) throws -> Data {
            style == .full
                ? try pixels(quota(s), height: 200)
                : try pixels(SimplePanelBody(store: s, onDark: true, counts: PanelSections([]),
                                             listState: PanelListState(), select: { _ in }),
                             height: 260)
        }
        #expect(!pixel.same(try drawn(rising), try drawn(flat)))
    }

    // ── 一個帳號 ───────────────────────────────────────────────

    @Test("欄位照報表的列：沒有 5 小時就沒有那一欄、沒有分模型列就沒有那一欄")
    func columnsFollowTheReportRows() throws {
        let both = store(board([spec(nil, "Plan A", [row(.sevenDay, 20),
                                                     row(.scoped(name: "Fable"), 8)])]))
        let only = store(board([spec(nil, "Plan A", [row(.sevenDay, 20)])]))
        let state = PanelListState()
        let titles = try #require(both.accountQuota(state))
            .gauges(now: now, samples: []).map(\.title)
        #expect(titles == ["7 天 · 全模型", "7 天 · FABLE"])
        #expect(try #require(only.accountQuota(state))
            .gauges(now: now, samples: []).map(\.title) == ["7 天 · 全模型"])
        #expect(!pixel.same(try pixels(quota(both)), try pixels(quota(only))))
    }

    @Test("不認得的列不畫")
    func unknownRowsAreNotDrawn() throws {
        let s = store(board([spec(nil, "Plan A", [row(.unknown("x"), 99), row(.sevenDay, 20)])]))
        let gauges = try #require(s.accountQuota(PanelListState())).gauges(now: now, samples: [])
        #expect(gauges.map(\.percent) == [20])
    }

    @Test("報表沒拿到就說原因；偏好關掉就不說")
    func theFailureIsNamed() throws {
        let fine = store(board([spec(nil, "Plan A", [row(.sevenDay, 20)])]))
        let failed = store(board([spec(nil, "Plan A", [row(.sevenDay, 20)], failure: .timedOut)]))
        #expect(try #require(failed.accountBoard).accounts[0].failure == .timedOut)
        #expect(!pixel.same(try pixels(quota(fine)), try pixels(quota(failed))))
        var p = failed.preferences
        p.readsUsageReport = false
        failed.setPreferences(p, persist: false)
        var q = fine.preferences
        q.readsUsageReport = false
        fine.setPreferences(q, persist: false)
        #expect(pixel.same(try pixels(quota(fine)), try pixels(quota(failed))))
    }

    // ── 大欄 ───────────────────────────────────────────────────

    @Test("面板開著時大欄不跟著最緊的換人；關掉重開才重算")
    func theFeaturedAccountIsPinnedWhileOpen() throws {
        let first = three(), second = three(cPercent: 95)
        let s = store(first)
        let state = PanelListState()
        state.open(with: [])
        let top = try pixels(quota(s, state), height: 110)
        #expect(try #require(s.accountQuota(state)).featured.name == "Plan B")
        #expect(try #require(s.accountQuota(state)).badge == "目前最緊")

        s.seedSyntheticAccounts(second, sessionAccounts: [:])
        let after = try #require(s.accountQuota(state))
        #expect(after.featured.name == "Plan B")
        #expect(after.badge == nil)                         // 已經不是最緊的，不再這樣說
        #expect(after.others.map(\.name) == ["Plan A", "Plan C"])
        // 畫出來的大欄也沒換（裁掉下面的小行；標籤那一角不比）。
        let kept = try pixels(quota(s, state), height: 110)
        state.close()
        state.open(with: [])
        #expect(try #require(s.accountQuota(state)).featured.name == "Plan C")
        let reopened = try pixels(quota(s, state), height: 110)
        #expect(!pixel.same(kept, reopened))
        #expect(!pixel.same(top, reopened))
    }

    @Test("沒有打開過面板（診斷）時每次照當下最緊的")
    func closedPanelFollowsTheTightest() throws {
        let s = store(three())
        let state = PanelListState()
        #expect(try #require(s.accountQuota(state)).featured.name == "Plan B")
        s.seedSyntheticAccounts(three(cPercent: 95), sessionAccounts: [:])
        #expect(try #require(s.accountQuota(state)).featured.name == "Plan C")
    }

    @Test("點過去的人選留著、標成手動；關掉就忘")
    func aPickSticksUntilClosed() throws {
        let board = three()
        let s = store(board)
        let state = PanelListState()
        state.open(with: [])
        state.feature(board.accounts[2].id)
        let picked = try #require(s.accountQuota(state))
        #expect(picked.featured.name == "Plan C")
        #expect(picked.badge == "手動選的")
        state.close()
        state.open(with: [])
        #expect(try #require(s.accountQuota(state)).featured.name == "Plan B")
    }

    // ── 每日圖與預測 ───────────────────────────────────────────

    @Test("每日圖只在大欄是歷史帳號時畫")
    func theChartOnlyBelongsToTheHistoryAccount() {
        let rows = [row(.sevenDay, 20)]
        let board = board([spec(nil, "Plan A", rows), spec(".claude-b", "Plan B", rows)])
        let s = store(board)
        let a = PanelListState(), b = PanelListState()
        a.feature(board.accounts[0].id)
        b.feature(board.accounts[1].id)
        #expect(height(quota(s, a)) - height(quota(s, b)) > 40)
    }

    @Test("預測只在大欄是歷史帳號時寫")
    func theProjectionOnlyBelongsToTheHistoryAccount() throws {
        let rows = [row(.fiveHour, 40), row(.sevenDay, 20, resetsIn: 3 * 86400)]
        let board = board([spec(nil, "Plan A", rows), spec(".claude-b", "Plan B", rows)])
        let s = store(board)
        let state = PanelListState()
        state.feature(board.accounts[0].id)
        let history = try #require(s.accountQuota(state)).gauges(now: now, samples: [])
        #expect(history[0].caption.contains("估"))
        #expect(!history[0].help.isEmpty)
        state.feature(board.accounts[1].id)
        let other = try #require(s.accountQuota(state)).gauges(now: now, samples: [])
        #expect(!other[0].caption.contains("估"))
        #expect(other[0].caption.hasPrefix("剩 "))
        #expect(other[0].help.isEmpty)
    }

    // ── 年齡 ───────────────────────────────────────────────────

    @Test("舊讀數寫年齡、新的不寫；分模型欄舊了自己寫")
    func staleReadingsCarryTheirAge() throws {
        let board = board([spec(nil, "Plan A", [row(.sevenDay, 20)]),
                           spec(".claude-b", "Plan B",
                                [row(.sevenDay, 11), row(.scoped(name: "Fable"), 5)], age: 12 * 60),
                           spec(".claude-c", "Plan C", [row(.sevenDay, 11)], age: 3 * 3600 + 60)])
        #expect(AccountQuota.lineAge(board.accounts[0], now: now) == nil)
        #expect(AccountQuota.lineAge(board.accounts[1], now: now) == "12 分鐘前")
        #expect(AccountQuota.lineAge(board.accounts[2], now: now) == "3 小時前")
        let s = store(board)
        let state = PanelListState()
        state.feature(board.accounts[1].id)
        let gauges = try #require(s.accountQuota(state)).gauges(now: now, samples: [])
        #expect(gauges[1].caption == "12 分鐘前")
        state.feature(board.accounts[2].id)
        #expect(try #require(s.accountQuota(state)).gauges(now: now, samples: [])[0].dimmed)
    }

    // ── 小行點得下去 ───────────────────────────────────────────

    /// 把 view 放進一扇螢幕外的視窗，沿著中線由下往上點，點到 `done` 為止。
    /// x 取中間：小行的名稱與數字之間是空白，整行可點才點得到。
    func clickUpwards(_ view: some View, until done: () -> Bool) {
        let hosting = NSHostingView(rootView: view)
        let size = hosting.fittingSize
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.animationBehavior = .none
        window.orderFrontRegardless()
        defer { window.close() }
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        var y: CGFloat = 4
        while y < size.height, !done() {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: 150, y: y), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                    clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) {
                    window.sendEvent(event)
                }
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            y += 6
        }
    }

    @Test("完整版面：點小行就換到大欄，並叫注入端重算高度")
    func clickingALineSwapsInTheFullPanel() throws {
        let s = store(three())
        let state = PanelListState()
        state.open(with: [])
        final class Seen { var heights = 0 }
        let seen = Seen()
        var panel = PanelView(store: s, listState: state)
        panel.onPanelStyleChange = { seen.heights += 1 }
        #expect(try #require(s.accountQuota(state)).featured.name == "Plan B")
        clickUpwards(panel.quota.frame(width: 380)) {
            s.accountQuota(state)?.featured.name != "Plan B"
        }
        #expect(try #require(s.accountQuota(state)).featured.name != "Plan B")
        #expect(seen.heights == 1)
    }

    @Test("簡易版面：點小行也換得過去")
    func clickingALineSwapsInTheSimplePanel() throws {
        let s = store(three(), style: .simple)
        let state = PanelListState()
        state.open(with: [])
        #expect(try #require(s.accountQuota(state)).featured.name == "Plan B")
        // 整張面板的 `.task` 會重讀；只放簡易版面那一塊。footer 不在裡面。
        clickUpwards(PanelView(store: s, listState: state).simpleContent(
            SessionListModel(store: s, state: state)).frame(width: 380)) {
            s.accountQuota(state)?.featured.name != "Plan B"
        }
        #expect(try #require(s.accountQuota(state)).featured.name != "Plan B")
    }

    @Test("簡易版面：一個帳號與三個帳號畫得不一樣，大欄換人也看得出來")
    func theSimplePanelNamesTheAccounts() throws {
        let board = three()
        let s = store(board, style: .simple)
        func draw(_ index: Int) throws -> Data {
            let state = PanelListState()
            state.feature(board.accounts[index].id)
            return try pixels(PanelView(store: s, listState: state)
                .simpleContent(SessionListModel(store: s, state: state)))
        }
        let first = try draw(1), second = try draw(2)
        #expect(!pixel.same(first, second))
        let one = store(self.board([spec(".claude-b", "Plan B",
                                         [row(.fiveHour, 62), row(.sevenDay, 41)])]), style: .simple)
        let state = PanelListState()
        let single = try pixels(PanelView(store: one, listState: state)
            .simpleContent(SessionListModel(store: one, state: state)))
        #expect(!pixel.same(first, single))
    }

    @Test("簡易版面的大標記畫大欄那個帳號的額度")
    func theBigGlyphFollowsTheFeaturedAccount() throws {
        let board = board([spec(nil, "Plan A", [row(.sevenDay, 5)]),
                           spec(".claude-b", "Plan B", [row(.sevenDay, 90)])])
        let s = store(board, style: .simple)
        func glyph(_ index: Int) throws -> Data {
            let state = PanelListState()
            state.feature(board.accounts[index].id)
            let view = PanelView(store: s, listState: state)
                .simpleContent(SessionListModel(store: s, state: state))
                .frame(width: 380, height: 300, alignment: .top)
            // 只裁左邊那顆標記。
            return try pixel.pixels(view, crop: CGRect(x: 0, y: 34, width: 160, height: 150))
        }
        #expect(!pixel.same(try glyph(0), try glyph(1)))
    }

    // ── session 列的帳號標 ─────────────────────────────────────

    func items(_ s: DataStore) throws -> SessionListModel {
        let state = PanelListState()
        state.synthetic = try #require(DemoSections.items("mixed", now: now))
        return SessionListModel(store: s, state: state)
    }

    @Test("兩個以上帳號時，判得出的列帶帳號名；判不出的、只有一個帳號的不帶")
    func rowsAreTaggedOnlyWhenKnown() throws {
        let board = three()
        let tagged = try items(store(board, sessions: ["demo-1": board.accounts[1].id]))
        #expect(tagged.items[0].account == "Plan B")
        #expect(tagged.items.dropFirst().allSatisfy { $0.account == nil })
        let one = self.board([spec(nil, "Plan A", [row(.sevenDay, 20)])])
        let single = try items(store(one, sessions: ["demo-1": one.accounts[0].id]))
        #expect(single.items.allSatisfy { $0.account == nil })
    }

    /// 比「兩個不同的帳號」而不是「有帳號／沒帳號」：有帳號的列專案名本來就換一套版面，
    /// 拿沒帳號的來比，帳號標整個沒畫像素也一樣不同。
    @Test("帳號標真的畫在列上（展開的列與閒置的精簡列）")
    func theTagIsDrawn() throws {
        let board = three()
        func tagged(_ index: Int) throws -> SessionListModel {
            let all = Dictionary(uniqueKeysWithValues: (1...13).map {
                ("demo-\($0)", board.accounts[index].id)
            })
            return try items(store(board, sessions: all))
        }
        let b = try tagged(1), c = try tagged(2)
        func main(_ m: SessionListModel) -> some View {
            MainSectionsContent(model: m, now: now, contextThresholds: .standard)
        }
        #expect(!pixel.same(try pixels(main(b), height: 500), try pixels(main(c), height: 500)))
        func idle(_ m: SessionListModel) -> some View {
            CompactRowsContent(model: m, area: .idle, now: now)
        }
        #expect(!pixel.same(try pixels(idle(b), height: 200), try pixels(idle(c), height: 200)))
    }

    // ── 名稱、年齡、失敗原因 ───────────────────────────────────

    func simple(_ store: DataStore) -> some View {
        let state = PanelListState()
        return PanelView(store: store, listState: state)
            .simpleContent(SessionListModel(store: store, state: state))
    }

    @Test("其他帳號的小行寫出讀數年齡")
    func theLineWritesItsAge() throws {
        // 兩份只差第二個帳號的年齡（同樣不到過期），大欄固定是第一個。
        func drawn(_ age: TimeInterval) throws -> Data {
            try pixels(quota(store(board([
                spec(nil, "Plan A", [row(.sevenDay, 90)]),
                spec(".claude-b", "Plan B", [row(.sevenDay, 11)], age: age)]))))
        }
        #expect(!pixel.same(try drawn(12 * 60), try drawn(14 * 60)))
    }

    @Test("兩個版面的大欄都標帳號名")
    func theFeaturedAccountIsNamed() throws {
        // 兩份只差大欄那個帳號的名字。
        func named(_ plan: String, style: PanelStyle = .full) -> DataStore {
            store(board([spec(nil, plan, [row(.sevenDay, 90)]),
                         spec(".claude-b", "Plan B", [row(.sevenDay, 11)])]), style: style)
        }
        #expect(!pixel.same(try pixels(quota(named("Plan A"))),
                            try pixels(quota(named("Plan Z")))))
        #expect(!pixel.same(try pixels(simple(named("Plan A", style: .simple))),
                            try pixels(simple(named("Plan Z", style: .simple)))))
    }

    @Test("簡易版面：大欄沒有讀數時說原因")
    func theSimplePanelNamesTheFailure() throws {
        func drawn(_ failure: UsageReportFailure?) throws -> Data {
            try pixels(simple(store(board([spec(nil, "Plan A", [], failure: failure)]),
                                    style: .simple)))
        }
        #expect(!pixel.same(try drawn(nil), try drawn(.timedOut)))
    }

    // ── 偏好 ───────────────────────────────────────────────────

    @Test("偏好寫得進去：報表開關與暱稱")
    func preferencesAreWritten() {
        let s = store(three())
        defer { try? FileManager.default.removeItem(at: Preferences.defaultURL(
            home: FileManager.default.temporaryDirectory)) }
        s.setReadsUsageReport(false)
        #expect(s.preferences.usageReportOn == false)
        s.setNickname("工作 帳號", key: ".claude-b")
        #expect(s.preferences.accountNicknames == [".claude-b": "工作 帳號"])
        s.setNickname("  ", key: ".claude-b")
        #expect(s.preferences.accountNicknames == nil)
    }
}
