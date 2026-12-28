import AppKit
import SwiftUI
import Testing
@testable import QuotaMonsterApp
@testable import QuotaMonsterCore

/// 多台電腦接到畫面上的那幾條線。電腦名、標題、時間全部是編的；**不執行任何外部程式**。
@Suite("面板 — 多台電腦")
@MainActor
struct PanelMachinesTests {

    let pixel = PanelQuotaWiringTests()

    func store(_ state: String? = "two", mac: String? = "MAC-HOME", remote: String = "WIN-DESKTOP",
               sessions: [RemoteSession]? = nil, style: PanelStyle = .full) -> DataStore {
        let store = DataStore(home: FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-pm-\(UUID().uuidString)"))
        var p = store.preferences
        p.panelStyle = style
        p.readsUsageReport = false
        store.setPreferences(p, persist: false)
        store.refresh()
        if let state {
            #expect(DemoMachines.apply(state, to: store, now: Date(), mac: mac, remote: remote,
                                       sessions: sessions))
        }
        return store
    }

    var locals: [SessionListItem] { DemoSections.items("mixed", now: Date())! }

    func model(_ store: DataStore, local: [SessionListItem]? = nil) -> SessionListModel {
        let state = PanelListState()
        state.synthetic = local ?? locals
        state.expanded = .idle
        return SessionListModel(store: store, state: state)
    }

    func pixels(_ view: some View, height: CGFloat) throws -> Data {
        try pixel.pixels(view.frame(width: 380, height: height, alignment: .top),
                         crop: CGRect(x: 0, y: 0, width: 380, height: height))
    }

    func differs(_ a: some View, _ b: some View, height: CGFloat) throws -> Bool {
        !pixel.same(try pixels(a, height: height), try pixels(b, height: height))
    }

    func main(_ m: SessionListModel) -> some View {
        MainSectionsContent(model: m, now: Date(timeIntervalSince1970: 2_000_000),
                            contextThresholds: .standard)
    }

    func idle(_ m: SessionListModel) -> some View {
        CompactRowsContent(model: m, area: .idle, now: Date(timeIntervalSince1970: 2_000_000))
    }

    // ── 電腦標 ─────────────────────────────────────────────────

    @Test("清單上超過一台電腦才標；本機列標這台的名字，拿不到寫「這台 Mac」")
    func tagsOnlyWithMoreThanOneComputer() {
        let two = model(store())
        #expect(two.items.allSatisfy { $0.machine == "MAC-HOME" })
        #expect(two.remote.count == 5)
        #expect(two.remote.allSatisfy { $0.machine == "WIN-DESKTOP" })
        #expect(model(store(mac: nil)).items.allSatisfy { $0.machine == "這台 Mac" })

        let onlyMac = model(store(nil))
        #expect(onlyMac.remote.isEmpty)
        #expect(onlyMac.items.allSatisfy { $0.machine == nil })
    }

    @Test("只剩一台遠端：有標題的不標，沒有標題的照樣寫是哪一台")
    func oneRemoteComputer() {
        let m = model(store("off"), local: [])
        #expect(m.remote.count == 5)
        #expect(m.remote.filter { $0.machine != nil }.map(\.title) == [nil])
        #expect(m.remote.first { $0.title == nil }?.machine == "WIN-DESKTOP")
    }

    @Test("列上的標題是剝過轉圈圈符號的那一份")
    func theRowTitleIsStripped() {
        #expect(model(store()).remote.compactMap(\.title).contains("示範：資料集切分"))
    }

    // ── 電腦清單讀不到 ─────────────────────────────────────────

    /// 勾了 `key`、清單讀取結果是 `result` 的合成狀態。
    func listed(_ result: Result<RexHosts, RexMiss>, ticked: Bool = true) -> DataStore {
        let s = store(nil)
        var p = s.preferences
        p.setMachine("rex:h-win", shown: ticked, name: "win-desktop")
        s.setPreferences(p, persist: false)
        var t = RexHostsTracker()
        t.select(p.tickedMachineKeys)
        t.listStarted(now: Date())
        t.listRead(result, now: Date())
        s.seedSyntheticRexHosts(t)
        return s
    }

    var emptyList: Result<RexHosts, RexMiss> {
        .success(RexHosts(homeLabel: "MAC-HOME", hosts: []))
    }

    @Test("清單讀不到、清單裡沒有：面板各畫得出那一行", arguments: [false, true])
    func theListFailureLineIsDrawn(absent: Bool) throws {
        let result: Result<RexHosts, RexMiss> = absent ? emptyList : .failure(.timedOut)
        let s = listed(result)
        let lines = MachineLine.lines(s.machineBoard, herdr: s.remoteView)
        #expect(lines.map(\.name) == ["win-desktop"])
        #expect(lines.map(\.text) == [absent ? "清單裡沒有" : "讀不到 Rex 的電腦清單 · 逾時"])
        #expect(try differs(header(s), header(listed(result, ticked: false)), height: 900))
    }

    @Test("偏好清單留著看不到的那台，點得掉", arguments: [false, true])
    func theChecklistKeepsMissingMachines(absent: Bool) {
        let result: Result<RexHosts, RexMiss> = absent ? emptyList : .failure(.timedOut)
        func height(_ s: DataStore) -> CGFloat {
            NSHostingController(rootView: MachineChecklist(store: s).frame(width: 344))
                .view.fittingSize.height
        }
        let s = listed(result)
        #expect(height(s) > height(listed(result, ticked: false)) + 8)
        clickColumn(MachineChecklist(store: s).frame(width: 344), x: 6, from: 2) {
            s.preferences.shownMachines?["rex:h-win"] == false
        }
        #expect(s.preferences.shownMachines?["rex:h-win"] == false)
        #expect(s.machineBoard.missing.isEmpty)
    }

    @Test("偏好清單寫得出看不到的原因")
    func theChecklistSaysWhy() throws {
        func list(_ result: Result<RexHosts, RexMiss>) -> some View {
            MachineChecklist(store: listed(result)).frame(width: 344)
        }
        #expect(try differs(list(.failure(.notInstalled)), list(.failure(.timedOut)), height: 60))
        #expect(try differs(list(emptyList), list(.failure(.notInstalled)), height: 60))
    }

    @Test("讀不到那幾行跟上面的清單隔一個列距；沒有行就不佔高度")
    func theLinesKeepTheSpacing() {
        func height(_ n: Int) -> CGFloat {
            let lines = (0..<n).map {
                MachineLine(id: "\($0)", name: "LAB-BOX", text: "清單裡沒有")
            }
            return NSHostingController(rootView: MachineLines(lines: lines).frame(width: 380))
                .view.fittingSize.height
        }
        let one = height(1)
        let row = height(2) - one - 4
        #expect(one - row - 10 == PanelListLayout.spacing)
        #expect(height(0) == 0)
    }

    @Test("電腦標真的畫在本機列上（展開的列與精簡列）")
    func theLocalTagIsDrawn() throws {
        let a = model(store(mac: "MAC-HOME")), b = model(store(mac: "PC-ABCD"))
        #expect(try differs(main(a), main(b), height: 700))
        let only = [locals.last!]
        #expect(try differs(idle(model(store(mac: "MAC-HOME", sessions: [sample(.working)]),
                                       local: only)),
                            idle(model(store(mac: "PC-ABCD", sessions: [sample(.working)]),
                                       local: only)),
                            height: 60))
    }

    func sample(_ status: RemoteStatus, _ title: String = "示範：遠端甲") -> RemoteSession {
        RemoteSession(title: title, project: nil, status: status)
    }

    @Test("電腦標真的畫在遠端列上（展開的列與精簡列）")
    func theRemoteTagIsDrawn() throws {
        for status in [RemoteStatus.blocked, .working, .idle] {
            let a = model(store(remote: "WIN-DESKTOP", sessions: [sample(status)]), local: [])
            let b = model(store(remote: "PC-ABCD", sessions: [sample(status)]), local: [])
            // 只有一台遠端、沒有本機列：不標，兩張一樣。
            let view = { (m: SessionListModel) in VStack(spacing: 0) { self.main(m); self.idle(m) } }
            #expect(!(try differs(view(a), view(b), height: 120)))
            let c = model(store(remote: "WIN-DESKTOP", sessions: [sample(status)]))
            let d = model(store(remote: "PC-ABCD", sessions: [sample(status)]))
            let remoteOnly = { (m: SessionListModel) in
                VStack(spacing: 0) {
                    self.main(SessionListModel.onlyRemote(m))
                    self.idle(SessionListModel.onlyRemote(m))
                }
            }
            #expect(try differs(remoteOnly(c), remoteOnly(d), height: 120))
        }
    }

    // ── 分區與凍結 ─────────────────────────────────────────────

    @Test("遠端列照狀態進三區")
    func remoteRowsAreSectioned() throws {
        let m = model(store(), local: [])
        func titles(_ rows: [PanelRowSummary]) -> [String?] {
            m.rows(in: rows).map { row in
                guard case .remote(let item) = row else { return "本機" }
                return item.title
            }
        }
        #expect(titles(m.sections.needsYou) == ["示範：模型訓練紀錄"])
        #expect(titles(m.sections.running) == ["示範：資料集切分"])
        #expect(titles(m.sections.idle) == ["示範：評估指標整理", nil, "示範：環境設定"])
    }

    @Test("面板打開時就凍住遠端列：之後狀態變了也不換區")
    func remoteRowsFreezeOnOpen() throws {
        let s = store(sessions: [sample(.working)])
        let state = PanelListState()
        let panel = NSHostingController(rootView: PanelView(store: s, listState: state))
        _ = StatusItemController.prepareToShow(store: s, listState: state, panel: panel,
                                               visibleHeight: 900)
        #expect(DemoMachines.apply("two", to: s, now: Date(), sessions: [sample(.blocked)]))
        let m = SessionListModel(store: s, state: state)
        #expect(m.sections.running.count == 1)
        #expect(m.sections.needsYou.isEmpty)
        #expect(m.current.needsYou.count == 1)
    }

    @Test("打開時遠端列一起排：在等你的遠端列排在本機剛講完的前面")
    func remoteRowsAreOrderedOnOpen() throws {
        var finished = locals[0]
        finished = SessionListItem(
            session: locals.first { !$0.session.needsHuman }!.session, title: "示範：剛講完",
            tree: nil, context: nil,
            finish: SessionFinish(sessionId: "demo-1", finishedAt: Date(), ranFor: 60),
            idleSeconds: nil)
        let s = store(sessions: [sample(.blocked)])
        let state = PanelListState()
        _ = PanelView(store: s, listState: state)     // 接線在這裡
        state.open(with: [finished])
        state.synthetic = [finished]
        let m = SessionListModel(store: s, state: state)
        #expect(m.sections.needsYou.count == 1)
        #expect(m.sections.look.map(\.id) == [finished.id])
    }

    // ── 計數 ───────────────────────────────────────────────────

    @Test("表頭與簡易版的數字含勾選的別台電腦，跟選單列同一份")
    func countsIncludeTicked() throws {
        let s = store()
        let m = SessionListModel(store: s, state: PanelListState())
        #expect(m.rowCount == s.sessionCounts.sessions)
        #expect(m.rowCount == 5)
        #expect(m.current.needsYou.count == s.sessionCounts.needsYou)
        #expect(m.current.needsYou.count == s.glyph.blockedSessions)
    }

    func header(_ store: DataStore) -> some View {
        PanelView(store: store, listState: PanelListState(), offscreen: true)
    }

    @Test("表頭的 SESSIONS 畫的是含別台的數字")
    func theHeaderDrawsRemoteSessions() throws {
        let one = store(sessions: [sample(.idle)])
        let two = store(sessions: [sample(.idle), sample(.idle, "示範：遠端乙")])
        func top(_ s: DataStore) throws -> Data {
            try pixel.pixels(header(s).frame(width: 380, height: 600, alignment: .top),
                             crop: CGRect(x: 0, y: 0, width: 380, height: 56))
        }
        #expect(!pixel.same(try top(one), try top(two)))
    }

    @Test("簡易版面的 session 那一行含別台")
    func theSimplePageCountsRemote() throws {
        func page(_ s: DataStore) -> some View {
            let state = PanelListState()
            return PanelView(store: s, listState: state)
                .simpleContent(SessionListModel(store: s, state: state))
        }
        #expect(try differs(page(store(sessions: [sample(.idle)], style: .simple)),
                            page(store(sessions: [sample(.idle), sample(.idle)], style: .simple)),
                            height: 420))
    }

    // ── 讀不到的那幾行 ─────────────────────────────────────────

    @Test("連不上的各一行；讀取中不算")
    func offlineLines() {
        let offline = store("offline")
        let lines = MachineLine.lines(offline.machineBoard, herdr: offline.remoteView)
        #expect(lines.map(\.name) == ["LAB-BOX"])
        #expect(lines.first?.text.hasPrefix("連不上 · ") == true)
        let loading = store("loading")
        #expect(MachineLine.lines(loading.machineBoard, herdr: loading.remoteView).isEmpty)
    }

    @Test("讀不到那一行真的畫在面板上")
    func theOfflineLineIsDrawn() throws {
        let offline = store("offline")
        // 同一份資料，只把那台取消勾選：列一樣，只差那一行。
        let unticked = store("offline")
        var p = unticked.preferences
        p.setMachine("rex:demo-2", shown: false)
        unticked.setPreferences(p, persist: false)
        #expect(unticked.machineBoard.sessions.count == offline.machineBoard.sessions.count)
        #expect(try differs(header(offline), header(unticked), height: 900))
    }

    @Test("簡易版面也畫讀不到那一行；高度只多那一行")
    func theSimplePageSaysWhatIsOffline() throws {
        func page(_ s: DataStore) -> some View {
            let state = PanelListState()
            return PanelView(store: s, listState: state)
                .simpleContent(SessionListModel(store: s, state: state))
                .frame(width: 380)
        }
        func height(_ view: some View) -> CGFloat {
            NSHostingController(rootView: view).view.fittingSize.height
        }
        let offline = store("offline", style: .simple)
        let unticked = store("offline", style: .simple)
        var p = unticked.preferences
        p.setMachine("rex:demo-2", shown: false)
        unticked.setPreferences(p, persist: false)

        let lines = MachineLine.lines(offline.machineBoard, herdr: offline.remoteView)
        #expect(lines.count == 1)
        #expect(height(page(offline)) - height(page(unticked))
                == height(MachineLines(lines: lines).frame(width: 380)))
        #expect(try differs(page(offline), page(unticked), height: 500))
    }

    @Test("原本遠端那一區說得出來的原因還看得到")
    func herdrReasonsSurvive() {
        var down = RemoteTracker()
        down.machinesRead(.failure(.serverNotRunning), now: Date())
        let empty = store(nil).machineBoard
        #expect(MachineLine.lines(empty, herdr: down.view(now: Date())).map(\.text)
                == ["herdr 沒在跑 · 看不到遠端機器"])

        let s = store(nil)
        var p = s.preferences
        p.showsRemoteSessions = true
        s.setPreferences(p, persist: false)
        for (state, expected) in [("never", "還沒讀到 · 逾時"), ("stale", "機器清單 ")] {
            s.seedSyntheticRemote(DemoRemote.tracker(state, now: Date())!)
            let lines = MachineLine.lines(s.machineBoard, herdr: s.remoteView)
            #expect(lines.count == 1)
            #expect(lines.first?.text.hasPrefix(expected) == true)
        }
    }

    // ── 偏好 ───────────────────────────────────────────────────

    /// 在偏好視窗左緣（勾選框那一欄）由上往下點，直到 `done`。
    /// 回傳點下去讓 `done` 成立的那一下的高度。
    @discardableResult
    func clickColumn(_ view: some View, x: CGFloat, from: CGFloat,
                     until done: () -> Bool) -> CGFloat {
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
        var y = from
        var hit = size.height
        while y < size.height, !done() {
            hit = y
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: x, y: size.height - y), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                    clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) {
                    window.sendEvent(event)
                }
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            y += 5
        }
        return hit
    }

    @Test("點電腦清單的勾選框：寫進偏好；不支援的那台點不了")
    func theCheckboxWritesThePreference() throws {
        let s = store()
        let list = MachineChecklist(store: s).frame(width: 344)
        // 清單順序：這台、lab-box、spare-box、ssh-only-host、win-desktop。一列一列往下點，
        // 每次跳過剛點到的那一格。
        var from: CGFloat = 2
        for (key, expected) in [("", false), ("rex:demo-2", true), ("rex:demo-3", true),
                                ("rex:demo-1", false)] {
            let before = s.preferences.shownMachines?[key]
            from = clickColumn(list, x: 6, from: from) {
                s.preferences.shownMachines?[key] != before
            } + 14
            #expect(s.preferences.shownMachines?[key] == expected, "\(key)")
        }
        // 不支援的那台夾在中間，一路點過去都沒寫東西。
        #expect(s.preferences.shownMachines?["rex:demo-4"] == nil)

        let again = store()
        clickColumn(MachineChecklist(store: again).frame(width: 344), x: 6, from: 2) { false }
        #expect(again.preferences.shownMachines?["rex:demo-4"] == nil)
    }

    @Test("偏好清單畫在偏好視窗裡")
    func thePreferencesShowTheList() throws {
        func height(_ s: DataStore) -> CGFloat {
            NSHostingController(rootView: PreferencesView(store: s, sounds: []))
                .view.fittingSize.height
        }
        #expect(height(store()) > height(store(nil)) + 40)
    }

    @Test("三個帳號加五台電腦：偏好視窗不超過給它的高度")
    func preferencesFitTheScreen() throws {
        let home = DemoAccounts.temporaryHome()
        defer { DemoAccounts.discard(home) }
        let s = DemoAccounts.store(count: 3, now: Date(), home: home)
        #expect(DemoMachines.apply("offline", to: s, now: Date()))
        #expect(s.machineBoard.choices.count == 5)
        func size(_ cap: CGFloat?) -> CGSize {
            NSHostingController(rootView: PreferencesView(store: s, sounds: [], maxHeight: cap))
                .view.fittingSize
        }
        let natural = size(nil)
        #expect(natural.width == 380)
        let cap = (natural.height - 40).rounded(.down)
        #expect(size(cap) == CGSize(width: 380, height: cap))
        #expect(size(891).height == min(natural.height, 891))
        // 放得下的時候不被撐高。
        #expect(size(5000).height == natural.height)
    }
}

extension SessionListModel {
    /// 只留遠端列來畫（本機列只拿來讓「超過一台」成立）。
    static func onlyRemote(_ m: SessionListModel) -> SessionListModel {
        var copy = m
        copy.sections = PanelSections(m.remote.map(\.row.summary))
        return copy
    }
}
