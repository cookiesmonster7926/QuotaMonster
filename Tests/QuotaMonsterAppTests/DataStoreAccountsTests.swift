import Foundation
import Testing
@testable import QuotaMonsterApp
@testable import QuotaMonsterCore

/// 多帳號的判斷接到 `DataStore` 上的那幾行。假家目錄、編的帳號與數字；監視器、帳號探索、
/// 行程環境全部換成替身 —— **不執行 claude**。pid 用測試行程與它的父行程（只看它們活著）。
@Suite("DataStore —— 多帳號接線")
@MainActor
struct DataStoreAccountsTests {

    static let s1 = "00000000-0000-0000-0000-00000000a001"
    static let s2 = "00000000-0000-0000-0000-00000000a002"

    final class FakeReports: UsageReportPolling {
        var onChange: (([ClaudeAccount], UsageReportTracker) -> Void)?
        var started = 0
        var stopped = 0
        func start() { started += 1 }
        func stop() { stopped += 1 }
    }

    final class FakePresenter: NotificationPresenting {
        var events: [NotificationEvent] = []
        func present(_ event: NotificationEvent) { events.append(event) }
        func resolve(stillWaiting: Set<String>) {}
    }

    /// 一組假的外部世界：家目錄、時鐘、帳號、監視器。
    @MainActor
    final class World {
        let home: URL
        let base = Date()
        var now: Date
        var monitors: [FakeReports] = []
        var discoveries = 0
        var found: [ClaudeAccount]
        let a = ClaudeAccount(configDir: nil, accountUUID: "uuid-acct-a", planName: "Max")
        let b: ClaudeAccount

        init(accounts: Int = 2, usageReport: Bool? = nil) throws {
            home = FileManager.default.temporaryDirectory
                .appendingPathComponent("qm-accounts-\(UUID().uuidString)")
            now = base
            b = ClaudeAccount(configDir: home.appendingPathComponent(".claude-b"),
                              accountUUID: "uuid-acct-b", planName: "Pro")
            found = []
            found = accounts == 2 ? [a, b] : [a]
            var p = Preferences.empty
            p.checksForUpdates = false          // `start()` 不可以在測試裡連網
            p.readsRexStatus = false
            p.readsUsageReport = usageReport
            #expect(Preferences.save(p, to: Preferences.defaultURL(home: home)))
        }

        func cleanUp() { try? FileManager.default.removeItem(at: home) }

        func store() -> DataStore {
            let s = DataStore(home: home)
            s.clock = { [unowned self] in now }
            s.makeUsageReportMonitor = { [unowned self] _ in
                let m = FakeReports()
                monitors.append(m)
                return m
            }
            s.discoverAccounts = { [unowned self] _ in
                discoveries += 1
                return found
            }
            let other = b.configDir!.path
            let first = getpid()
            s.accountResolver = SessionAccountResolver(configDirOf: {
                $0 == first ? .default : .directory(other)
            })
            return s
        }

        /// 一個活著的 CLI session。
        func session(_ id: String, pid: Int32, entrypoint: String = "cli",
                     cwd: String = "/tmp/fake", status: String = "idle") throws {
            let dir = home.appendingPathComponent(".claude/sessions")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let started = try #require(ProcessLiveness.processStartTime(pid))
            let json = """
            {"pid":\(pid),"sessionId":"\(id)","cwd":"\(cwd)",\
            "startedAt":\(Int(started.timeIntervalSince1970 * 1000)),\
            "status":"\(status)","entrypoint":"\(entrypoint)"}
            """
            try Data(json.utf8).write(to: dir.appendingPathComponent("\(pid).json"))
        }

        func endSession(pid: Int32) throws {
            try FileManager.default.removeItem(
                at: home.appendingPathComponent(".claude/sessions/\(pid).json"))
        }

