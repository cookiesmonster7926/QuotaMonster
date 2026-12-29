import Testing
import Foundation
@testable import QuotaMonsterCore

/// 釘選對應、先放著、釘選列內容。資料全部編造。
///
/// `mutating` 的呼叫寫成 `== true`／`== false`：`#expect` 會拆開單獨的方法呼叫，拆了就編不過。
enum PinFixtures {
    static let boot = Date(timeIntervalSince1970: 1_000_000)

    static func session(_ id: String, pid: Int32 = 100, start: TimeInterval = 0,
                        title: String = "示範甲", project: String = "demo",
                        configDir: String? = nil) -> PinnedSession {
        PinnedSession(sessionId: id,
                      process: ProcessIdentity(pid: pid,
                                               startedAt: boot.addingTimeInterval(start)),
                      configDir: configDir, title: title, project: project)
    }

    static func decide(_ text: String, turn: TurnHeadline.Turn = .ended) -> TurnHeadline {
        TurnHeadline(kind: .decide, text: text, turn: turn)
    }

    static func finished(at seconds: TimeInterval) -> SessionRowStatus {
        .finished(SessionFinish(sessionId: "s", finishedAt: boot.addingTimeInterval(seconds),
                                ranFor: 60))
    }

    static func row(_ id: String, _ status: SessionRowStatus = .idle, needsHuman: Bool = false,
                    headline: TurnHeadline? = nil, working: Bool? = nil) -> PanelRowSummary {
        PanelRowSummary(id: id, status: status, needsHuman: needsHuman, headline: headline,
                        idleSeconds: nil, isWorking: working)
    }
}

private typealias F = PinFixtures

@Suite("PinBoard —— 釘選與對應")
struct PinMatchingTests {

    func board(_ sessions: PinnedSession...) -> PinBoard {
        var b = PinBoard()
        for s in sessions { #expect(b.pin(s) == nil) }
        return b
    }

    func ids(_ b: PinBoard) -> [String] { b.pins.map(\.sessionId) }

    @Test("最多 5 個，順序是釘的先後；第 6 個拒絕並說原因")
    func limit() {
        var b = PinBoard()
        for (i, id) in ["e", "d", "c", "b", "a"].enumerated() {
            #expect(b.pin(F.session(id, pid: Int32(i))) == nil)
        }
        #expect(b.pin(F.session("f", pid: 9)) == .full)
        #expect(ids(b) == ["e", "d", "c", "b", "a"])
        #expect(PinRefusal.full.message == "最多釘 5 個")
        b.unpin("d")
        #expect(ids(b) == ["e", "c", "b", "a"])
        #expect(!b.isPinned("d") && b.isPinned("c"))
        #expect(b.pin(F.session("f", pid: 9)) == nil)
        #expect(ids(b) == ["e", "c", "b", "a", "f"])
    }

    @Test("同一個編號或同一個行程不能釘兩次")
    func twice() {
        var b = board(F.session("a"))
        #expect(b.pin(F.session("a", pid: 200)) == .alreadyPinned)
        // `/clear` 之後還沒對應過就按圖釘。
        #expect(b.pin(F.session("a2")) == .alreadyPinned)
        #expect(ids(b) == ["a"])
    }

    @Test("別台電腦的列不能釘")
    func remote() {
        let row = RemoteSessionRow(id: "r", machineKey: "k", machineName: "WIN-DESKTOP",
                                   source: .rex, title: "示範", project: nil, status: .idle,
                                   lastReadAt: F.boot)
        #expect(PinBoard().pin(row) == .otherMachine)
        #expect(PinRefusal.otherMachine.message == "別台電腦的不能釘")
        #expect(PinRefusal.alreadyPinned.message == "已經釘選了")
    }

    @Test("/clear：行程沒換，編號換成新的")
    func cleared() {
        var b = board(F.session("a"), F.session("z", pid: 7))
        let now = [F.session("a2", title: "示範新"), F.session("z", pid: 7)]
        #expect(b.reconcile(sessions: now, rows: []) == true)
        #expect(ids(b) == ["a2", "z"])
        #expect(b.pins.first?.title == "示範新")
        #expect(b.reconcile(sessions: now, rows: []) == false)
    }

    @Test("--resume：編號相同、行程不同，換行程")
    func resumed() {
        var b = board(F.session("a"))
        #expect(b.reconcile(sessions: [F.session("a", pid: 200, start: 50)], rows: []) == true)
        #expect(b.pins.first?.process == F.session("a", pid: 200, start: 50).process)
    }

    @Test("pid 相同但啟動時間不同是別的行程，不可以認")
    func reusedPid() {
        var b = board(F.session("a"))
        #expect(b.reconcile(sessions: [F.session("z", start: 0.002)], rows: []) == false)
        #expect(ids(b) == ["a"])
    }

    @Test("先認編號，認不到才看行程")
    func idWins() {
        var b = board(F.session("a", pid: 1))
        let now = [F.session("b", pid: 1), F.session("a", pid: 2)]
        #expect(b.reconcile(sessions: now, rows: []) == true)
        #expect(ids(b) == ["a"])
        #expect(b.pins.first?.process?.pid == 2)
    }

    @Test("一個 session 只給一個釘選認走")
    func claimedOnce() {
        var b = board(F.session("a", pid: 1), F.session("b", pid: 2))
        // pid 1 那個行程切到 b，pid 2 不見了。
        #expect(b.reconcile(sessions: [F.session("b", pid: 1)], rows: []) == true)
        #expect(ids(b) == ["a", "b"])
        // a 的行程已經是 b 的：作廢。
        #expect(b.pins.map(\.process?.pid) == [nil, 1])
    }

    @Test("註冊表讀不到（nil）或裡面沒有它：存的東西不動")
    func gone() {
        var b = board(F.session("a"))
        let before = b
        #expect(b.reconcile(sessions: nil, rows: []) == false)
        #expect(b.reconcile(sessions: [], rows: []) == false)
        #expect(b == before)
    }

    @Test("標題是空的、設定目錄不知道：留著原本的")
    func unknownFieldsKeepOld() {
        var b = board(F.session("a", configDir: "/tmp/acct-a"))
        #expect(b.reconcile(sessions: [F.session("a", title: "")], rows: []) == false)
        #expect(b.pins.first?.title == "示範甲")
        #expect(b.pins.first?.configDir == "/tmp/acct-a")
        #expect(b.reconcile(sessions: [F.session("a", configDir: "/tmp/acct-b")], rows: []) == true)
        #expect(b.pins.first?.configDir == "/tmp/acct-b")
    }

    @Test("從 LiveSession 建：行程、工作目錄名照註冊表")
    func fromLiveSession() {
        let live = LiveSession(session: ClaudeSession(
            pid: 100, sessionId: "a", cwd: "/tmp/synthetic/demo", startedAt: F.boot,
            status: .idle))
        #expect(PinnedSession(live, title: "示範甲", configDir: nil) == F.session("a"))
    }
}

@Suite("PinBoard —— 先放著")
struct SetAsideTests {

