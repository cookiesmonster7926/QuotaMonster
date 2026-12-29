import AppKit
import SwiftUI
import Testing
@testable import QuotaMonsterApp
@testable import QuotaMonsterCore

/// 主視窗的接線：監看器（假的讀取、假時鐘、暫存家目錄）→ 模型 → 畫面。資料全部是編的。
///
/// 視窗完全透明、放在螢幕外、不帶到前景；「看不看得到」由替身回答。
@Suite("主視窗 —— 接線", .serialized)
@MainActor
struct MainWindowTests {

    typealias Host = SettingsPageTests.Host

    // ── 替身 ───────────────────────────────────────────────────

    @MainActor
    final class Rig {
        final class Screen { var seen = true; var presented: [NSWindow] = [] }

        /// 2001-09-09 01:46:40 UTC，跟工單測試同一刻。
        nonisolated static let base = Date(timeIntervalSince1970: 1_000_000_000)

        let home: URL
        let clock = Locked(Rig.base)
        let usageCalls = Locked(0)
        /// 只讀帳本的次數（不掃紀錄檔）。
        let loadCalls = Locked(0)
        let boardCalls = Locked(0)
        /// 最舊的在前：(session id, 幾分鐘前)。
        let boardRows = Locked<[(String, Double)]>([("aaa", 5), ("bbb", 50), ("ccc", 90)])
        let boardMissing = Locked(false)
        let held = Locked(false)
        let screen = Screen()
        let feeds: MainFeeds
        let store: DataStore
        let shell: MainShell
        var window: MainWindow { shell.window }

        /// `preferences`：視窗接起來之前就存好的偏好。
        init(preferences: (inout Preferences) -> Void = { _ in }) throws {
            home = try monitorHome()
            let clock = clock, usageCalls = usageCalls, boardCalls = boardCalls
            let boardRows = boardRows, boardMissing = boardMissing, held = held
            let loadCalls = loadCalls
            let grouping = ProjectGroupingSetting()
            let usage = UsageLedgerMonitor<UsageBook>(
                home: home, tick: 600, now: { clock.value },
                update: { _, _ in
                    usageCalls.mutate { $0 += 1 }
                    while held.value { usleep(2_000) }
                    return (Rig.ledger(), TokenUpdateStats())
                },
                fingerprint: { _ in nil },
                load: { _, _ in
                    loadCalls.mutate { $0 += 1 }
                    return Rig.ledger()
                },
                build: MainFeeds.usageBuild(home: home, grouping: grouping))
            let board = BoardMonitor(home: home, tick: 600, now: { clock.value }, read: { _, _ in
                boardCalls.mutate { $0 += 1 }
                let sessions = boardRows.value.map { Rig.session($0.0, ago: $0.1) }
                return boardMissing.value ? (nil, sessions) : (sessions, [])
            })
            feeds = MainFeeds(usage: usage, board: board, homeFolderName: "demo", grouping: grouping,
                              now: { clock.value })
            store = DataStore(home: home)
            var saved = store.preferences
            preferences(&saved)
            store.setPreferences(saved)
            let screen = screen
            let window = MainWindow(store: store, feeds: feeds,
                                    present: { screen.presented.append($0) },
                                    isSeen: { _ in screen.seen }, sounds: { [] })
            shell = MainShell(store: store, feeds: feeds, window: window)
        }

        nonisolated static func session(_ id: String, ago: Double) -> BoardSession {
            let start = base.timeIntervalSince1970 * 1000 - ago * 60_000
            let ticket = BoardTicket(id: "\(id)0", description: "範例工單 \(id)", isUnnamed: false,
                                     type: "general-purpose", model: "claude-sonnet-x",
                                     status: .completed, calls: 10, tokens: 1000, wroteFiles: false,
                                     startMs: start, endMs: start + 120_000)
            return BoardSession(sessionId: id, atMs: base.timeIntervalSince1970 * 1000,
                                project: "demo-\(id)", branch: "feat/sample", callLimit: 60,
                                tokenLimit: 200_000, tickets: [ticket])
        }

        nonisolated static func ledger() -> TokenLedger {
            var ledger = TokenLedger()
            let now = Int64(base.timeIntervalSince1970 * 1000)
            // 不放 /tmp 底下：那一類會被併成「暫存」一個專案。
            // `alpha/sub` 不在 git 裡：依 repo 併進 `alpha`，依資料夾自己一個。
            for (i, cwd) in ["/srv/demo/alpha", "/srv/demo/beta", "/srv/demo/alpha",
                             "/srv/demo/alpha/sub"].enumerated() {
                ledger.add(TokenRecord(messageID: "msg_\(i)", requestID: "req_\(i)",
                                       timestampMillis: now - Int64(i) * 86_400_000 - 1_000,
                                       cwd: cwd, model: "claude-sonnet-demo", isSubagent: false,
                                       counts: TokenCounts(output: 1_000 * (i + 1))))
            }
            return ledger
        }

        /// 開始，等兩邊第一輪都回來。
        func start() async throws {
            shell.start()
            try await idle()
        }

        func idle() async throws {
            try await monitorWait { !feeds.usage.isRunning && !feeds.board.isRunning }
        }

        func advance(_ s: TimeInterval) { clock.mutate { $0 = $0.addingTimeInterval(s) } }