        func payload(_ id: String, five: Int, seven: Int, age: TimeInterval = 10) throws {
            let dir = StatusLineCacheReader.defaultDirectory(home: home)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let t = Int(base.timeIntervalSince1970)
            let json = """
            {"session_id":"\(id)",
             "rate_limits":{"five_hour":{"used_percentage":\(five),"resets_at":\(t + 3600)},
                            "seven_day":{"used_percentage":\(seven),"resets_at":\(t + 3 * 86400)}}}
            """
            let file = dir.appendingPathComponent("\(id).json")
            try Data(json.utf8).write(to: file)
            try FileManager.default.setAttributes(
                [.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: file.path)
        }

        /// 監視器問到了這些報表（`readAt` ＝ `now - age`）。
        func report(_ rows: [(ClaudeAccount, Int, Int)], age: TimeInterval = 0) {
            var tracker = UsageReportTracker()
            let when = now.addingTimeInterval(-age)
            let t = Double(Int(base.timeIntervalSince1970))
            for _ in rows {
                guard let id = tracker.next(accounts: rows.map(\.0.id), now: when),
                      let row = rows.first(where: { $0.0.id == id }) else { continue }
                tracker.finished(id, .success(UsageReport(rows: [
                    UsageReportRow(kind: .fiveHour, percent: row.1,
                                   resetsAt: Date(timeIntervalSince1970: t + 3600.4),
                                   isActive: false),
                    UsageReportRow(kind: .sevenDay, percent: row.2,
                                   resetsAt: Date(timeIntervalSince1970: t + 3 * 86400 + 0.4),
                                   isActive: false),
                    UsageReportRow(kind: .scoped(name: "Fable"), percent: 7,
                                   resetsAt: Date(timeIntervalSince1970: t + 3 * 86400),
                                   isActive: false),
                ])), now: when)
            }
            monitors.last?.onChange?(found, tracker)
        }

        func history() -> [String] {
            UsageHistory().read(UsageHistory.defaultURL(home: home), now: now)
                .map { "\($0.fiveHour ?? -1)/\($0.sevenDay ?? -1)" }
        }
    }

    // ── 監視器與偏好 ─────────────────────────────────────────

    @Test("沒換掉的時候，工廠建的是真的那一支")
    func defaultFactory() throws {
        let w = try World()
        defer { w.cleanUp() }
        let store = DataStore(home: w.home)
        #expect(store.makeUsageReportMonitor(w.home) is UsageReportMonitor)
    }

    @Test("沒 start() 的 DataStore：refresh、開偏好都不建監視器")
    func notStartedMeansNoMonitor() throws {
        let w = try World(usageReport: false)
        defer { w.cleanUp() }
        let store = w.store()
        store.refresh()
        var p = store.preferences
        p.readsUsageReport = true
        store.setPreferences(p)
        store.refresh()
        #expect(w.monitors.isEmpty)
    }

    @Test("偏好關掉：start() 不建監視器")
    func offAtStart() throws {
        let w = try World(usageReport: false)
        defer { w.cleanUp() }
        let store = w.store()
        store.start()
        defer { store.stop() }
        #expect(w.monitors.isEmpty)
    }

    @Test("跑到一半關掉：立刻停、不再收、報表的列拿掉；再打開建新的；stop() 也停")
    func toggleWhileRunning() throws {
        let w = try World()
        defer { w.cleanUp() }
        let store = w.store()
        store.start()
        defer { store.stop() }
        #expect(w.monitors.map(\.started) == [1])
        w.report([(w.a, 20, 10), (w.b, 30, 15)])
        store.refresh()
        #expect(store.accountBoard?.accounts.first?.rows.count == 3)

        var p = store.preferences
        p.readsUsageReport = false
        store.setPreferences(p)
        #expect(w.monitors.first?.stopped == 1)
        #expect(w.monitors.first?.onChange == nil)
        // 不必等下一拍。
        #expect(store.accountBoard?.accounts.flatMap(\.rows).contains { $0.source == .report } == false)

        p.readsUsageReport = true
        store.setPreferences(p)
        #expect(w.monitors.map(\.started) == [1, 1])
        store.stop()
        #expect(w.monitors.map(\.stopped) == [1, 1])
    }