    func aside(_ row: PanelRowSummary) -> PinBoard {
        var b = PinBoard()
        #expect(b.setAside(row) == true)
        return b
    }

    func isAside(_ b: PinBoard, _ row: PanelRowSummary) -> Bool {
        b.apply(to: [row]).first?.isSetAside == true
    }

    let ask = F.row("a", headline: F.decide("甲"))

    @Test("只給需要你決定與可以看的列；等權限、問問題、執行中、不需要你的不給")
    func eligibility() {
        var b = PinBoard()
        #expect(b.setAside(F.row("w", needsHuman: true, headline: F.decide("甲"))) == false)
        #expect(b.setAside(F.row("r", .busy)) == false)
        #expect(b.setAside(F.row("n", headline: TurnHeadline(kind: .noNeed, text: "丙"))) == false)
        #expect(b.setAside(F.row("i")) == false)
        #expect(b.setAside.isEmpty)
        #expect(b.setAside(F.row("d", headline: F.decide("甲"))) == true)
        #expect(b.setAside(F.row("l", headline: TurnHeadline(kind: .look, text: "乙"))) == true)
        #expect(b.setAside(F.row("f", F.finished(at: 5))) == true)
    }

    @Test("同一則回覆：一直放著，也不用重寫檔案")
    func sameReply() {
        var b = aside(ask)
        #expect(isAside(b, ask))
        #expect(b.reconcile(sessions: nil, rows: [ask]) == false)
        #expect(PanelSections(b.apply(to: [ask])).idle.map(\.id) == ["a"])
    }

    @Test("回覆換了（內文或種類）：失效並清掉",
          arguments: [F.decide("乙"), TurnHeadline(kind: .look, text: "甲", turn: .ended)])
    func replyChanged(headline: TurnHeadline) {
        var b = aside(ask)
        let next = F.row("a", headline: headline)
        // 還沒對應過也不可以把新的那一則當成放著。
        #expect(!isAside(b, next))
        #expect(b.reconcile(sessions: nil, rows: [next]) == true)
        #expect(b.setAside.isEmpty)
    }

