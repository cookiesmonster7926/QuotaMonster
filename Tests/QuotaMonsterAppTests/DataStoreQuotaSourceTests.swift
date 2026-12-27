import Foundation
import Testing
@testable import QuotaMonsterApp
@testable import QuotaMonsterCore

extension DataStoreAccountsTests.World {

    /// 有錨點的狀態列：數字是 `anchorAge` 秒前量的。重置時間以 `base` 起算。
    func anchored(_ id: String, five: Int, seven: Int, anchorAge: TimeInterval,
                  reset5: TimeInterval = 3600, reset7: TimeInterval = 3 * 86400) throws {
        let dir = StatusLineCacheReader.defaultDirectory(home: home)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let t = Int(base.timeIntervalSince1970)
        let json = """
        {"session_id":"\(id)",
         "prompt_cache":{"ttl":"5m","expires_at":\(Int(now.timeIntervalSince1970 - anchorAge) + 300)},
         "rate_limits":{"five_hour":{"used_percentage":\(five),"resets_at":\(t + Int(reset5))},
                        "seven_day":{"used_percentage":\(seven),"resets_at":\(t + Int(reset7))}}}
        """
        let file = dir.appendingPathComponent("\(id).json")
        try Data(json.utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: file.path)
    }

    /// `~/.claude.json` 的快取讀數。
    func claudeJSON(five: Int, seven: Int, fetchedAt: Date) throws {
        let iso = ISO8601DateFormatter()
        let json = """
        {"cachedUsageUtilization":{"fetchedAtMs":\(Int(fetchedAt.timeIntervalSince1970 * 1000)),
         "utilization":{"five_hour":{"utilization":\(five),"resets_at":"\(iso.string(from: base.addingTimeInterval(3600)))"},
         "seven_day":{"utilization":\(seven),"resets_at":"\(iso.string(from: base.addingTimeInterval(3 * 86400)))"}}}}
        """
        try Data(json.utf8).write(to: home.appendingPathComponent(".claude.json"))
    }

    /// 監視器問了、失敗了（沒裝 claude 走的也是這一條）。
    func reportFailed(_ accounts: [ClaudeAccount], _ failure: UsageReportFailure = .notInstalled) {
        var tracker = UsageReportTracker()
        for _ in accounts {
            guard let id = tracker.next(accounts: accounts.map(\.id), now: now) else { continue }
            tracker.finished(id, .failure(failure), now: now)
        }
        monitors.last?.onChange?(found, tracker)
    }

    /// `base` 之後 `seconds` 秒。
    func at(_ seconds: TimeInterval) { now = base.addingTimeInterval(seconds) }
}

/// 額度數字挑哪一邊、歷史記什麼、通知什麼時候記底。全部走 `DataStore.refresh()`。
/// 外部世界沿用 `DataStoreAccountsTests.World`：**不執行 claude**。
@Suite("DataStore —— 額度來源、歷史、通知記底")
@MainActor
struct DataStoreQuotaSourceTests {
    typealias World = DataStoreAccountsTests.World
    typealias Presenter = DataStoreAccountsTests.FakePresenter
    static let s1 = DataStoreAccountsTests.s1
    static let s2 = DataStoreAccountsTests.s2

    private func five(_ store: DataStore) -> [Int?] {
        (store.accountBoard?.accounts ?? []).map { $0.snapshot?.fiveHour?.percent }
    }

    private func start(_ w: World) -> (DataStore, Presenter) {
        let store = w.store()
        let presenter = Presenter()
        store.attach(presenter: presenter)
        store.start()
        return (store, presenter)
    }

    /// 跨過通知的合併視窗。
    private func settle(_ w: World, _ store: DataStore) {
        for _ in 0..<3 {
            w.now = w.now.addingTimeInterval(3)
            store.refresh()
        }
    }

    private func critical(_ account: String?) -> NotificationEvent {
        .quotaTier(QuotaTierAlert(from: .comfortable, to: .critical, account: account))
    }

    // ── 1. 報表自己造成的回寫 ─────────────────────────────────