    @Test("帳號清單 60 秒找一次，不是每一拍")
    func discoveryIsCached() throws {
        let w = try World()
        defer { w.cleanUp() }
        let store = w.store()
        for offset in [0.0, 3, 6, 59] {
            w.now = w.base.addingTimeInterval(offset)
            store.refresh()
        }
        #expect(w.discoveries == 1)
        w.now = w.base.addingTimeInterval(60)
        store.refresh()
        #expect(w.discoveries == 2)
    }

    @Test("沒換掉帳號探索時，讀的是家目錄裡的設定檔")
    func defaultDiscovery() throws {
        let w = try World()
        defer { w.cleanUp() }
        let json = #"{"oauthAccount":{"accountUuid":"uuid-acct-z","planDisplayName":"Plan Z"}}"#
        try Data(json.utf8).write(to: w.home.appendingPathComponent(".claude.json"))
        let store = DataStore(home: w.home)
        store.refresh()
        #expect(store.accountBoard?.accounts.map(\.name) == ["Plan Z"])
    }

    @Test("改暱稱：名字立刻換掉，不跑完整刷新", arguments: [true, false])
    func renamingDoesNotRefresh(running: Bool) throws {
        let w = try World()
        defer { w.cleanUp() }
        try w.session(Self.s1, pid: getpid())
        try w.session(Self.s2, pid: getppid())
        let store = w.store()
        // 每一次完整刷新開頭讀一次時鐘，拿它數。
        var refreshes = 0
        store.clock = { [unowned w] in
            refreshes += 1
            return w.now
        }
        if running { store.start() } else { store.refresh() }
        defer { store.stop() }
        func rowNames() -> [String: String?] {
            Dictionary(uniqueKeysWithValues: store.taggingAccounts(store.sessionListItems)
                .map { ($0.id, $0.account) })
        }
        #expect(rowNames() == [Self.s1: "Max", Self.s2: "Pro"])
        // 完整刷新會重讀註冊表，這一列就沒了。
        try w.endSession(pid: getppid())
        let before = refreshes

        store.setNickname("Desk", key: ".claude-b")
        #expect(refreshes == before)
        #expect(store.sessions.count == 2)
        #expect(store.accountBoard?.accounts.map(\.name) == ["Max", "Desk"])
        #expect(rowNames() == [Self.s1: "Max", Self.s2: "Desk"])
        #expect(Preferences.load(Preferences.defaultURL(home: w.home))?.accountNicknames
                == [".claude-b": "Desk"])

        // 清掉暱稱一樣立刻換回來。
        store.setNickname("", key: ".claude-b")
        #expect(refreshes == before)
        #expect(rowNames() == [Self.s1: "Max", Self.s2: "Pro"])
    }

    // ── 歸屬 ─────────────────────────────────────────────────

    @Test("每一拍寫 sessionAccounts 與 accountBoard；usage 是預設帳號的那一份")
    func sessionsAreAttributed() throws {
        let w = try World()
        defer { w.cleanUp() }
        try w.session(Self.s1, pid: getpid())
        try w.session(Self.s2, pid: getppid())
        try w.payload(Self.s1, five: 30, seven: 11)
        try w.payload(Self.s2, five: 80, seven: 40)
        let store = w.store()
        store.refresh()
        #expect(store.sessionAccounts == [Self.s1: w.a.id, Self.s2: w.b.id])
        #expect(store.accountBoard?.accounts.map { $0.snapshot?.fiveHour?.percent } == [30, 80])
        #expect(store.usage?.fiveHour?.percent == 30)
        #expect(store.usageSource == .statusLine)

        // 活著的 session 才算；結束的那一拍就拿掉。
        try w.endSession(pid: getppid())
        store.refresh()
        #expect(store.sessionAccounts == [Self.s1: w.a.id])
        #expect(store.accountBoard?.accounts.map { $0.snapshot?.fiveHour?.percent } == [30, nil])
    }

