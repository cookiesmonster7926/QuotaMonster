import Testing
import Foundation
@testable import QuotaMonsterCore

@Suite("PanelSections —— 面板分三區")
struct PanelSectionsTests {

    static let finish = SessionFinish(sessionId: "s",
                                      finishedAt: Date(timeIntervalSince1970: 1_000_000),
                                      ranFor: 60)
    static let decide = TurnHeadline(kind: .decide, text: "甲")
    static let look = TurnHeadline(kind: .look, text: "乙")
    static let notMe = TurnHeadline(kind: .noNeed, text: "丙")
    static let day: TimeInterval = 86_400

    func row(_ id: String, _ status: SessionRowStatus = .idle, needsHuman: Bool = false,
             headline: TurnHeadline? = nil, idle: TimeInterval? = 0) -> PanelRowSummary {
        PanelRowSummary(id: id, status: status, needsHuman: needsHuman,
                        headline: headline, idleSeconds: idle)
    }

    func ids(_ rows: [PanelRowSummary]) -> [String] { rows.map(\.id) }

    @Test("在等你的一律第一區，不管列狀態與 headline")
    func waitingGoesFirst() {
        let s = PanelSections([
            row("a", .idle, needsHuman: true),
            row("b", .busy, needsHuman: true),
            row("c", .idle, needsHuman: true, headline: Self.notMe),
        ])
        #expect(ids(s.needsYou) == ["a", "b", "c"])
        #expect(s.running.isEmpty && s.idle.isEmpty)
    }

    @Test("headline 要你決定或要你看、而且沒在跑 → 第一區",
          arguments: [SessionRowStatus.idle, .finished(finish)])
    func headlineGoesFirst(status: SessionRowStatus) {
        let s = PanelSections([row("d", status, headline: Self.decide),
                               row("l", status, headline: Self.look)])
        #expect(ids(s.needsYou) == ["d", "l"])
    }

    /// 在跑的那一輪還沒講完，headline 是上一輪的。
    @Test("在跑的就是執行中，headline 要你也一樣")
    func busyStaysRunning() {
        let s = PanelSections([row("d", .busy, headline: Self.decide),
                               row("l", .busy, headline: Self.look),
                               row("n", .busy)])
        #expect(s.needsYou.isEmpty)
        #expect(ids(s.running) == ["d", "l", "n"])
    }

    @Test("不需要你、或沒有 headline、也沒有完成標記 → 閒置")
    func restIsIdle() {
        let s = PanelSections([row("a", .idle), row("b", .idle, headline: Self.notMe)])
        #expect(ids(s.idle) == ["a", "b"])
        #expect(s.needsYou.isEmpty && s.running.isEmpty)
    }

    /// 完成標記還在＝剛講完、之後沒有再動過。收進閒置區（預設收合）就看不到了。
    @Test("帶完成標記的列歸「需要你」，排在在等你與 headline 的列之後")
    func finishedNeedsYou() {
        let s = PanelSections([
            row("done1", .finished(Self.finish)),
            row("run1", .busy, headline: Self.decide),
            row("wait", .idle, needsHuman: true),
            row("done2", .finished(Self.finish), headline: Self.notMe),
            row("ask", .idle, headline: Self.decide),
            row("run2", .busy),
            row("doneAsk", .finished(Self.finish), headline: Self.look),
            row("idle", .idle),
        ])
        #expect(ids(s.needsYou) == ["wait", "ask", "doneAsk", "done1", "done2"])
        #expect(ids(s.running) == ["run1", "run2"])
        #expect(ids(s.idle) == ["idle"])
        #expect(s.idleSummary.total == 1)
    }

    @Test("區內順序沿用輸入順序，不重排")
    func orderPreserved() {
        let s = PanelSections([
            row("z", .busy), row("y", .idle, idle: 9 * Self.day), row("x", needsHuman: true),
            row("w", .busy), row("v", .idle, idle: 0), row("u", headline: Self.look),
        ])
        #expect(ids(s.needsYou) == ["x", "u"])
        #expect(ids(s.running) == ["z", "w"])
        #expect(ids(s.idle) == ["y", "v"])
    }

    @Test("閒置摘要：總數、超過 3 天、不知道多久，三個分開數")
    func idleSummary() {
        let s = PanelSections([
            row("a", idle: 3 * Self.day),          // 剛好 3 天：不算「超過」
            row("b", idle: 3 * Self.day + 1),
            row("c", idle: 30 * Self.day),
            row("d", idle: nil),
            row("e", idle: .nan),
            row("f", idle: .infinity),
            row("g", idle: -0.4),                  // 時鐘的零頭，就是剛剛
            row("busy", .busy, idle: 9 * Self.day),
        ])
        #expect(s.idleSummary.total == 7)
        #expect(s.idleSummary.stale == 2)
        #expect(s.idleSummary.unknownAge == 3)
    }

    @Test("空輸入")
    func empty() {
        let s = PanelSections([])
        #expect(s.needsYou.isEmpty && s.running.isEmpty && s.idle.isEmpty)
        #expect(s.idleSummary.total == 0)
    }