    @Test("/usage 寫回的 ~/.claude.json 晚 1 秒，不蓋掉報表；歷史三筆都在")
    func writeBackDoesNotShadowReport() throws {
        let w = try World(accounts: 1)
        defer { w.cleanUp() }
        let (store, _) = start(w)
        defer { store.stop() }
        for (i, percent) in [20, 30, 40].enumerated() {
            w.at(Double(i) * 310 + 10)
            w.report([(w.a, percent, 10 + i)], age: 5)
            try w.claudeJSON(five: percent, seven: 10 + i, fetchedAt: w.now.addingTimeInterval(-4))
            store.refresh()
            #expect(store.accountBoard?.accounts.first?.snapshotSource == .report)
            #expect(store.usageSource == nil)
        }
        #expect(w.history() == ["20/10", "30/11", "40/12"])
    }

    @Test("快取只是不參加挑選：比報表新的狀態列照樣贏")
    func newerStatusLineSurvivesShadowedCache() throws {
        let w = try World(accounts: 1)
        defer { w.cleanUp() }
        let store = w.store()
        store.start()
        defer { store.stop() }
        w.at(1000)
        try w.anchored(Self.s1, five: 25, seven: 12, anchorAge: 597)
        try w.claudeJSON(five: 90, seven: 80, fetchedAt: w.now.addingTimeInterval(-596))
        w.report([(w.a, 20, 10)], age: 600)
        store.refresh()
        #expect(five(store) == [25])
        #expect(store.usageSource == .statusLine)
    }

    @Test("使用者自己打了 /usage：比報表晚很多的 ~/.claude.json 照常參加")
    func muchNewerCacheStillCounts() throws {
        let w = try World(accounts: 1)
        defer { w.cleanUp() }
        let store = w.store()
        store.start()
        defer { store.stop() }
        w.at(3100)
        try w.claudeJSON(five: 95, seven: 40, fetchedAt: w.now.addingTimeInterval(-60))
        w.report([(w.a, 20, 10)], age: 3000)
        store.refresh()
        #expect(five(store) == [95])
    }

    @Test("報表超過一小時：~/.claude.json 照舊參加挑選")
    func expiredReportDoesNotShadowCache() throws {
        let w = try World(accounts: 1)
        defer { w.cleanUp() }
        let store = w.store()
        store.start()
        defer { store.stop() }
        w.at(100)
        try w.claudeJSON(five: 33, seven: 22, fetchedAt: w.now.addingTimeInterval(-100))
        w.report([(w.a, 20, 10)], age: 7200)
        store.refresh()
        #expect(five(store) == [33])
        #expect(store.usageSource == .claudeJSON)
    }

    // ── 2. 第二個帳號不見 ─────────────────────────────────────

    @Test("第二個帳號登出：它留下的快取不算到剩下那個頭上")
    func loggedOutAccountNumbersStayOut() throws {
        let w = try World()
        defer { w.cleanUp() }
        try w.session(Self.s1, pid: getpid())
        try w.anchored(Self.s1, five: 20, seven: 10, anchorAge: 900)
        try w.anchored(Self.s2, five: 90, seven: 70, anchorAge: 120, reset5: 5000, reset7: 5 * 86400)
        let (store, presenter) = start(w)
        defer { store.stop() }
        w.report([(w.a, 21, 10), (w.b, 90, 70)], age: 200)
        w.at(3)
        store.refresh()
        #expect(five(store) == [21, 90])
        #expect(w.history() == ["21/10"])

        w.found = [w.a]
        w.at(61)
        store.refresh()
        settle(w, store)
        #expect(five(store) == [21])
        #expect(w.history() == ["21/10"])
        #expect(presenter.events.isEmpty)
        #expect(abs((store.glyph.fiveHourRemaining ?? -1) - 0.79) < 0.001)
    }

    // ── 3. 年紀沒有根據的狀態列 ───────────────────────────────