    @Test("桌面 App 的 session 不歸給任何帳號，第一拍就是（只有一個帳號也一樣）")
    func desktopSessionsAreNotGuessed() throws {
        let w = try World(accounts: 1)
        defer { w.cleanUp() }
        try w.session(Self.s1, pid: getpid(), entrypoint: "claude-desktop")
        let store = w.store()
        store.refresh()
        #expect(store.sessions.count == 1)
        #expect(store.sessionAccounts.isEmpty)
    }

    /// 工作目錄要照 `DataStore` 拿到的家目錄算，不是使用者的。
    @Test("app 自己問額度的那個 session：不列、不計數、不歸帳號")
    func ownUsageReportSessionIsNotListed() throws {
        let w = try World()
        defer { w.cleanUp() }
        let work = UsageReportCommand.workingDirectory(home: w.home)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        try w.session(Self.s1, pid: getpid(), entrypoint: "sdk-cli",
                      cwd: work.path, status: "waiting")
        try w.session(Self.s2, pid: getppid(), entrypoint: "sdk-cli")
        let store = w.store()
        store.refresh()
        #expect(store.sessions.map(\.session.sessionId) == [Self.s2])
        #expect(store.sessionCounts.needsYou == 0)
        #expect(store.sessionAccounts.keys.sorted() == [Self.s2])
    }

    @Test("行程鏈判出是桌面 App 的（entrypoint 看不出來），帳號歸屬也照它")
    func originReachesAttribution() throws {
        let w = try World(accounts: 1)
        defer { w.cleanUp() }
        try w.session(Self.s1, pid: getpid())
        let store = w.store()
        store.hostEvidence = {
            HostEvidence(entrypoint: $0.entrypoint, hosting: .desktopApp, hasOwningApp: true)
        }
        store.refresh()
        #expect(store.origin(of: Self.s1) == .desktopApp)    // 前提
        #expect(store.sessionAccounts.isEmpty)
    }

    @Test("報表的數字比較新時 usage 用它，而且來源不冒充狀態列")
    func reportBackedUsage() throws {
        let w = try World()
        defer { w.cleanUp() }
        let store = w.store()
        store.start()
        defer { store.stop() }
        w.report([(w.a, 20, 10), (w.b, 30, 15)])
        store.refresh()
        #expect(store.usage?.fiveHour?.percent == 20)
        #expect(store.usage?.sevenDay?.percent == 10)
        #expect(store.usageSource == nil)
    }

    // ── 歷史與圖示 ───────────────────────────────────────────

    @Test("歷史記預設帳號，圖示畫最緊的帳號")
    func historyAndGlyph() throws {
        let w = try World()
        defer { w.cleanUp() }
        let store = w.store()
        store.start()
        defer { store.stop() }
        w.report([(w.a, 30, 10), (w.b, 80, 60)])
        store.refresh()
        #expect(w.history() == ["30/10"])
        #expect(store.usage?.fiveHour?.percent == 30)
        #expect(store.accountBoard?.tightest.id == w.b.id)
        let glyph = store.glyph
        #expect(abs((glyph.fiveHourRemaining ?? -1) - 0.2) < 0.001)
        #expect(abs((glyph.sevenDayRemaining ?? -1) - 0.4) < 0.001)
    }