        func open(_ tab: MainTab) async throws -> Host {
            window.show(tab: tab)
            let w = try #require(window.window)
            // 有標題列：`Host` 不會把它 order 到螢幕上，只排版、走可及性樹。
            let host = Host(existing: w)
            try await idle()
            Host.settle()
            return host
        }

        func close() {
            held.mutate { $0 = false }
            ScreenGuard.check()
            window.window?.close()
            feeds.stop()
            try? FileManager.default.removeItem(at: home)
        }

        /// 有沒有人在看用量：沒人看時 100 秒後的一拍不跑（15 分鐘一輪），有人看會跑（60 秒一輪）。
        func usageRunsAfter100Seconds() async throws -> Bool {
            // 先推很遠、跑一拍（快慢節奏都到期），間隔才從「剛剛」算起。
            try await idle()
            advance(1_000)
            feeds.usage.poll()
            try await idle()
            let before = usageCalls.value
            advance(100)
            feeds.usage.poll()
            try await idle()
            return usageCalls.value > before
        }

        /// 工單看板：沒人看 60 秒一輪、有人看 5 秒一輪。
        func boardRunsAfter10Seconds() async throws -> Bool {
            try await idle()
            advance(100)
            feeds.board.poll()
            try await idle()
            let before = boardCalls.value
            advance(10)
            feeds.board.poll()
            try await idle()
            return boardCalls.value > before
        }

        func post(_ name: Notification.Name) {
            NotificationCenter.default.post(name: name, object: window.window)
        }
    }

    static func ids(_ host: Host, _ prefix: String) -> [String] {
        host.ids.filter { $0.hasPrefix(prefix) }
    }

    static func selected(_ host: Host, _ prefix: String) -> [String] {
        host.controls.filter { $0.selected && $0.id.hasPrefix(prefix) }.map(\.id)
    }

    static func spin(_ done: () -> Bool) {
        let began = Date()
        while !done(), Date().timeIntervalSince(began) < 10 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
    }