    @Test("沒有錨點、一直重寫的閒置 session 贏不過沒過期的報表")
    func ungroundedStatusLineDoesNotBeatReport() throws {
        let w = try World(accounts: 1)
        defer { w.cleanUp() }
        try w.session(Self.s1, pid: getpid())
        try w.payload(Self.s1, five: 40, seven: 10, age: 0)
        let (store, _) = start(w)
        defer { store.stop() }
        for (i, percent) in [50, 70, 95].enumerated() {
            w.at(Double(i + 1) * 310)
            w.report([(w.a, percent, 20 + i)], age: 5)
            try w.payload(Self.s1, five: 40, seven: 10, age: 0)
            store.refresh()
            #expect(five(store) == [percent])
        }
        #expect(w.history() == ["50/20", "70/21", "95/22"])
    }

    // ── 4. 第一份報表之前 ─────────────────────────────────────

    @Test("重開 app：第一份報表到之前不寫歷史、不記底；畫面照樣有數字")
    func restartWaitsForFirstReport() throws {
        let w = try World(accounts: 1)
        defer { w.cleanUp() }
        try w.session(Self.s1, pid: getpid())
        try w.anchored(Self.s1, five: 60, seven: 30, anchorAge: 1800)
        do {
            let (store, _) = start(w)
            w.report([(w.a, 85, 45)])
            w.at(3)
            store.refresh()
            store.stop()
        }
        #expect(w.history() == ["85/45"])

        w.at(60)
        try w.anchored(Self.s1, five: 60, seven: 30, anchorAge: 1860)
        let (store, presenter) = start(w)
        defer { store.stop() }
        #expect(five(store) == [60])
        #expect(w.history() == ["85/45"])
        w.at(66)
        w.report([(w.a, 85, 45)])
        store.refresh()
        settle(w, store)
        #expect(five(store) == [85])
        #expect(w.history() == ["85/45"])
        #expect(presenter.events.isEmpty)
    }

    @Test("沒裝 claude：不會有報表了，照手上有的走")
    func notInstalledEndsTheWait() throws {
        let w = try World(accounts: 1)
        defer { w.cleanUp() }
        try w.anchored(Self.s1, five: 40, seven: 11, anchorAge: 10)
        let (store, _) = start(w)
        defer { store.stop() }
        #expect(w.history().isEmpty)
        w.reportFailed([w.a])
        w.at(3)
        store.refresh()
        #expect(w.history() == ["40/11"])
    }

    @Test("剛開機第一次詢問失敗：等 60 秒後的重試，不拿舊讀數記歷史")
    func failureKeepsWaitingForTheRetry() throws {
        let w = try World(accounts: 1)
        defer { w.cleanUp() }
        try w.anchored(Self.s1, five: 40, seven: 11, anchorAge: 600)
        let (store, _) = start(w)
        defer { store.stop() }
        w.reportFailed([w.a], .exited(1))
        w.at(3)
        store.refresh()
        #expect(w.history().isEmpty)
        w.at(66)
        w.report([(w.a, 85, 45)])
        store.refresh()
        #expect(w.history() == ["85/45"])
    }

    /// 每次詢問都逾時，直到第 `successAt` 次。照真的排程走，每 3 秒一拍。
    @Test("第一次詢問逾時：等到重試的結果，歷史不往回掉、不重跳通知", arguments: [1, 2])
    func timeoutWaitsForTheRetry(accounts: Int) throws {
        let w = try World(accounts: accounts)
        defer { w.cleanUp() }
        try w.anchored(Self.s1, five: 60, seven: 30, anchorAge: 1200)
        let (store, presenter) = start(w)
        defer { store.stop() }
        var tracker = UsageReportTracker()
        var asked: [String: Int] = [:]
        var running: (id: String, ends: TimeInterval)?
        for second in stride(from: 0.0, through: 170, by: 1) {
            w.at(second)
            if let r = running, second >= r.ends {
                let row = UsageReportRow(kind: .fiveHour, percent: 92,
                                         resetsAt: w.base.addingTimeInterval(3600), isActive: false)
                let week = UsageReportRow(kind: .sevenDay, percent: 45,
                                          resetsAt: w.base.addingTimeInterval(3 * 86400), isActive: false)
                tracker.finished(r.id, asked[r.id] == 1 ? .failure(.timedOut)
                                    : .success(UsageReport(rows: [row, week])), now: w.now)
                running = nil
            }
            if running == nil, let id = tracker.next(accounts: w.found.map(\.id), now: w.now) {
                asked[id, default: 0] += 1
                running = (id, second + (asked[id] == 1 ? UsageReportCommand.timeout : 5))
            }
            w.monitors.last?.onChange?(w.found, tracker)
            if Int(second) % 3 == 0 { store.refresh() }
        }
        #expect(asked.values.allSatisfy { $0 >= 2 })
        #expect(w.history() == ["92/45"])
        #expect(presenter.events.isEmpty)
    }