    @Test("同一個窗口裡往回掉不記；漲過原本的最高值才記")
    func historyIgnoresRollback() throws {
        let w = try World()
        defer { w.cleanUp() }
        try w.session(Self.s1, pid: getpid())
        try w.payload(Self.s1, five: 40, seven: 11)
        let store = w.store()
        store.start()
        defer { store.stop() }
        w.reportFailed([w.a, w.b])                       // 第一次詢問有結果了，歷史才開始寫
        store.refresh()
        #expect(w.history() == ["40/11"])

        // 那個 session 關掉了：退回比較舊的報表。
        w.report([(w.a, 35, 10), (w.b, 1, 1)], age: 100)
        try w.endSession(pid: getpid())
        w.now = w.base.addingTimeInterval(3)
        store.refresh()
        #expect(store.usage?.fiveHour?.percent == 35)    // 前提：真的退回去了
        #expect(w.history() == ["40/11"])

        w.report([(w.a, 45, 12), (w.b, 1, 1)])
        store.refresh()
        #expect(w.history() == ["40/11", "45/12"])
    }

    @Test("預設資料夾換人登入：上一個帳號記過的最高值不擋新帳號")
    func historyWaterIsPerAccount() throws {
        let w = try World(accounts: 1)
        defer { w.cleanUp() }
        try w.payload(Self.s1, five: 40, seven: 11)
        let store = w.store()
        store.start()
        defer { store.stop() }
        w.reportFailed([w.a])
        store.refresh()
        #expect(w.history() == ["40/11"])

        w.found = [ClaudeAccount(configDir: nil, accountUUID: "uuid-acct-c", planName: "Max")]
        w.now = w.base.addingTimeInterval(61)
        try w.payload(Self.s1, five: 5, seven: 2)
        w.reportFailed(w.found)
        store.refresh()
        #expect(store.usage?.fiveHour?.percent == 5)     // 前提：讀到的是新帳號的
        #expect(w.history() == ["40/11", "5/2"])
    }

    @Test("預設帳號的設定檔有一次讀不到：另一個帳號的數字不可以寫進它的歷史")
    func historySurvivesMissingDefaultAccount() throws {
        let w = try World()
        defer { w.cleanUp() }
        try w.session(Self.s1, pid: getpid())
        try w.payload(Self.s1, five: 40, seven: 11)
        let store = w.store()
        store.start()
        defer { store.stop() }
        w.reportFailed([w.a, w.b])
        store.refresh()
        #expect(w.history() == ["40/11"])

        w.report([(w.a, 40, 11), (w.b, 77, 66)])
        w.found = [w.b]
        w.now = w.base.addingTimeInterval(UsageReportMonitor.discoveryInterval + 1)
        store.refresh()
        #expect(w.discoveries == 2)                      // 前提：真的重找過一次
        #expect(w.history() == ["40/11"])
        #expect(store.usage?.sevenDay?.percent == 11)
        #expect(store.sessionAccounts[Self.s1] == w.a.id)
    }

    @Test("~/.claude.json 的讀數不進歷史")
    func claudeJSONIsNotRecorded() throws {
        let w = try World(accounts: 1)
        defer { w.cleanUp() }
        let iso = ISO8601DateFormatter()
        let json = """
        {"cachedUsageUtilization":{"fetchedAtMs":\(Int(w.base.timeIntervalSince1970 * 1000) - 5000),
         "utilization":{"five_hour":{"utilization":30,"resets_at":"\(iso.string(from: w.base.addingTimeInterval(3600)))"}}}}
        """
        try Data(json.utf8).write(to: w.home.appendingPathComponent(".claude.json"))
        let store = w.store()
        store.start()
        defer { store.stop() }
        #expect(store.usageSource == .claudeJSON)        // 前提：這一拍用的真的是它
        #expect(store.usage?.fiveHour?.percent == 30)
        #expect(w.history().isEmpty)
    }

    // ── 通知 ─────────────────────────────────────────────────