    @Test("沒寫標記的用完成時間認")
    func finishTime() {
        let done = F.row("a", F.finished(at: 5))
        var b = aside(done)
        #expect(isAside(b, done))
        #expect(b.reconcile(sessions: nil, rows: [done]) == false)
        let again = F.row("a", F.finished(at: 90))
        #expect(!isAside(b, again))
        #expect(b.reconcile(sessions: nil, rows: [again]) == true)
        #expect(b.setAside.isEmpty)
    }

    @Test("暫時讀不到回覆（沒標記、沒完成、沒在跑）：不是換了，留著")
    func unknownReplyKeeps() {
        var b = aside(ask)
        #expect(b.reconcile(sessions: nil, rows: [F.row("a")]) == false)
        #expect(isAside(b, ask))
    }

    @Test("看不到那一列：不是證據，留著")
    func absentKeeps() {
        var b = aside(ask)
        #expect(b.reconcile(sessions: nil, rows: []) == false)
        #expect(b.setAside.count == 1)
    }

    @Test("又開始跑就失效 —— 回覆還是同一句也一樣")
    func startsRunning() {
        var b = aside(ask)
        let busy = F.row("a", .busy, headline: F.decide("甲"))
        #expect(!isAside(b, busy))
        #expect(b.reconcile(sessions: nil, rows: [busy]) == true)
        #expect(b.setAside.isEmpty)
    }

    /// 註冊表是黏著的：回合停了還報 busy。那時候按的不可以下一拍就失效。
    @Test("按的時候註冊表還報在跑：停下來之後再跑才算又開始跑")
    func stickyRegistry() {
        let sticky = F.row("a", .busy, headline: F.decide("甲"))
        var b = aside(sticky)
        #expect(b.reconcile(sessions: nil, rows: [sticky]) == false)
        #expect(isAside(b, sticky))
        #expect(b.reconcile(sessions: nil, rows: [ask]) == true)     // 記下「停下來過」
        #expect(b.reconcile(sessions: nil, rows: [ask]) == false)
        #expect(b.reconcile(sessions: nil, rows: [sticky]) == true)
        #expect(b.setAside.isEmpty)
    }

    @Test("黏著的 busy 期間使用者又打了字（標記清掉了、也沒有完成標記）：失效")
    func newTurnWhileSticky() {
        var b = aside(F.row("a", .busy, headline: F.decide("甲")))
        #expect(b.reconcile(sessions: nil, rows: [F.row("a", .busy)]) == true)
        #expect(b.setAside.isEmpty)
    }

    @Test("那句之後又動了、或開始等權限：失效",
          arguments: [F.row("a", headline: F.decide("甲", turn: .movedOn)),
                      F.row("a", needsHuman: true, headline: F.decide("甲"))])
    func movedOnOrWaiting(row: PanelRowSummary) {
        var b = aside(ask)
        #expect(!isAside(b, row))
        #expect(b.reconcile(sessions: nil, rows: [row]) == true)
        #expect(b.setAside.isEmpty)
    }

    @Test("紀錄有上限，滿了丟最舊的")
    func bounded() {
        var b = PinBoard()
        for i in 0...PinBoard.setAsideLimit {
            #expect(b.setAside(F.row("s\(i)", headline: F.decide("甲"))) == true)
        }
        #expect(b.setAside.count == PinBoard.setAsideLimit)
        #expect(b.setAside.first?.sessionId == "s1")
    }

    @Test("apply 同時填釘選順序")
    func applyPins() {
        var b = PinBoard()
        #expect(b.pin(F.session("b", pid: 1)) == nil)
        #expect(b.pin(F.session("a", pid: 2)) == nil)
        #expect(b.apply(to: [F.row("a"), F.row("b"), F.row("c")]).map(\.pinOrder) == [1, 0, nil])
    }
}

@Suite("釘選列的內容")
struct PinnedRowTests {

    func board(_ ids: [String]) -> PinBoard {
        var b = PinBoard()
        for (i, id) in ids.enumerated() {
            #expect(b.pin(F.session(id, pid: Int32(i), title: "標題\(id)")) == nil)
        }
        return b
    }

    func state(_ row: PanelRowSummary, _ waiting: WaitingFor? = nil) -> PinnedRow.State? {
        board(["a"]).pinnedRows(live: [PinLiveDetail(row: row, waitingFor: waiting)])
            .first?.state
    }