    static func key(_ window: NSWindow, _ characters: String,
                    _ flags: NSEvent.ModifierFlags = .command) throws -> Bool {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 0))
        return window.performKeyEquivalent(with: event)
    }

    // ── 視窗與分頁 ─────────────────────────────────────────────

    @Test("一扇視窗：標題、樣式、尺寸下限；再開一次是同一扇並切到指定分頁")
    func oneWindow() async throws {
        let rig = try Rig()
        defer { rig.close() }
        try await rig.start()
        let host = try await rig.open(.usage)
        let w = host.window
        #expect(w.title == "QuotaMonster")
        #expect(w.styleMask.isSuperset(of: [.titled, .closable, .miniaturizable, .resizable,
                                            .fullSizeContentView]))
        #expect(w.titleVisibility == .hidden && w.titlebarAppearsTransparent)
        #expect(w.canBecomeKey && w.level == .normal && !w.hidesOnDeactivate)
        #expect(w.contentMinSize == MainWindow.minSize, "\(w.contentMinSize)")
        #expect(rig.screen.presented == [w])
        #expect(!w.isVisible, "放上螢幕只能走 present；建視窗的程式碼自己不可以 order")

        rig.window.show(tab: .tickets)
        try await rig.idle()
        Host.settle()
        #expect(rig.window.window === w)
        #expect(rig.screen.presented == [w, w])
        #expect(rig.window.pages?.tab == .tickets)
        try await monitorWait { Host.settle(); return !Self.ids(host, "tickets.session.").isEmpty }
        #expect(!Self.ids(host, "tickets.session.").isEmpty)
    }

    @Test("分頁列：三顆有標籤與選取狀態，點了換頁")
    func tabs() async throws {
        let rig = try Rig()
        defer { rig.close() }
        try await rig.start()
        let host = try await rig.open(.usage)
        let tabs = host.controls.filter { $0.id.hasPrefix("main.tab.") }
        #expect(tabs.map(\.label) == ["用量", "工單", "設定"])
        #expect(Self.selected(host, "main.tab.") == ["main.tab.usage"])
        #expect(!Self.ids(host, "usage.project.").isEmpty)

        #expect(host.press("main.tab.tickets"))
        try await rig.idle()
        Host.settle()
        #expect(Self.selected(host, "main.tab.") == ["main.tab.tickets"])
        try await monitorWait { Host.settle(); return !Self.ids(host, "tickets.session.").isEmpty }
        #expect(!Self.ids(host, "tickets.session.").isEmpty)
        #expect(Self.ids(host, "usage.").isEmpty, "看不到的分頁要拆掉")

        #expect(host.press("main.tab.settings"))
        #expect(Self.selected(host, "main.tab.") == ["main.tab.settings"])
        #expect(!Self.ids(host, "settings.category.").isEmpty)
        #expect(Self.ids(host, "tickets.").isEmpty)

        #expect(host.press("main.tab.usage"))
        #expect(!Self.ids(host, "usage.project.").isEmpty)
    }

    @Test("⌘1／⌘2／⌘3 換分頁、⌘W 關窗；沒按 ⌘ 的不攔")
    func shortcuts() async throws {
        let rig = try Rig()
        defer { rig.close() }
        try await rig.start()
        let host = try await rig.open(.usage)
        let w = host.window
        for (characters, tab) in [("2", MainTab.tickets), ("3", .settings), ("1", .usage)] {
            #expect(try Self.key(w, characters))
            #expect(rig.window.pages?.tab == tab)
        }
        #expect(try !Self.key(w, "2", []))
        #expect(try !Self.key(w, "w", [.command, .option]))
        #expect(rig.window.window === w)
        #expect(try Self.key(w, "w"))
        #expect(rig.window.window == nil)
    }

    @Test("視窗尺寸：放得下用 1200×724，螢幕小就縮，不小於下限")
    func fitted() {
        #expect(MainWindow.fitted(nil) == NSSize(width: 1200, height: 724))
        #expect(MainWindow.fitted(NSSize(width: 1470, height: 923)) == NSSize(width: 1200, height: 724))
        #expect(MainWindow.fitted(NSSize(width: 1024, height: 640)) == NSSize(width: 1024, height: 640))
        #expect(MainWindow.fitted(NSSize(width: 600, height: 400)) == MainWindow.minSize)
    }

    // ── 入口 ───────────────────────────────────────────────────

    @Test("「更多設定…」開在設定分頁")
    func moreSettings() async throws {
        let rig = try Rig()
        defer { rig.close() }
        try await rig.start()
        var small: [NSWindow] = []
        let preferences = PreferencesWindow(present: { small.append($0) })
        preferences.show(store: rig.store)
        let w = try #require(small.first)
        #expect(!w.isVisible)
        let host = Host(existing: w)
        defer { host.close() }
        #expect(host.press("pref.more"))
        #expect(rig.window.pages?.tab == .settings)
        #expect(rig.screen.presented.count == 1)
    }

    @Test("再打開一次 app 開在用量")
    func reopen() async throws {
        let rig = try Rig()
        defer { rig.close() }
        let app = AppController(launch: { _ in rig.store }, makeShell: { _ in rig.shell },
                                reply: {})
        app.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        try await rig.idle()
        #expect(!app.applicationShouldHandleReopen(NSApplication.shared, hasVisibleWindows: false))
        #expect(rig.window.pages?.tab == .usage)
        rig.window.show(tab: .settings)
        _ = app.applicationShouldHandleReopen(NSApplication.shared, hasVisibleWindows: true)
        #expect(rig.window.pages?.tab == .usage)
        #expect(rig.screen.presented.count == 3)
    }

    // ── 啟動與結束 ─────────────────────────────────────────────

    @Test("啟動時兩個監看器開始跑，結束時停掉")
    func startAndStop() async throws {
        let rig = try Rig()
        defer { rig.close() }
        var replies = 0
        let app = AppController(launch: { _ in rig.store }, makeShell: { _ in rig.shell },
                                reply: { replies += 1 })
        #expect(rig.usageCalls.value == 0)
        app.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        try await rig.idle()
        #expect(rig.usageCalls.value == 1 && rig.boardCalls.value == 1)

        #expect(app.applicationShouldTerminate(NSApplication.shared) == .terminateNow)
        rig.advance(10_000)
        rig.feeds.usage.poll()
        rig.feeds.board.poll()
        try await rig.idle()
        #expect(rig.usageCalls.value == 1 && rig.boardCalls.value == 1, "停掉之後不再跑")
        #expect(replies == 0)
    }

    @Test("讀到一半要結束：先等它收完才放行")
    func terminateWaits() async throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.held.mutate { $0 = true }
        rig.shell.start()
        try await monitorWait { rig.usageCalls.value == 1 }
        var replies = 0
        #expect(rig.shell.terminate(limit: 60) { replies += 1 } == .terminateLater)
        try await Task.sleep(for: .milliseconds(100))
        #expect(replies == 0)
        rig.held.mutate { $0 = false }
        try await monitorWait(10) { replies > 0 }
        #expect(replies == 1)
        #expect(!rig.feeds.usage.isRunning)
    }

    @Test("那一輪卡住也放行：最多等上限那麼久（正式是 3 秒）")
    func terminateGivesUp() async throws {
        #expect(MainShell.terminateLimit == 3)
        let rig = try Rig()
        defer { rig.close() }
        rig.held.mutate { $0 = true }
        rig.shell.start()
        try await monitorWait { rig.usageCalls.value == 1 }
        var replies = 0
        #expect(rig.shell.terminate(limit: 0.3) { replies += 1 } == .terminateLater)
        // 只轉 run loop、不讓出主執行緒：放行要靠 run loop 的計時器，不靠主佇列上的工作。
        Self.spin { replies > 0 }
        #expect(replies == 1)
        #expect(rig.feeds.usage.isRunning, "放行時那一輪還卡著")
        rig.held.mutate { $0 = false }
        try await rig.idle()
        #expect(replies == 1, "之後收完不可以再放行一次")
    }

    // ── 有沒有人在看 ───────────────────────────────────────────

    @Test("用量與工單各自只在自己的分頁看得到時算有人看；關窗後都沒人看")
    func watchFollowsTheTab() async throws {
        let rig = try Rig()
        defer { rig.close() }
        try await rig.start()
        #expect(try await !rig.usageRunsAfter100Seconds())
        #expect(try await !rig.boardRunsAfter10Seconds())

        let host = try await rig.open(.usage)
        #expect(try await rig.usageRunsAfter100Seconds())
        #expect(try await !rig.boardRunsAfter10Seconds())

        host.press("main.tab.tickets")
        #expect(try await !rig.usageRunsAfter100Seconds())
        #expect(try await rig.boardRunsAfter10Seconds())

        host.press("main.tab.settings")
        #expect(try await !rig.usageRunsAfter100Seconds())
        #expect(try await !rig.boardRunsAfter10Seconds())

        rig.window.show(tab: .usage)
        rig.window.window?.close()
        #expect(try await !rig.usageRunsAfter100Seconds())
        rig.window.show(tab: .tickets)
        rig.window.window?.close()
        #expect(try await !rig.boardRunsAfter10Seconds())
    }

    @Test("打開的那一刻立刻要一次")
    func openingAsksAtOnce() async throws {
        let rig = try Rig()
        defer { rig.close() }
        try await rig.start()
        rig.advance(20)
        _ = try await rig.open(.usage)
        #expect(rig.usageCalls.value == 2)
        #expect(rig.boardCalls.value == 1)
        rig.window.show(tab: .tickets)
        try await rig.idle()
        #expect(rig.boardCalls.value == 2)
    }

    @Test("最小化、整扇被蓋住都算沒人看；回來又算", arguments: [
        NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
    ])
    func hidden(name: Notification.Name) async throws {
        let rig = try Rig()
        defer { rig.close() }
        try await rig.start()
        _ = try await rig.open(.usage)
        rig.screen.seen = false
        rig.post(name)
        #expect(try await !rig.usageRunsAfter100Seconds())
        rig.screen.seen = true
        rig.post(name == NSWindow.didMiniaturizeNotification
                 ? NSWindow.didDeminiaturizeNotification : name)
        #expect(try await rig.usageRunsAfter100Seconds())

        rig.window.show(tab: .tickets)
        rig.screen.seen = false
        rig.post(name)
        #expect(try await !rig.boardRunsAfter10Seconds())
    }

    @Test("看得到的判斷：要在畫面上、沒最小化、沒被整扇蓋住")
    func seenRule() {
        #expect(MainWindow.isSeen(visible: true, miniaturized: false, occlusion: .visible))
        #expect(!MainWindow.isSeen(visible: false, miniaturized: false, occlusion: .visible))
        #expect(!MainWindow.isSeen(visible: true, miniaturized: true, occlusion: .visible))
        #expect(!MainWindow.isSeen(visible: true, miniaturized: false, occlusion: []))
    }

    @Test("面板與視窗是 OR：一邊收掉，另一邊還在看")
    func viewersAreCombined() async throws {
        let rig = try Rig()
        defer { rig.close() }
        try await rig.start()
        rig.feeds.setUsageWatched(true, by: .panel)
        rig.feeds.setBoardWatched(true, by: .panel)
        _ = try await rig.open(.usage)
        rig.window.window?.close()
        #expect(try await rig.usageRunsAfter100Seconds())
        #expect(try await rig.boardRunsAfter10Seconds())
        rig.feeds.setUsageWatched(false, by: .panel)
        rig.feeds.setBoardWatched(false, by: .panel)
        #expect(try await !rig.usageRunsAfter100Seconds())
        #expect(try await !rig.boardRunsAfter10Seconds())
    }

    // ── 資料到畫面 ─────────────────────────────────────────────

    @Test("監看器的狀態對到畫面的狀態")
    func statusMapping() {
        typealias State = UsageLedgerState<UsageBook>
        let book = UsageBook(ledger: TokenLedger(), calendar: MainFeeds.calendar(), home: "/tmp/demo",
                             projectID: { $0 })
        let at = Date(timeIntervalSince1970: 0)
        let cases: [(State, UsagePageStatus)] = [
            (.preparing, .preparing),
            (.ready(book, updatedAt: at), .ready),
            (.stale(book, updatedAt: at, .projectsMissing), .logsMissing),
            (.stale(book, updatedAt: nil, .forbiddenLocation), .stale(reason: "帳本位置不對")),
            (.stale(book, updatedAt: at, .io), .stale(reason: "讀寫失敗")),
            (.unavailable(.projectsMissing), .logsMissing),
            (.unavailable(.forbiddenLocation), .unavailable(reason: "帳本位置不對")),
            (.unavailable(.io), .unavailable(reason: "讀寫失敗")),
        ]
        for (state, status) in cases {
            #expect(UsagePageStatus(state) == status)
        }
    }

    @Test("開窗當下就畫手上的結果；之後每次更新都畫，用當下的時間")
    func usageReachesThePage() async throws {
        let rig = try Rig()
        defer { rig.close() }
        try await rig.start()
        rig.screen.seen = false
        rig.window.show(tab: .usage)
        let pages = try #require(rig.window.pages)
        guard case .page(let first, _) = pages.usage.screen else {
            Issue.record("開窗時沒畫：\(pages.usage.screen)")
            return
        }
        #expect(first.projects.map(\.name).sorted() == ["alpha", "beta"])
        #expect(first.today.amount == 1_000)

        let builds = pages.usage.builds
        rig.advance(86_400)
        rig.feeds.usage.poll()
        try await rig.idle()
        // 兩次更新：放了一天先改成舊資料，那一輪回來再畫一次。
        #expect(pages.usage.builds == builds + 2)
        guard case .page(let next, let notice) = pages.usage.screen else { return }
        #expect(notice == nil, "回來之後不再說是舊資料")
        #expect(next.today.amount != first.today.amount, "今天要照新的時間算")
    }

    @Test("切回用量的當下就用現在的時間算，不等下一輪")
    func switchingBackUsesNow() async throws {
        let rig = try Rig()
        defer { rig.close() }
        try await rig.start()
        _ = try await rig.open(.usage)
        let pages = try #require(rig.window.pages)
        rig.window.show(tab: .tickets)
        try await rig.idle()
        // 下一輪卡著：畫面上的變化只能來自切分頁那一下。
        rig.held.mutate { $0 = true }
        let builds = pages.usage.builds
        rig.advance(86_400)
        rig.window.show(tab: .usage)
        // 兩次：放了一天改成舊資料、切分頁。
        #expect(pages.usage.builds == builds + 2)
        guard case .page(let page, let notice) = pages.usage.screen else {
            Issue.record("沒畫：\(pages.usage.screen)")
            return
        }
        #expect(notice == "超過 30 分鐘沒更新，看到的是舊資料。")
        #expect(page.today.amount != 1_000, "昨天的那一筆不可以還算在今天")
    }

    @Test("第一次整理中開窗，結果回來畫上去")
    func usageArrivesLater() async throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.held.mutate { $0 = true }
        rig.shell.start()
        rig.window.show(tab: .usage)
        #expect(rig.window.pages?.usage.screen == .preparing)
        rig.held.mutate { $0 = false }
        try await rig.idle()
        guard case .page? = rig.window.pages?.usage.screen else {
            Issue.record("沒畫上去")
            return
        }
    }

    @Test("工單：沒快照是讀取中、看板沒裝照列舊紀錄、沒有列是還沒有工單")
    func ticketsStates() async throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.window.show(tab: .tickets)
        #expect(rig.window.pages?.boardState == .loading)
        try await rig.start()
        rig.screen.seen = true
        rig.post(NSWindow.didChangeOcclusionStateNotification)
        #expect(rig.window.pages?.boardState == .ready)
        #expect(rig.window.pages?.boardPage?.rows.map(\.id) == ["aaa", "bbb", "ccc"])

        func next() async throws {
            rig.advance(70)
            rig.feeds.board.poll()
            try await rig.idle()
        }
        rig.boardMissing.mutate { $0 = true }
        try await next()
        #expect(rig.window.pages?.boardState == .noBoard)
        #expect(rig.window.pages?.boardPage?.rows.count == 3)

        rig.boardRows.mutate { $0 = [] }
        rig.boardMissing.mutate { $0 = false }
        try await next()
        #expect(rig.window.pages?.boardState == .noTickets)
    }

    @Test("只有工單分頁看得到時才重建 BoardPage")
    func boardPageOnlyWhenSeen() async throws {
        let rig = try Rig()
        defer { rig.close() }
        try await rig.start()
        _ = try await rig.open(.usage)
        let pages = try #require(rig.window.pages)
        func round() async throws {
            rig.advance(70)
            rig.feeds.board.poll()
            try await rig.idle()
        }
        try await round()
        try await round()
        #expect(pages.boardBuilds == 0)

        rig.window.show(tab: .tickets)
        try await rig.idle()
        let opened = pages.boardBuilds
        #expect(opened >= 1)
        try await round()
        #expect(pages.boardBuilds == opened + 1)

        rig.screen.seen = false
        rig.post(NSWindow.didChangeOcclusionStateNotification)
        try await round()
        try await round()
        #expect(pages.boardBuilds == opened + 1)

        // 蓋住的時候整份紀錄丟掉了，畫好的那一頁還在：回來先看到它，讀到再換。
        rig.screen.seen = true
        rig.post(NSWindow.didChangeOcclusionStateNotification)
        #expect(pages.boardState != .loading)
        #expect(pages.boardPage != nil)
        try await rig.idle()
        #expect(pages.boardBuilds == opened + 2, "回到畫面上要重畫")
    }

    // ── 設定頁的「用量」 ───────────────────────────────────────

    static func usagePage(_ rig: Rig) throws -> UsagePage {
        guard case .page(let page, _)? = rig.window.pages?.usage.screen else {
            throw UsageFixture.NotAPage(screen: "\(String(describing: rig.window.pages?.usage.screen))")
        }
        return page
    }

    static func projects(_ rig: Rig) -> [String] {
        ((try? usagePage(rig))?.projects.map(\.name) ?? []).sorted()
    }

    static func tokenTile(_ host: Host) -> String? {
        TicketsPageViewTests.spoken(host)["tickets.tile.tokens"]
    }

    @Test("存好的單位：開窗第一格就是那一套，用量頁與工單頁都是")
    func savedUnitIsUsedFromTheStart() async throws {
        let rig = try Rig { $0.tokenUnit = .kmb }
        defer { rig.close() }
        try await rig.start()
        let host = try await rig.open(.usage)
        #expect(try Self.usagePage(rig).today.value == "1.0K")
        rig.window.show(tab: .tickets)
        try await rig.idle()
        Host.settle()
        #expect(Self.tokenTile(host) == "工單 token，1.0K")
    }

    @Test("在設定頁按一下單位：回到用量頁與工單頁都換了，不掃紀錄也不重讀帳本")
    func changingTheUnitInSettings() async throws {
        let rig = try Rig()
        defer { rig.close() }
        try await rig.start()
        let host = try await rig.open(.usage)
        #expect(try Self.usagePage(rig).today.value == "1,000")
        rig.window.show(tab: .settings)
        Host.settle()
        let scans = rig.usageCalls.value
        #expect(host.press("pref.tokenUnit.next"))
        #expect(rig.store.preferences.tokenUnit == .kmb)
        rig.window.show(tab: .usage)
        try await monitorWait(5) {
            Host.settle()
            return (try? Self.usagePage(rig).today.value) == "1.0K"
        }
        #expect(try Self.usagePage(rig).today.value == "1.0K")
        rig.window.show(tab: .tickets)
        try await rig.idle()
        Host.settle()
        #expect(Self.tokenTile(host) == "工單 token，1.0K")
        #expect(rig.usageCalls.value == scans && rig.loadCalls.value == 0)
    }

    @Test("頁面開著時單位從別處換了：當下跟著換", arguments: [MainTab.usage, .tickets])
    func theOpenPageFollowsTheUnit(tab: MainTab) async throws {
        let rig = try Rig()
        defer { rig.close() }
        try await rig.start()
        let host = try await rig.open(tab)
        func shown() -> String? {
            tab == .usage ? try? Self.usagePage(rig).today.value : Self.tokenTile(host)
        }
        let wan = tab == .usage ? "1,000" : "工單 token，1,000"
        let short = tab == .usage ? "1.0K" : "工單 token，1.0K"
        #expect(shown() == wan)
        for (unit, expected) in [(TokenUnit.kmb, short), (.wanYi, wan), (.kmb, short)] {
            var next = rig.store.preferences
            next.tokenUnit = unit
            rig.store.setPreferences(next)
            try await monitorWait(5) {
                Host.settle()
                return shown() == expected
            }
            #expect(shown() == expected, "\(unit)")
        }
    }

    @Test("在設定頁換歸類：只讀帳本重做，紀錄一次都不重掃；換回來也是")
    func changingTheGroupingRebuilds() async throws {
        let rig = try Rig()
        defer { rig.close() }
        try await rig.start()
        let host = try await rig.open(.usage)
        #expect(Self.projects(rig) == ["alpha", "beta"])
        rig.window.show(tab: .settings)
        Host.settle()
        let scans = rig.usageCalls.value

        #expect(host.press("pref.projectGrouping.next"))
        #expect(rig.store.preferences.projectGrouping == .folder)
        try await monitorWait(5) {
            Host.settle()
            return rig.loadCalls.value == 1 && !rig.feeds.usage.isRunning
        }
        rig.window.show(tab: .usage)
        #expect(Self.projects(rig) == ["alpha", "beta", "sub"])

        rig.window.show(tab: .settings)
        Host.settle()
        #expect(host.press("pref.projectGrouping.next"))
        try await monitorWait(5) {
            Host.settle()
            return rig.loadCalls.value == 2 && !rig.feeds.usage.isRunning
        }
        rig.window.show(tab: .usage)
        #expect(Self.projects(rig) == ["alpha", "beta"])
        #expect(rig.usageCalls.value == scans, "換歸類不可以重掃紀錄")
    }

    @Test("改別的偏好、或歸類沒變：不重做")
    func unrelatedPreferencesDoNotRebuild() async throws {
        let rig = try Rig()
        defer { rig.close() }
        try await rig.start()
        _ = try await rig.open(.usage)
        let pages = try #require(rig.window.pages)
        let builds = pages.usage.builds
        rig.store.setMorningHour(9)
        rig.store.cycleProjectGrouping(2)   // 轉一圈回到原本的
        try await Task.sleep(for: .milliseconds(200))
        #expect(rig.loadCalls.value == 0)
        #expect(pages.usage.builds == builds)
    }

    @Test("存好的歸類：第一輪就照它分")
    func savedGroupingIsUsedFromTheStart() async throws {
        let rig = try Rig { $0.projectGrouping = .folder }
        defer { rig.close() }
        try await rig.start()
        _ = try await rig.open(.usage)
        #expect(Self.projects(rig) == ["alpha", "beta", "sub"])
        #expect(rig.loadCalls.value == 0)
    }

    @Test("視窗沒開時換歸類也算數；關窗前後換的都不會掉")
    func groupingChangesWhileClosed() async throws {
        let rig = try Rig()
        defer { rig.close() }
        try await rig.start()
        _ = try await rig.open(.settings)
        rig.window.window?.close()
        rig.store.cycleProjectGrouping(1)
        try await monitorWait(5) { rig.loadCalls.value == 1 && !rig.feeds.usage.isRunning }
        _ = try await rig.open(.usage)
        #expect(Self.projects(rig) == ["alpha", "beta", "sub"])
        rig.store.cycleProjectGrouping(1)
        try await monitorWait(5) { Self.projects(rig) == ["alpha", "beta"] }
        #expect(Self.projects(rig) == ["alpha", "beta"], "開著的用量頁要跟著換")
    }

    // ── 切分頁、關窗 ───────────────────────────────────────────

    @Test("切走再切回來：用量的專案與日子、工單選到的 session 都還在")
    func selectionSurvivesTabs() async throws {
        let rig = try Rig()
        defer { rig.close() }
        try await rig.start()
        let host = try await rig.open(.usage)
        let pages = try #require(rig.window.pages)
        #expect(host.press("usage.project.beta"))
        pages.usage.turnOlder()
        let selection = pages.usage.selection
        #expect(selection.scope != .all)

        host.press("main.tab.tickets")
        try await rig.idle()
        Host.settle()
        #expect(host.press("tickets.session.ccc"))
        host.press("main.tab.settings")
        host.press("main.tab.usage")
        #expect(pages.usage.selection == selection)
        #expect(Self.selected(host, "usage.project.") == ["usage.project.beta"])
        host.press("main.tab.tickets")
        try await rig.idle()
        Host.settle()
        #expect(Self.selected(host, "tickets.session.") == ["tickets.session.ccc"])
    }

    @Test("關窗後視窗、view、模型都放掉")
    func closingReleasesEverything() async throws {
        final class Weak {
            weak var window: NSWindow?
            weak var view: NSView?
            weak var pages: MainPages?
            weak var usage: UsagePageModel?
        }
        let rig = try Rig()
        defer { rig.close() }
        try await rig.start()
        let held = Weak()
        // present 的替身不可以留著視窗。
        let window = MainWindow(store: rig.store, feeds: rig.feeds, present: { _ in },
                                isSeen: { _ in true }, sounds: { [] })
        autoreleasepool {
            for tab in MainTab.allCases {
                window.show(tab: tab)
                Host.settle()
            }
            held.window = window.window
            held.view = window.window?.contentView
            held.pages = window.pages
            held.usage = window.pages?.usage
            #expect(held.window != nil && held.view != nil && held.pages != nil && held.usage != nil)
            window.window?.close()
        }
        try await monitorWait(5) {
            Host.settle()
            return held.window == nil && held.view == nil && held.pages == nil && held.usage == nil
        }
        #expect(held.window == nil, "視窗還在")
        #expect(held.view == nil, "view 還在")
        #expect(held.pages == nil && held.usage == nil, "模型還在")
        #expect(window.window == nil && window.pages == nil)

        // 系統還抓著關掉的那扇視窗時（動畫、視窗清單），畫面照樣要放掉。
        var kept: NSWindow?
        autoreleasepool {
            window.show(tab: .usage)
            Host.settle()
            kept = window.window
            held.view = kept?.contentView
            #expect(held.view != nil)
            kept?.close()
        }
        try await monitorWait(5) {
            Host.settle()
            return held.view == nil
        }
        #expect(kept != nil && held.view == nil, "視窗被別人抓著時，view 沒放掉")
    }

    // ── 工單左欄的順序 ─────────────────────────────────────────

    @Test("順序：沒凍結照新的；凍結時舊的不動、新的接在後面、不見的拿掉")
    func orderRule() {
        #expect(TicketsOrder.ids(["c", "a", "b"], frozen: nil) == ["c", "a", "b"])
        #expect(TicketsOrder.ids(["d", "c", "b", "a"], frozen: ["a", "b", "c"]) == ["a", "b", "c", "d"])
        #expect(TicketsOrder.ids(["c", "a"], frozen: ["a", "b", "c"]) == ["a", "c"])
    }

    @Test("滑鼠在左欄時凍結順序，離開才重排")
    func sidebarFreezes() async throws {
        let rig = try Rig()
        defer { rig.close() }
        try await rig.start()
        let host = try await rig.open(.tickets)
        func order() -> [String] {
            Self.ids(host, "tickets.session.").map { String($0.dropFirst("tickets.session.".count)) }
        }
        func round(_ rows: [(String, Double)]) async throws {
            rig.boardRows.mutate { $0 = rows }
            rig.advance(10)
            rig.feeds.board.poll()
            try await rig.idle()
            Host.settle()
        }
        #expect(order() == ["aaa", "bbb", "ccc"])
        let tracker = try #require(host.views(TicketsHoverView.self).first)
        tracker.updateTrackingAreas()
        #expect(tracker.trackingAreas.contains {
            $0.options.isSuperset(of: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect])
        })
        let event = try #require(NSEvent.enterExitEvent(
            with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: host.window.windowNumber, context: nil, eventNumber: 0,
            trackingNumber: 0, userData: nil))
        tracker.mouseEntered(with: event)
        Host.settle()

        try await round([("ccc", 1), ("ddd", 2), ("aaa", 5), ("bbb", 50)])
        #expect(order() == ["aaa", "bbb", "ccc", "ddd"])
        try await round([("eee", 0.5), ("ccc", 1), ("ddd", 2), ("aaa", 5), ("bbb", 50)])
        #expect(order() == ["aaa", "bbb", "ccc", "ddd", "eee"])

        tracker.mouseExited(with: event)
        Host.settle()
        #expect(order() == ["eee", "ccc", "ddd", "aaa", "bbb"])
    }

    // ── 真的監看器：暫存家目錄 ─────────────────────────────────

    @Test("正式的接法：工作樹刪掉後，靠記下的專案還是歸在同一個")
    func projectMemoryIsWired() async throws {
        let home = try monitorHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let files = FileManager.default
        let main = home.appendingPathComponent("work/alpha")
        let tree = home.appendingPathComponent("work/alpha-side")
        let admin = main.appendingPathComponent(".git/worktrees/side")
        for folder in [admin, tree] {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try Data("gitdir: \(admin.path)\n".utf8).write(to: tree.appendingPathComponent(".git"))
        try Data("../..\n".utf8).write(to: admin.appendingPathComponent("commondir"))
        try Data("\(tree.appendingPathComponent(".git").path)\n".utf8)
            .write(to: admin.appendingPathComponent("gitdir"))
        let logs = home.appendingPathComponent(".claude/projects/demo")
        try files.createDirectory(at: logs, withIntermediateDirectories: true)
        func line(_ id: String, _ cwd: URL) -> String {
            """
            {"type":"assistant","timestamp":"2001-09-09T01:00:00.000Z","cwd":"\(cwd.path)",\
            "requestId":"req_\(id)","message":{"id":"msg_\(id)","model":"claude-sonnet-demo",\
            "usage":{"input_tokens":1,"output_tokens":2}}}

            """
        }
        try Data((line("a", main) + line("b", tree)).utf8)
            .write(to: logs.appendingPathComponent("s.jsonl"))

        func names() async throws -> [String] {
            let feeds = MainFeeds.live(home: home, ledgerStore: home.appendingPathComponent("ledger"),
                                       boardHome: home)
            feeds.start()
            defer { feeds.stop() }
            try await monitorWait { feeds.usage.state.value != nil }
            let book = try #require(feeds.usage.state.value)
            return book.projects.values.map(\.name).sorted()
        }
        #expect(try await names() == ["alpha"])
        try files.removeItem(at: tree)
        try files.removeItem(at: admin)
        #expect(try await names() == ["alpha"], "刪掉的工作樹要靠記憶歸回去")
    }

    @Test("正式的接法換歸類：紀錄檔拿掉了也重做得出來（只靠帳本），刪掉的工作樹換回來還認得")
    func groupingWithTheRealLedger() async throws {
        let home = try monitorHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let files = FileManager.default
        let main = home.appendingPathComponent("work/alpha")
        let tree = home.appendingPathComponent("work/alpha-side")
        let admin = main.appendingPathComponent(".git/worktrees/side")
        for folder in [admin, tree] {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try Data("gitdir: \(admin.path)\n".utf8).write(to: tree.appendingPathComponent(".git"))
        try Data("../..\n".utf8).write(to: admin.appendingPathComponent("commondir"))
        let logs = home.appendingPathComponent(".claude/projects/demo")
        try files.createDirectory(at: logs, withIntermediateDirectories: true)
        func line(_ id: String, _ cwd: URL) -> String {
            """
            {"type":"assistant","timestamp":"2001-09-09T01:00:00.000Z","cwd":"\(cwd.path)",\
            "requestId":"req_\(id)","message":{"id":"msg_\(id)","model":"claude-sonnet-demo",\
            "usage":{"input_tokens":1,"output_tokens":2}}}

            """
        }
        try Data((line("a", main) + line("b", tree)).utf8)
            .write(to: logs.appendingPathComponent("s.jsonl"))

        let feeds = MainFeeds.live(home: home, ledgerStore: home.appendingPathComponent("ledger"),
                                   boardHome: home)
        func names() -> [String] {
            (feeds.usage.state.value?.projects.values.map(\.name) ?? []).sorted()
        }
        feeds.start()
        defer { feeds.stop() }
        try await monitorWait { !feeds.usage.isRunning }
        #expect(names() == ["alpha"])

        // 紀錄檔與工作樹都拿掉：接下來的每一步只有帳本與記下的專案可以用。
        try files.removeItem(at: logs)
        try files.removeItem(at: tree)
        try files.removeItem(at: admin)
        feeds.setProjectGrouping(.folder)
        try await monitorWait { !feeds.usage.isRunning }
        #expect(names() == ["alpha", "alpha-side"])
        feeds.setProjectGrouping(.repository)
        try await monitorWait { !feeds.usage.isRunning }
        #expect(names() == ["alpha"])
    }

    // ── 渲染指令 ───────────────────────────────────────────────

    @Test("--render-window 只讀家目錄：看板檔複製到暫存再讀，帳本寫在指定的地方")
    func renderDoesNotTouchHome() async throws {
        let home = try monitorHome()
        let out = try monitorHome()
        defer {
            try? FileManager.default.removeItem(at: home)
            try? FileManager.default.removeItem(at: out)
        }
        let files = FileManager.default
        let share = home.appendingPathComponent(BoardShareReader.relativeDirectory)
        let logs = home.appendingPathComponent(".claude/projects/demo")
        for folder in [share, logs] {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let at = Int(Date().timeIntervalSince1970 * 1000)
        let id = "11111111-2222-4333-8444-555555555555"
        try Data("""
        {"v":1,"sessionId":"\(id)","at":\(at),"origin":{"project":"alpha","branch":"main"},
         "limits":{"calls":45,"tokens":200000},"tickets":[{"id":"t1","description":"範例工單",
         "type":"general-purpose","model":"claude-sonnet-demo","status":"completed",
         "wroteFiles":false,"startTime":\(at - 60000),"endTime":\(at - 1000)}]}
        """.utf8).write(to: share.appendingPathComponent("\(id).json"))
        func listing() -> [String] {
            (files.enumerator(atPath: home.path)?.allObjects as? [String] ?? []).sorted()
        }
        let before = listing()
        let png = out.appendingPathComponent("tickets.png")
        let code = await RenderWindow.run(arguments: [
            "app", "--render-window", png.path, "--tab", "tickets", "--home", home.path,
            "--store", out.appendingPathComponent("ledger").path,
        ])
        #expect(code == 0)
        #expect(listing() == before, "家目錄裡多了或少了東西")
        #expect(files.fileExists(atPath: out.appendingPathComponent("ledger").path))
        let image = try #require(NSBitmapImageRep(data: try Data(contentsOf: png)))
        #expect(image.pixelsWide == 2400 && image.pixelsHigh == 1448)
    }
}