    @Test("一直沒有結果：最多等 180 秒")
    func waitIsCapped() throws {
        let w = try World(accounts: 1)
        defer { w.cleanUp() }
        try w.anchored(Self.s1, five: 40, seven: 11, anchorAge: 10)
        let (store, _) = start(w)
        defer { store.stop() }
        w.at(179)
        store.refresh()
        #expect(w.history().isEmpty)
        w.at(180)
        store.refresh()
        #expect(w.history() == ["40/11"])
    }

    @Test("報表關著：start() 那一拍就寫")
    func reportOffStartsAtOnce() throws {
        let w = try World(accounts: 1, usageReport: false)
        defer { w.cleanUp() }
        try w.anchored(Self.s1, five: 40, seven: 11, anchorAge: 10)
        let (store, _) = start(w)
        defer { store.stop() }
        #expect(w.history() == ["40/11"])
    }

    @Test("還在等的時候關掉報表：不再等")
    func turningReportsOffEndsTheWait() throws {
        let w = try World(accounts: 1)
        defer { w.cleanUp() }
        try w.anchored(Self.s1, five: 40, seven: 11, anchorAge: 10)
        let (store, _) = start(w)
        defer { store.stop() }
        #expect(w.history().isEmpty)
        var p = store.preferences
        p.readsUsageReport = false
        store.setPreferences(p)
        #expect(w.history() == ["40/11"])
    }

    @Test("找不到任何帳號：沒有東西可問，不等")
    func noAccountsNoWait() throws {
        let w = try World(accounts: 1)
        defer { w.cleanUp() }
        w.found = []
        try w.anchored(Self.s1, five: 40, seven: 11, anchorAge: 10)
        let (store, _) = start(w)
        defer { store.stop() }
        #expect(w.history() == ["40/11"])
    }

    @Test("兩個帳號各等各的：先回來的先記底，還沒回來的不拿狀態列記底")
    func accountsWaitSeparately() throws {
        let w = try World()
        defer { w.cleanUp() }
        try w.session(Self.s1, pid: getpid())
        try w.session(Self.s2, pid: getppid())
        try w.anchored(Self.s1, five: 20, seven: 10, anchorAge: 600)
        try w.anchored(Self.s2, five: 20, seven: 10, anchorAge: 600)
        let (store, presenter) = start(w)
        defer { store.stop() }
        w.report([(w.a, 20, 10)])
        w.at(3)
        store.refresh()
        #expect(w.history() == ["20/10"])          // A 有結果了，不必等 B
        w.report([(w.a, 90, 10)])
        settle(w, store)
        #expect(presenter.events == [critical("Max")])
        // B 的第一份才回來，它就是 B 的底：不跳通知。
        w.report([(w.a, 90, 10), (w.b, 90, 10)])
        settle(w, store)
        #expect(presenter.events == [critical("Max")])
    }

    // ── 5. 一個窗口往回掉 ─────────────────────────────────────

    @Test("7 天低 1%：那一格記不知道，5 小時照記；兩格都沒長就不寫")
    func rolledBackWindowIsRecordedAsUnknown() throws {
        let w = try World(accounts: 1)
        defer { w.cleanUp() }
        let (store, _) = start(w)
        defer { store.stop() }
        for (i, pair) in [(10, 41), (20, 40), (40, 40), (60, 40), (50, 39), (60, 39), (60, 41)].enumerated() {
            w.at(Double(i) * 300 + 3)
            w.report([(w.a, pair.0, pair.1)])
            store.refresh()
        }
        // history() 把 nil 印成 -1。
        #expect(w.history() == ["10/41", "20/-1", "40/-1", "60/-1"])
        // 累計曲線只用 7 天有數字的點：起點之外沒有 0。
        #expect(store.cumulativePoints?.map(\.percent) == [0, 41, 41])
    }