    @Test("狀態：執行中、等你（附等什麼）、做完了、閒置")
    func states() {
        #expect(state(F.row("a", .busy)) == .running)
        #expect(state(F.row("a", needsHuman: true), .permissionPrompt) == .waiting(.permission))
        #expect(state(F.row("a", needsHuman: true), .inputNeeded) == .waiting(.input))
        #expect(state(F.row("a", needsHuman: true)) == .waiting(.input))
        #expect(state(F.row("a", headline: F.decide("甲"))) == .waiting(.decision("甲")))
        #expect(state(F.row("a", headline: TurnHeadline(kind: .look, text: "乙")))
                == .done(note: "乙"))
        #expect(state(F.row("a", F.finished(at: 1))) == .done(note: nil))
        #expect(state(F.row("a", F.finished(at: 1),
                            headline: TurnHeadline(kind: .noNeed, text: "丙")))
                == .done(note: nil))
        #expect(state(F.row("a")) == .idle)
    }

    @Test("先放著的釘選列是閒置")
    func setAsideIsIdle() {
        let done = F.row("a", F.finished(at: 1))
        var b = board(["a"])
        #expect(b.setAside(done) == true)
        #expect(b.pinnedRows(live: [PinLiveDetail(row: done)]).first?.state == .idle)
    }

    @Test("認不到的是已關閉：位置留著、用存下來的標題；讀不到是不知道")
    func closedAndUnknown() {
        let b = board(["a", "b", "c"])
        let rows = b.pinnedRows(live: [PinLiveDetail(row: F.row("c", .busy)),
                                       PinLiveDetail(row: F.row("a", .busy))])
        #expect(rows.map(\.id) == ["a", "b", "c"])
        #expect(rows.map(\.state) == [.running, .closed, .running])
        #expect(rows.map(\.title) == ["標題a", "標題b", "標題c"])
        #expect(rows.map(\.project) == ["demo", "demo", "demo"])
        #expect(b.pinnedRows(live: nil).map(\.state) == [.unknown, .unknown, .unknown])
        #expect(b.pinnedRows(live: []).map(\.state) == [.closed, .closed, .closed])
    }

    @Test("agent 幾個在跑幾個做完、ctx、工單進度；不知道是 nil 不是 0")
    func numbers() {
        func node(_ state: AgentRunState, _ children: [AgentNode] = []) -> AgentNode {
            AgentNode(meta: AgentMeta(agentId: "x", agentType: "demo", description: "示範",
                                      spawnDepth: 1),
                      runState: state, children: children)
        }
        let tree = AgentTree(
            sessionId: "a",
            agents: [node(.likelyRunning, [node(.finished)]), node(.unknown), node(.finished)],
            workflows: [WorkflowGroup(workflowId: "w", latestPhase: nil,
                                      agents: [node(.running), node(.finished)])])
        var row = F.row("a", .busy)
        row.tickets = RowTicketProgress(done: 9, total: 10, running: nil)
        let b = board(["a"])
        let full = b.pinnedRows(live: [PinLiveDetail(row: row, tree: tree)])
        #expect(full.first?.agents == .init(running: 2, done: 3))
        #expect(full.first?.tickets == RowTicketProgress(done: 9, total: 10, running: nil))
        let bare = b.pinnedRows(live: [PinLiveDetail(row: F.row("a", .busy))])
        #expect(bare.first?.agents == nil)
        #expect(bare.first?.tickets == nil)
    }
}

@Suite("取消時認行程")
struct PinUnpinByProcessTests {

    private func session(_ id: String, _ process: ProcessIdentity?) -> PinnedSession {
        PinnedSession(sessionId: id, process: process, configDir: nil, title: "示範", project: "demo")
    }

    @Test("行程不知道時只認編號：其他沒有行程的釘選不動")
    func unknownProcess() throws {
        // 沒有行程的釘選只會從存檔讀進來（或被 `reconcile` 作廢），`pin` 做不出兩筆。
        let json = """
        {"pins":[{"sessionId":"x","title":"示範","project":"demo"},
                 {"sessionId":"y","title":"示範","project":"demo"}]}
        """
        var board = try JSONDecoder().decode(PinBoard.self, from: Data(json.utf8))
        board.unpin("z", process: nil, live: [])
        #expect(board.pins.map(\.sessionId) == ["x", "y"])
    }

    @Test("編號對得到時只取消那一筆")
    func idWins() {
        let p = ProcessIdentity(pid: 1, startedAt: Date(timeIntervalSince1970: 1))
        let q = ProcessIdentity(pid: 2, startedAt: Date(timeIntervalSince1970: 1))
        var board = PinBoard()
        #expect(board.pin(session("x", p)) == nil)
        #expect(board.pin(session("y", q)) == nil)
        board.unpin("x", process: q, live: [])
        #expect(board.pins.map(\.sessionId) == ["y"])
    }
}