    @Test("從 LiveSession 組摘要：沿用現有的列狀態與 needsHuman")
    func fromLiveSession() {
        func live(_ status: SessionStatus) -> LiveSession {
            LiveSession(session: ClaudeSession(
                pid: 100, sessionId: "s1", cwd: "/tmp/synthetic/proj",
                startedAt: Date(timeIntervalSince1970: 1_000_000), status: status))
        }
        let waiting = PanelRowSummary(live(.waiting(.permissionPrompt)), finish: nil,
                                      headline: nil, idleSeconds: nil)
        #expect(waiting.id == "s1")
        #expect(waiting.needsHuman)
        let busy = PanelRowSummary(live(.busy), finish: nil, headline: nil, idleSeconds: 5)
        #expect(busy.status == .busy && !busy.needsHuman && busy.idleSeconds == 5)
        // 完成標記壓過註冊表的 busy（`SessionRowStatus`）
        let done = PanelRowSummary(live(.busy), finish: Self.finish,
                                   headline: Self.look, idleSeconds: 1)
        #expect(ids(PanelSections([done]).needsYou) == ["s1"])
    }
}

@Suite("PanelSectionsFreeze —— 面板開著時列不搬家")
struct PanelSectionsFreezeTests {

    func row(_ id: String, _ status: SessionRowStatus, needsHuman: Bool = false,
             idle: TimeInterval? = 0) -> PanelRowSummary {
        PanelRowSummary(id: id, status: status, needsHuman: needsHuman,
                        headline: nil, idleSeconds: idle)
    }

    func ids(_ rows: [PanelRowSummary]) -> [String] { rows.map(\.id) }

    @Test("第一次跟直接分區一模一樣")
    func firstCallMatches() {
        let rows = [row("a", .idle, needsHuman: true), row("b", .busy), row("c", .idle)]
        var freeze = PanelSectionsFreeze()
        #expect(freeze.sections(for: rows) == PanelSections(rows))
    }

    @Test("完成標記：打開那一刻排在後面；面板開著時完成或過期都不換區")
    func finishedIsFrozen() {
        let done = SessionRowStatus.finished(PanelSectionsTests.finish)
        var freeze = PanelSectionsFreeze()
        let first = freeze.sections(for: [row("done", done), row("wait", .idle, needsHuman: true),
                                          row("run", .busy)])
        #expect(ids(first.needsYou) == ["wait", "done"])
        let later = freeze.sections(for: [row("done", .idle), row("wait", .idle, needsHuman: true),
                                          row("run", done)])
        #expect(ids(later.needsYou) == ["wait", "done"])
        #expect(ids(later.running) == ["run"])
    }

    /// 插到剛完成的列前面，會把它們從手指下移走。
    @Test("中途出現的等你列排在整區最後，不插到剛完成的列前面")
    func newAskerGoesToTheEnd() {
        let done = SessionRowStatus.finished(PanelSectionsTests.finish)
        var freeze = PanelSectionsFreeze()
        _ = freeze.sections(for: [row("done", done)])
        let later = freeze.sections(for: [row("new", .idle, needsHuman: true), row("done", done)])
        #expect(ids(later.needsYou) == ["done", "new"])
    }

    @Test("狀態變了、輸入順序也變了：區與順序不動，內容是新的")
    func rowsStayPut() {
        var freeze = PanelSectionsFreeze()
        _ = freeze.sections(for: [row("a", .busy), row("b", .busy), row("c", .idle)])
        let later = freeze.sections(for: [row("b", .idle, needsHuman: true),
                                          row("c", .busy, idle: 4 * 86_400),
                                          row("a", .idle)])
        #expect(ids(later.running) == ["a", "b"])
        #expect(ids(later.idle) == ["c"])
        #expect(later.needsYou.isEmpty)
        #expect(later.running.map(\.needsHuman) == [false, true])   // 不用下標：紅的時候不可以 trap
        #expect(later.idleSummary.stale == 1)
    }

    @Test("中途出現的列照當下歸區、排在最後，之後不再移動")
    func newRows() {
        var freeze = PanelSectionsFreeze()
        _ = freeze.sections(for: [row("a", .busy)])
        let second = freeze.sections(for: [row("new", .busy), row("a", .busy)])
        #expect(ids(second.running) == ["a", "new"])
        let third = freeze.sections(for: [row("new", .idle), row("a", .busy)])
        #expect(ids(third.running) == ["a", "new"])
    }

    @Test("消失的列不畫；回來時回到原位")
    func goneRows() {
        var freeze = PanelSectionsFreeze()
        let all = [row("a", .busy), row("b", .busy), row("c", .busy)]
        _ = freeze.sections(for: all)
        #expect(ids(freeze.sections(for: [all[0], all[2]]).running) == ["a", "c"])
        #expect(ids(freeze.sections(for: all).running) == ["a", "b", "c"])
    }

    @Test("id 重複不會 trap")
    func duplicateIds() {
        var freeze = PanelSectionsFreeze()
        #expect(ids(freeze.sections(for: [row("a", .busy), row("a", .busy)]).running) == ["a", "a"])
    }
}
