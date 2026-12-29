import AppKit
import SwiftUI
import Testing
@testable import QuotaMonsterApp
@testable import QuotaMonsterCore

/// 面板列上的工單進度與「點一列就跳」。看板與用量的讀取是假的、session 是暫存家目錄裡編的；
/// popover 只建物件、不展開。⚠️ `SessionActivator.jumper` 一律換成替身：不叫任何 app、不跑 rex。
@Suite("面板的列 —— 工單進度與跳過去", .serialized)
@MainActor
struct PanelRowsWiringTests {

    static let listed = "00000000-0000-0000-0000-00000000c701"
    static let other = "00000000-0000-0000-0000-00000000c702"

    private final class FakeHost: StatusButtonHost {
        let statusButton: NSButton? = NSButton()
    }

    private final class SpyPopover: NSPopover {
        var closes = 0
        override func performClose(_ sender: Any?) { closes += 1 }
    }

    @MainActor
    private final class Rig {
        nonisolated static let base = Date(timeIntervalSince1970: 1_000_000_000)

        let home: URL
        let clock = Locked(Rig.base)
        let boardCalls = Locked(0)
        let board = Locked<[BoardSession]>([])
        let feeds: MainFeeds
        let store: DataStore
        let shell: MainShell

        /// `ids`：註冊表裡活著的 session（pid 用測試行程自己的）。
        init(_ ids: [String] = [PanelRowsWiringTests.listed]) throws {
            home = try monitorHome()
            let sessions = home.appendingPathComponent(".claude/sessions")
            try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
            let pid = getpid()
            let started = try #require(ProcessLiveness.processStartTime(pid))
            for (i, id) in ids.enumerated() {
                let entry = """
                {"pid":\(pid),"sessionId":"\(id)","cwd":"/tmp/fake",\
                "startedAt":\(Int(started.timeIntervalSince1970 * 1000)),"status":"busy"}
                """
                try Data(entry.utf8).write(to: sessions.appendingPathComponent("\(i).json"))
            }
            let clock = clock, boardCalls = boardCalls, board = board
            let grouping = ProjectGroupingSetting()
            let usage = UsageLedgerMonitor<UsageBook>(
                home: home, tick: 600, now: { clock.value },
                update: { _, _ in (TokenLedger(), TokenUpdateStats()) },
                fingerprint: { _ in nil }, load: { _, _ in TokenLedger() },
                build: MainFeeds.usageBuild(home: home, grouping: grouping))
            let monitor = BoardMonitor(home: home, tick: 600, now: { clock.value }, read: { _, _ in
                boardCalls.mutate { $0 += 1 }
                return (board.value, [])
            })
            feeds = MainFeeds(usage: usage, board: monitor, homeFolderName: "demo",
                              grouping: grouping, now: { clock.value })
            store = DataStore(home: home)
            store.refresh()
            let window = MainWindow(store: store, feeds: feeds, present: { _ in },
                                    isSeen: { _ in false }, sounds: { [] })
            shell = MainShell(store: store, feeds: feeds, window: window)
        }

        /// 一張做完、`running` 張在跑。
        func put(_ id: String, done: Int = 1, running: Int = 2) {
            let at = clock.value.timeIntervalSince1970 * 1000
            func ticket(_ i: Int, _ status: BoardTicketStatus) -> BoardTicket {
                BoardTicket(id: "\(id)-\(i)", description: "範例工單", isUnnamed: false,
                            type: "general-purpose", model: "claude-sonnet-x", status: status,
                            calls: 1, tokens: 1, wroteFiles: false, startMs: at - 60_000,
                            endMs: status == .running ? nil : at)
            }
            let tickets = (0..<done).map { ticket($0, .completed) }
                + (done..<(done + running)).map { ticket($0, .running) }
            board.mutate {
                $0.removeAll { $0.sessionId == id }
                $0.append(BoardSession(sessionId: id, atMs: at, project: "demo", branch: nil,
                                       callLimit: 60, tokenLimit: 200_000, tickets: tickets))
            }
        }

        func start() async throws {
            shell.start()
            try await idle()
        }

        func idle() async throws {
            try await monitorWait { !feeds.board.isRunning }
        }

        func advance(_ s: TimeInterval) { clock.mutate { $0 = $0.addingTimeInterval(s) } }