    @Test("非預設帳號變差也會通知，事件帶帳號名")
    func notificationsArePerAccount() throws {
        let w = try World()
        defer { w.cleanUp() }
        let store = w.store()
        let presenter = FakePresenter()
        store.attach(presenter: presenter)
        store.start()
        defer { store.stop() }
        w.report([(w.a, 20, 10), (w.b, 20, 10)])
        w.now = w.base.addingTimeInterval(3)
        store.refresh()
        w.report([(w.a, 20, 10), (w.b, 90, 10)])
        for offset in [6.0, 11] {
            w.now = w.base.addingTimeInterval(offset)
            store.refresh()
        }
        #expect(presenter.events == [.quotaTier(
            QuotaTierAlert(from: .comfortable, to: .critical, account: "Pro"))])
    }

    @Test("只有一個帳號：通知不帶帳號名")
    func singleAccountNotificationHasNoName() throws {
        let w = try World(accounts: 1)
        defer { w.cleanUp() }
        let store = w.store()
        let presenter = FakePresenter()
        store.attach(presenter: presenter)
        store.start()
        defer { store.stop() }
        w.report([(w.a, 20, 10)])
        w.now = w.base.addingTimeInterval(3)
        store.refresh()
        w.report([(w.a, 90, 10)])
        for offset in [6.0, 11] {
            w.now = w.base.addingTimeInterval(offset)
            store.refresh()
        }
        #expect(presenter.events == [.quotaTier(
            QuotaTierAlert(from: .comfortable, to: .critical, account: nil))])
    }

    // ── 使用者調的額度門檻 ───────────────────────────────────

    /// 送一份報表、跑到過了合併視窗。
    private func observe(_ w: World, _ store: DataStore, five: Int, at offset: TimeInterval) {
        w.report([(w.a, five, 10)])
        for t in [offset, offset + 5] {
            w.now = w.base.addingTimeInterval(t)
            store.refresh()
        }
    }

    @Test("啟動時通知就照使用者的門檻")
    func savedThresholdsReachNotifications() throws {
        let w = try World(accounts: 1)
        defer { w.cleanUp() }
        var p = try #require(Preferences.load(Preferences.defaultURL(home: w.home)))
        p.quotaCritical = 0.05
        p.quotaTight = 0.3
        #expect(Preferences.save(p, to: Preferences.defaultURL(home: w.home)))
        let store = w.store()
        let presenter = FakePresenter()
        store.attach(presenter: presenter)
        store.start()
        defer { store.stop() }
        observe(w, store, five: 60, at: 3)
        observe(w, store, five: 85, at: 20)
        #expect(presenter.events == [.quotaTier(
            QuotaTierAlert(from: .comfortable, to: .tight, account: nil))])
    }

    @Test("跑到一半改門檻：改這件事本身不響，之後照新的響")
    func changedThresholdsReachNotifications() throws {
        let w = try World(accounts: 1)
        defer { w.cleanUp() }
        let store = w.store()
        let presenter = FakePresenter()
        store.attach(presenter: presenter)
        store.start()
        defer { store.stop() }
        observe(w, store, five: 60, at: 3)

        store.setQuota(critical: 0.45, tight: 0.9)
        observe(w, store, five: 60, at: 20)
        #expect(presenter.events.isEmpty)

        store.setQuota(critical: 0.05, tight: 0.3)
        observe(w, store, five: 60, at: 40)
        observe(w, store, five: 85, at: 60)
        #expect(presenter.events == [.quotaTier(
            QuotaTierAlert(from: .comfortable, to: .tight, account: nil))])
    }

    // ── tooltip ──────────────────────────────────────────────

    private func board(_ w: World, _ accounts: [ClaudeAccount],
                       _ percents: [(Int, Int)]) -> AccountBoard {
        var tracker = UsageReportTracker()
        for _ in percents.indices {
            guard let id = tracker.next(accounts: accounts.prefix(percents.count).map(\.id), now: w.base),
                  let i = accounts.firstIndex(where: { $0.id == id }) else { continue }
            tracker.finished(id, .success(UsageReport(rows: [
                UsageReportRow(kind: .fiveHour, percent: percents[i].0, resetsAt: nil, isActive: false),
                UsageReportRow(kind: .scoped(name: "Fable"), percent: percents[i].1, resetsAt: nil,
                               isActive: false),
            ])), now: w.base)
        }
        return AccountBoard(accounts: accounts, sessionDirs: [:], statusLine: [], witnessed: [:],
                            claudeJSON: nil, reports: tracker, nicknames: [:], now: w.base)
    }

    @Test("兩個以上帳號：tooltip 每個帳號一行，沒讀數的說沒讀數")
    func tooltipListsAccounts() throws {
        let w = try World()
        defer { w.cleanUp() }
        let store = DataStore(home: w.home)
        store.seedSyntheticAccounts(board(w, [w.a, w.b], [(18, 40)]), sessionAccounts: [:])
        let lines = StatusItemController.tooltip(store.glyph, store: store)
            .split(separator: "\n").map(String.init)
        #expect(lines == ["Max：5 小時剩 82% · Fable 剩 60%", "Pro：沒有讀數", "0 隻 agent 在跑"])
    }

    @Test("一個帳號：tooltip 與原本相同")
    func tooltipSingleAccountIsUnchanged() throws {
        let w = try World()
        defer { w.cleanUp() }
        let store = DataStore(home: w.home)
        store.seedSyntheticAccounts(board(w, [w.a], [(18, 40)]), sessionAccounts: [:])
        #expect(StatusItemController.tooltip(store.glyph, store: store)
            == "5 小時剩 82% · 0 隻 agent 在跑")
    }

    @Test("合成的帳號資料不會被下一拍蓋掉，usage 跟著預設帳號")
    func syntheticAccountsSurviveRefresh() throws {
        let w = try World()
        defer { w.cleanUp() }
        let store = w.store()
        let made = board(w, [w.a, w.b], [(18, 40), (90, 1)])
        store.seedSyntheticAccounts(made, sessionAccounts: ["x": w.b.id])
        store.refresh()
        #expect(store.accountBoard == made)
        #expect(store.sessionAccounts == ["x": w.b.id])
        #expect(store.usage?.fiveHour?.percent == 18)
    }

    @Test("合成的額度讀數不會被這台機器的帳號資料蓋住")
    func syntheticUsageDropsBoard() throws {
        let w = try World()
        defer { w.cleanUp() }
        let store = w.store()
        store.refresh()
        #expect(store.accountBoard != nil)
        store.seedSyntheticUsage(UsageSnapshot(
            fiveHour: UsageWindow(percent: 75, resetsAt: nil), sevenDay: nil, perModel: [:],
            freshness: .live, fetchedAt: w.base, hasNoFiveHourWindow: false))
        #expect(store.accountBoard == nil)
        #expect(store.glyph.fiveHourRemaining == 0.25)
    }

    // ── --dump ───────────────────────────────────────────────

    @Test("--dump 的帳號段：每列有數字、來源、年齡；不印 uuid")
    func dumpLines() throws {
        let w = try World()
        defer { w.cleanUp() }
        let made = board(w, [w.a, w.b], [(18, 40)])
        let text = Dump.accountLines(made, now: w.base.addingTimeInterval(90))
            .joined(separator: "\n")
        #expect(text.contains("Max"))
        #expect(text.contains("Pro"))
        #expect(text.contains("5 小時  已用 18%（報表，90 秒前）"))
        #expect(text.contains("Fable  已用 40%（報表，90 秒前）"))
        #expect(text.contains("沒有讀數"))
        #expect(!text.contains("uuid-acct"))
        #expect(Dump.accountLabel(sessionId: "x", board: made, sessionAccounts: ["x": w.b.id]) == "Pro")
        #expect(Dump.accountLabel(sessionId: "y", board: made, sessionAccounts: ["x": w.b.id]) == "不知道")
    }
}
