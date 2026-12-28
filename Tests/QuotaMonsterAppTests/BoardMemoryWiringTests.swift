import AppKit
import Testing
@testable import QuotaMonsterApp
@testable import QuotaMonsterCore

/// 派工紀錄只在有人看工單頁時留在記憶體：主視窗、面板到監看器的接線。
///
/// 視窗與替身照 `MainWindowTests`：不放上螢幕，資料全部是編的。
@Suite("派工紀錄不常駐 —— 接線", .serialized)
@MainActor
struct BoardMemoryWiringTests {

    typealias Rig = MainWindowTests.Rig

    @Test("只有工單分頁看得到時才有整份紀錄；切走、蓋住、關窗都丟掉，切走時頁面也放掉")
    func historyOnlyForTheTicketsPage() async throws {
        let rig = try Rig()
        defer { rig.close() }
        // 看板讀不到時，假的讀取把那幾份當紀錄回傳。
        rig.boardMissing.mutate { $0 = true }
        try await rig.start()
        #expect(rig.feeds.board.snapshot != nil)
        #expect(rig.feeds.board.snapshot?.history == nil, "沒人看")

        _ = try await rig.open(.usage)
        let pages = try #require(rig.window.pages)
        #expect(rig.feeds.board.snapshot?.history == nil, "用量分頁")

        rig.window.select(.tickets)
        try await rig.idle()
        #expect(rig.feeds.board.snapshot?.history?.count == 3)
        #expect(pages.boardPage?.rows.count == 3)

        rig.window.select(.usage)
        #expect(rig.feeds.board.snapshot?.history == nil, "切走當下就丟")
        #expect(pages.boardPage == nil)

        rig.window.select(.tickets)
        try await rig.idle()
        rig.screen.seen = false
        rig.post(NSWindow.didChangeOcclusionStateNotification)
        #expect(rig.feeds.board.snapshot?.history == nil, "整扇被蓋住")
        #expect(pages.boardPage?.rows.count == 3, "畫好的留著，回來時捲動位置才在")

        rig.screen.seen = true
        rig.post(NSWindow.didChangeOcclusionStateNotification)
        try await rig.idle()
        #expect(pages.boardPage?.rows.count == 3)
        rig.window.window?.close()
        #expect(rig.feeds.board.snapshot?.history == nil, "關窗")
    }

    @Test("打開工單頁到讀完之前是「讀取中」，不是「還沒有工單」")
    func loadingUntilTheHistoryArrives() async throws {
        let rig = try Rig()
        defer { rig.close() }
        // 看板上一個也沒有、紀錄裡有三份：拿沒帶紀錄的那一份去畫就會是「還沒有工單」。
        rig.boardMissing.mutate { $0 = true }
        try await rig.start()
        _ = try await rig.open(.usage)
        let pages = try #require(rig.window.pages)

        rig.window.select(.tickets)
        #expect(pages.boardState == .loading)
        #expect(pages.boardPage == nil)
        try await rig.idle()
        #expect(pages.boardState == .noBoard)
        #expect(pages.boardPage?.rows.count == 3)
    }

    @Test("面板開著不載入整份紀錄；視窗同時在看工單時，面板收掉不把紀錄帶走")
    func thePanelAsksForNoHistory() async throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.boardMissing.mutate { $0 = true }
        try await rig.start()

        rig.feeds.setBoardWatched(true, by: .panel)
        try await rig.idle()
        #expect(rig.feeds.board.snapshot?.history == nil)
        #expect(try await rig.boardRunsAfter10Seconds())
        #expect(rig.feeds.board.snapshot?.history == nil)

        rig.feeds.setBoardWatched(true, by: .window)
        try await rig.idle()
        #expect(rig.feeds.board.snapshot?.history?.count == 3)
        rig.feeds.setBoardWatched(false, by: .panel)
        #expect(rig.feeds.board.snapshot?.history?.count == 3)
    }

    @Test("紀錄存不進去：工單頁說出來，存得進去就收掉")
    func aFailedSaveIsSaidOnThePage() async throws {
        let home = try monitorHome()
        let history = BoardHistory(home: home).directory
        let files = FileManager.default
        defer {
            try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: history.path)
            try? files.removeItem(at: home)
        }
        let id = "00000000-0000-4000-8000-0000000000a1"
        let board = home.appendingPathComponent(BoardShareReader.relativeDirectory)
        try files.createDirectory(at: board, withIntermediateDirectories: true)
        try files.createDirectory(at: history, withIntermediateDirectories: true)
        let clock = MonitorClock()
        try #"""
        {"v":1,"sessionId":"\#(id)","at":\#(Int(clock.now.timeIntervalSince1970 * 1000)),
        "tickets":[{"id":"t","description":"範例工單","type":"general-purpose",
        "status":"completed","wroteFiles":false,"startTime":1}]}
        """#.write(to: board.appendingPathComponent("\(id).json"), atomically: true, encoding: .utf8)
        try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: history.path)

        let grouping = ProjectGroupingSetting()
        let usage = UsageLedgerMonitor<UsageBook>(
            home: home, tick: 600, now: { clock.now },
            update: { _, _ in (TokenLedger(), TokenUpdateStats()) },
            fingerprint: { _ in nil }, load: { _, _ in TokenLedger() },
            build: MainFeeds.usageBuild(home: home, grouping: grouping))
        let monitor = BoardMonitor(home: home, tick: 600, now: { clock.now })
        let feeds = MainFeeds(usage: usage, board: monitor, homeFolderName: "demo",
                              grouping: grouping, now: { clock.now })
        let store = DataStore(home: home)
        let window = MainWindow(store: store, feeds: feeds, present: { _ in },
                                isSeen: { _ in true }, sounds: { [] })
        let shell = MainShell(store: store, feeds: feeds, window: window)
        defer {
            ScreenGuard.check()
            window.window?.close()
            shell.feeds.stop()
        }
        func idle() async throws {
            try await monitorWait { !feeds.board.isRunning && !feeds.usage.isRunning }
        }
        feeds.start()
        try await idle()
        window.show(tab: .tickets)
        let host = SettingsPageTests.Host(existing: try #require(window.window))
        try await idle()
        SettingsPageTests.Host.settle()
        #expect(host.ids.contains("tickets.saveFailed"), "畫面上要看得到")

        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: history.path)
        clock.advance(60)
        feeds.board.poll()
        try await idle()
        SettingsPageTests.Host.settle()
        #expect(!host.ids.contains("tickets.saveFailed"))
    }
}