        /// 推 `s` 秒、跑一拍。
        func tick(_ s: TimeInterval = 100) async throws {
            try await idle()
            advance(s)
            feeds.board.poll()
            try await idle()
        }

        /// 沒人看 60 秒一輪、有人看 5 秒一輪。
        func boardRunsAfter10Seconds() async throws -> Bool {
            try await tick()
            let before = boardCalls.value
            try await tick(10)
            return boardCalls.value > before
        }

        func close() {
            ScreenGuard.check()
            feeds.stop()
            try? FileManager.default.removeItem(at: home)
        }

        /// 走出貨的展開路徑（不含真的展開）。
        @discardableResult
        func open(_ item: StatusItemController) -> NSSize {
            StatusItemController.prepareToShow(store: store, listState: item.probeListState,
                                               panel: item.probeHosting, visibleHeight: nil)
        }

        func controller(popover: NSPopover = NSPopover()) -> StatusItemController {
            let item = StatusItemController(store: store, host: FakeHost(), popover: popover)
            item.panelTickets = shell.panelTickets
            return item
        }

        func dismiss(_ item: StatusItemController) {
            NotificationCenter.default.post(name: NSPopover.didCloseNotification,
                                            object: item.probePopover)
        }

        /// 面板組出來的那一列上的進度。
        func tickets(_ item: StatusItemController, _ id: String) -> RowTicketProgress? {
            SessionListModel(store: store, state: item.probeListState).items
                .first { $0.id == id }?.tickets
        }
    }

    // ── 工單進度 ───────────────────────────────────────────────