    // ── 6. 歷史只屬於預設帳號 ─────────────────────────────────

    @Test("預設帳號登出後重開：別的帳號不寫進它的歷史，也不畫圖、不預測")
    func historyBelongsToDefaultAccount() throws {
        let w = try World()
        defer { w.cleanUp() }
        do {
            let (store, _) = start(w)
            w.report([(w.a, 30, 11), (w.b, 77, 66)])
            w.at(3)
            store.refresh()
            store.stop()
        }
        #expect(w.history() == ["30/11"])

        w.found = [w.b]
        w.at(20)
        let (store, _) = start(w)
        defer { store.stop() }
        w.report([(w.b, 77, 66)])
        w.at(23)
        store.refresh()
        #expect(five(store) == [77])                       // 畫面照樣有它的數字
        #expect(w.history() == ["30/11"])
        #expect(store.usage == nil)
        #expect(store.dailyBars == nil)
        #expect(store.cumulativePoints == nil)
        #expect(store.fiveHourOutlook == nil)
        let quota = try #require(store.accountQuota(PanelListState()))
        #expect(!quota.showsHistory)
        #expect(quota.gauges(now: w.now, samples: store.recentSamples).allSatisfy { $0.help.isEmpty })
        #expect(abs((store.glyph.fiveHourRemaining ?? -1) - 0.23) < 0.001)
    }

    // ── 一天的時間軸 ─────────────────────────────────────────

    @Test("開機 → 報表 → 狀態列更新 → 第二帳號登出 → 重開")
    func aDay() throws {
        let w = try World()
        defer { w.cleanUp() }
        try w.session(Self.s1, pid: getpid())
        try w.session(Self.s2, pid: getppid())
        try w.anchored(Self.s1, five: 30, seven: 10, anchorAge: 600)
        try w.anchored(Self.s2, five: 40, seven: 20, anchorAge: 600)

        // 開機：畫面先有狀態列的數字，歷史與通知還沒開始。
        let (first, firstPresenter) = start(w)
        #expect(five(first) == [30, 40])
        #expect(w.history().isEmpty)
        #expect(firstPresenter.events.isEmpty)

        // 兩份報表回來。
        w.at(5)
        w.report([(w.a, 35, 12), (w.b, 50, 25)])
        first.refresh()
        settle(w, first)
        #expect(five(first) == [35, 50])
        #expect(w.history() == ["35/12"])
        #expect(firstPresenter.events.isEmpty)

        // 預設帳號的 session 講了一句話，狀態列比報表新。
        w.at(60)
        try w.anchored(Self.s1, five: 90, seven: 13, anchorAge: 1)
        first.refresh()
        settle(w, first)
        #expect(five(first) == [90, 50])
        #expect(w.history() == ["35/12", "90/13"])
        #expect(firstPresenter.events == [critical("Max")])

        // 第二個帳號登出，它最後那份快取還在。
        w.at(130)
        try w.anchored(Self.s2, five: 99, seven: 80, anchorAge: 1, reset5: 5000, reset7: 5 * 86400)
        try w.endSession(pid: getppid())
        w.found = [w.a]
        first.refresh()
        settle(w, first)
        #expect(five(first) == [90])
        #expect(w.history() == ["35/12", "90/13"])
        #expect(firstPresenter.events == [critical("Max")])
        first.stop()

        // 重開。
        w.at(200)
        let (second, secondPresenter) = start(w)
        defer { second.stop() }
        // ⚠️ 已知限制：這次執行沒看過第二個帳號，它留下的快取會先算在剩下這個頭上，
        // 直到第一份報表回來。歷史與通知那段時間在等，所以不會記下它。
        #expect(five(second) == [99])
        #expect(w.history() == ["35/12", "90/13"])
        w.at(205)
        w.report([(w.a, 91, 14)])
        second.refresh()
        settle(w, second)
        #expect(five(second) == [91])
        #expect(w.history() == ["35/12", "90/13", "91/14"])
        #expect(secondPresenter.events.isEmpty)
    }
}