    @Test("打開面板就有：本機列照看板填，看板上沒有的列不填；高度算進那一行")
    func openFillsTheRows() async throws {
        let rig = try Rig([Self.listed, Self.other])
        defer { rig.close() }
        rig.put(Self.listed, done: 1, running: 2)
        try await rig.start()
        let item = rig.controller()
        #expect(rig.store.sessions.count == 2)
        #expect(rig.tickets(item, Self.listed) == nil, "面板還沒打開")
        let empty = try Rig([Self.listed, Self.other])
        defer { empty.close() }
        try await empty.start()

        let size = rig.open(item)
        #expect(rig.tickets(item, Self.listed)
                == RowTicketProgress(done: 1, total: 3, running: 2))
        #expect(rig.tickets(item, Self.other) == nil)
        let without = empty.open(empty.controller())
        #expect(size.height == without.height + PanelListLayout.detailLine,
                "量尺寸之前就要填好")
    }

    @Test("面板關著時看板更新不算；打開回報在看、關掉收回")
    func onlyWhileOpen() async throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.put(Self.listed)
        try await rig.start()
        let item = rig.controller()
        try await rig.tick()
        #expect(rig.shell.panelTickets.progress.isEmpty)
        #expect(try await rig.boardRunsAfter10Seconds() == false)

        rig.open(item)
        #expect(try await rig.boardRunsAfter10Seconds())
        rig.dismiss(item)
        #expect(try await rig.boardRunsAfter10Seconds() == false, "關掉面板沒收回")
        let before = rig.shell.panelTickets.progress
        rig.put(Self.listed, done: 3, running: 0)
        try await rig.tick()
        #expect(rig.shell.panelTickets.progress == before, "關著的時候不重算")
    }

    @Test("面板與視窗各算各的：面板關掉不收走視窗的那一份")
    func viewersAreIndependent() async throws {
        let rig = try Rig()
        defer { rig.close() }
        try await rig.start()
        let item = rig.controller()
        rig.feeds.setBoardWatched(true, by: .window)
        rig.open(item)
        rig.dismiss(item)
        #expect(try await rig.boardRunsAfter10Seconds())
    }

    @Test("開著時跟著看板走；一樣的一拍不通知")
    func followsTheBoard() async throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.put(Self.listed, done: 1, running: 2)
        try await rig.start()
        let item = rig.controller()
        rig.open(item)
        try await rig.idle()

        let notified = Locked(false)
        withObservationTracking {
            _ = rig.shell.panelTickets.progress
        } onChange: {
            notified.mutate { $0 = true }
        }
        let calls = rig.boardCalls.value
        try await rig.tick(10)
        #expect(rig.boardCalls.value > calls, "前提：真的又讀了一輪")
        #expect(!notified.value)

        rig.put(Self.listed, done: 3, running: 0)
        try await rig.tick(10)
        #expect(rig.tickets(item, Self.listed)
                == RowTicketProgress(done: 3, total: 3, running: 0))
        #expect(notified.value)
    }

    @Test("看板不新鮮了：在跑幾張是不知道，不是 0")
    func staleRunningIsUnknown() async throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.put(Self.listed, done: 1, running: 2)
        try await rig.start()
        rig.advance(600)
        let item = rig.controller()
        rig.open(item)
        #expect(rig.tickets(item, Self.listed)
                == RowTicketProgress(done: 1, total: 3, running: nil))
    }

    @Test("app 啟動把工單進度接到狀態列面板上")
    func appControllerConnectsThePanel() throws {
        let rig = try Rig()
        defer { rig.close() }
        let app = AppController(
            launch: { controller in
                controller.statusItem = StatusItemController(store: rig.store, host: FakeHost())
                return rig.store
            },
            makeShell: { _ in rig.shell },
            reply: {})
        app.applicationDidFinishLaunching(Notification(name: .init("qm-test")))
        let item = try #require(app.statusItem)
        #expect(item.panelTickets === rig.shell.panelTickets)
        #expect(item.probeListState.tickets === rig.shell.panelTickets)
    }

    // ── 點一列就跳 ─────────────────────────────────────────────

    @Test("狀態列面板接的是 SessionActivator，按了關面板")
    func theControllerJumpsAndCloses() throws {
        let rig = try Rig()
        defer { rig.close() }
        var fronted: [Int32] = []
        let saved = SessionActivator.jumper
        defer { SessionActivator.jumper = saved }
        SessionActivator.jumper = RexJumper(
            enabled: { false },
            bringForward: { fronted.append($0); return .init(activated: true, isRex: false) },
            find: { nil }, scan: { _, _ in .missed(.timedOut) },
            run: { _, _, _ in
                HerdrRun(exitCode: 1, stdout: Data(), stderr: Data(), timedOut: false,
                         launchFailed: false)
            },
            deadline: 1)
        let popover = SpyPopover()
        let item = rig.controller(popover: popover)
        let jump = try #require(item.probeHosting.rootView.jump)
        jump.run(4_242)
        #expect(fronted == [4_242])
        #expect(popover.closes == 1)
    }

    @Test("跳得過去與否照行程鏈：herdr 的列不接，其他的接",
          arguments: [(RexHosting.herdr, false, false), (.herdr, true, true),
                      (.rex, false, true), (.other, true, true)])
    func theControllerKnowsWhatItCanReach(hosting: RexHosting, app: Bool, reachable: Bool) throws {
        let rig = try Rig()
        defer { rig.close() }
        let store = DataStore(home: rig.home)
        store.hostEvidence = {
            HostEvidence(entrypoint: $0.entrypoint, hosting: hosting, hasOwningApp: app)
        }
        store.refresh()
        let item = StatusItemController(store: store, host: FakeHost(), popover: NSPopover())
        let jump = try #require(item.probeHosting.rootView.jump)
        #expect(jump.canReach(getpid()) == reachable)
    }

    private final class Log {
        var pids: [Int32] = []
        var actions: [PinAction] = []
        /// 連著按到同一個只記一次。
        func jumped(_ pid: Int32) { if pids.last != pid { pids.append(pid) } }
        func acted(_ a: PinAction) { if actions.last != a { actions.append(a) } }
    }

    private let now = Date(timeIntervalSince1970: 2_000_000)
    private var clicker: PanelLookWiringTests { PanelLookWiringTests() }

    private func demo(_ title: String, _ scenario: String = "mixed") throws -> SessionListItem {
        try #require(DemoSections.items(scenario, now: now)?.first { $0.title == title })
    }

    /// 沿著一條橫線點過去。
    private func press(y: CGFloat, reach: Bool = true, _ view: (Log) -> some View) -> Log {
        let log = Log()
        clicker.click(
            view(log).environment(\.sessionJump,
                                  SessionJump(canReach: { _ in reach }, log.jumped)),
            clicker.across(y: y))
        return log
    }

    private func row(_ item: SessionListItem, _ log: Log) -> SessionRow {
        SessionRow(session: item.session, title: item.title, tree: item.tree,
                   context: item.context, finish: item.finish, headline: item.headline,
                   origin: item.origin, tickets: item.tickets, now: now,
                   contextThresholds: .standard,
                   pinning: RowPinning(item: item, act: log.acted))
    }

    @Test("一般列：整列按得到；圖釘與先放著還是各做各的")
    func sessionRow() throws {
        let decide = try demo("示範：付款頁重構")
        let pid = decide.session.session.pid
        let header = press(y: 17) { row(decide, $0) }
        #expect(header.pids == [pid])
        #expect(header.actions.count == 1, "圖釘")
        let need = press(y: 37) { row(decide, $0) }
        #expect(need.pids == [pid])
        #expect(need.actions == [.setAside(decide.summary)])
        // ctx 那一行沒有按鈕。
        let context = press(y: 55) { row(decide, $0) }
        #expect(context.pids == [pid] && context.actions == [])
    }

    @Test("按在列上原有的按鈕不會同時跳", arguments: [17, 37] as [CGFloat])
    func buttonsDoNotJump(y: CGFloat) throws {
        let decide = try demo("示範：付款頁重構")
        var jumps = 0, acts = 0
        var seen = (jumps: 0, acts: 0), both = 0
        let view = SessionRow(
            session: decide.session, title: decide.title, tree: decide.tree,
            context: decide.context, finish: decide.finish, headline: decide.headline,
            origin: decide.origin, now: now, contextThresholds: .standard,
            pinning: RowPinning(item: decide, act: { _ in acts += 1 }))
            .environment(\.sessionJump, SessionJump { _ in jumps += 1 })
        // `until` 在每一下之前問一次：拿來看上一下是不是兩件事都做了。
        func check() -> Bool {
            if jumps > seen.jumps, acts > seen.acts { both += 1 }
            seen = (jumps, acts)
            return false
        }
        clicker.click(view, clicker.across(y: y), until: check)
        _ = check()
        #expect(acts > 0 && jumps > 0, "前提：兩種都點到了")
        #expect(both == 0)
    }

    @Test("精簡列：按得到；圖釘不會被蓋掉")
    func compactRow() throws {
        let look = try demo("示範：版面草稿")
        let got = press(y: PanelListLayout.compactRow / 2) { log in
            CompactSessionRow(item: look, note: look.lookNote, now: now,
                              pinning: RowPinning(item: look, act: log.acted))
        }
        #expect(got.pids == [look.session.session.pid])
        #expect(got.actions == [.setAside(look.summary), .pin(PinnedSession(
            look.session, title: look.title, configDir: nil))])
    }

    @Test("跳不過去的列：空白處沒反應，圖釘與先放著照樣按得到")
    func unreachableRowsKeepTheirButtons() throws {
        let decide = try demo("示範：付款頁重構")
        let header = press(y: 17, reach: false) { row(decide, $0) }
        #expect(header.pids == [])
        #expect(header.actions.count == 1, "圖釘")
        let need = press(y: 37, reach: false) { row(decide, $0) }
        #expect(need.pids == [])
        #expect(need.actions == [.setAside(decide.summary)])

        let look = try demo("示範：版面草稿")
        let compact = press(y: PanelListLayout.compactRow / 2, reach: false) { log in
            CompactSessionRow(item: look, note: look.lookNote, now: now,
                              pinning: RowPinning(item: look, act: log.acted))
        }
        #expect(compact.pids == [])
        #expect(compact.actions.count == 2, "先放著、圖釘")

        for entry in pins("pinned-five") {
            func tap(_ reach: Bool) -> Log {
                press(y: 17, reach: reach) { log in
                    PinnedRowView(entry: entry, now: now, contextThresholds: .standard,
                                  act: log.acted)
                }
            }
            let off = tap(false)
            #expect(off.pids == [])
            #expect(off.actions == tap(true).actions)
        }
    }

    private func pins(_ scenario: String) -> [PinEntry] {
        let state = PanelListState()
        state.synthetic = DemoSections.items(scenario, now: now)
        state.showDemoPins(scenario, now: now)
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-rows-\(UUID().uuidString)")
        return SessionListModel(store: DataStore(home: home), state: state).pins
    }

    @Test("釘選列：認得到的按得到；已關閉與不知道的不接")
    func pinnedRows() throws {
        let entries = pins("pinned-five") + pins("pinned-idle")
        #expect(entries.contains { $0.row.state == .closed }
                && entries.contains { $0.row.state == .unknown })
        for entry in entries {
            let got = press(y: PanelListLayout.pinRow - 8) { log in
                PinnedRowView(entry: entry, now: now, contextThresholds: .standard, act: log.acted)
            }
            let expected = entry.row.state.canJump
                ? [try #require(entry.item).session.session.pid] : []
            #expect(got.pids == expected, "\(entry.row.title)")
            #expect(got.actions == [])
        }
    }

    @Test("別台電腦的列不接")
    func remoteRows() {
        let remote = RemoteListItem(row: RemoteSessionRow(
            id: "r", machineKey: "k", machineName: "WIN-DESKTOP", source: .rex,
            title: "示範：別台的工作", project: "demo", status: .blocked, lastReadAt: now))
        let full = press(y: 26) { _ in RemoteSessionRowView(item: remote) }
        #expect(full.pids == [])
        let compact = press(y: PanelListLayout.compactRow / 2) { _ in CompactRemoteRow(item: remote) }
        #expect(compact.pids == [])
    }

    @Test("整張面板：點清單上的列就跳（接到每一區）")
    func thePanelPassesItDown() throws {
        let store = DemoAccounts.store(count: 1, now: now)
        let state = PanelListState()
        state.synthetic = DemoSections.items("mixed", now: now)
        state.showDemoPins("pinned", now: now)
        state.expanded = .look
        let log = Log()
        var panel = PanelView(store: store, listState: state)
        panel.jump = SessionJump(log.jumped)
        // ⚠️ 底下那一列有「結束」鍵：最下面 80pt 不點。
        clicker.click(panel, { size in
            stride(from: CGFloat(80), to: size.height - 80, by: 7).map { CGPoint(x: 150, y: $0) }
        })
        let items = try #require(state.synthetic)
        let titles = Set(log.pids.compactMap { pid in
            items.first { $0.session.session.pid == pid }?.title
        })
        #expect(titles.contains("示範：付款頁重構"), "釘選／需要你")
        #expect(titles.contains("示範：資料清理腳本"), "執行中")
        #expect(titles.contains("示範：版面草稿"), "展開的可以看")
    }

    @Test("簡易版面的釘選列吃的是同一份進度")
    func simplePinsGetTheSameProgress() async throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.put(Self.listed, done: 2, running: 1)
        try await rig.start()
        var p = rig.store.preferences
        p.panelStyle = .simple
        rig.store.setPreferences(p, persist: false)
        let item = rig.controller()
        let session = try #require(rig.store.sessions.first)
        item.probeListState.perform(
            .pin(PinnedSession(session, title: "示範：釘著的", configDir: nil)), in: rig.store)
        rig.open(item)
        let pins = SessionListModel(store: rig.store, state: item.probeListState).pins
        #expect(pins.map(\.row.tickets) == [RowTicketProgress(done: 2, total: 3, running: 1)])
    }

    // ── 版面 ───────────────────────────────────────────────────

    @Test("最擠：兩個帳號、釘 5 個、每列都有工單、用量段，不超出可用高度",
          arguments: [600, 760, 899, 1_400] as [CGFloat])
    func crowdedStaysOnScreen(cap: CGFloat) {
        let store = DemoAccounts.store(count: 2, now: now)
        var p = store.preferences
        p.panelStyle = .full
        p.showsPanelUsage = true
        store.setPreferences(p, persist: false)
        let state = PanelListState()
        state.synthetic = DemoSections.items("pinned-five", now: now)?.map {
            var item = $0
            item.tickets = RowTicketProgress(done: 3, total: 12, running: 2)
            return item
        }
        state.pins = DemoSections.pins("pinned-five", now: now)
        let usage = PanelUsageModel(store: store, feeds: nil)
        let height = NSHostingController(rootView: PanelView(
            store: store, listState: state, maxHeight: cap, usage: usage)).view.fittingSize.height
        #expect(height <= cap)
    }
}
