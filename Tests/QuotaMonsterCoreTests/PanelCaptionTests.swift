import Testing
import Foundation
@testable import QuotaMonsterCore

@Suite("PanelCaption —— 分區清單上的字")
struct PanelCaptionTests {

    static let now = Date(timeIntervalSince1970: 2_000_000)
    static let done = SessionFinish(sessionId: "s", finishedAt: now.addingTimeInterval(-90),
                                    ranFor: 60)

    func live(_ status: SessionStatus, statusUpdatedAt: Date? = nil) -> LiveSession {
        LiveSession(session: ClaudeSession(pid: 1, sessionId: "s", cwd: "/synthetic/demo",
                                           startedAt: Self.now.addingTimeInterval(-9_000),
                                           status: status, statusUpdatedAt: statusUpdatedAt))
    }

    func line(_ status: SessionStatus, finish: SessionFinish? = nil,
              headline: TurnHeadline? = nil, stalled: Int = 0) -> String? {
        PanelCaption.needLine(session: live(status), finish: finish,
                              headline: headline, stalledAgents: stalled)
    }

    static let decide = TurnHeadline(kind: .decide, text: "甲")
    static let look = TurnHeadline(kind: .look, text: "乙")
    static let notMe = TurnHeadline(kind: .noNeed, text: "丙")

    @Test("要你決定／要你看的 headline 照寫")
    func headlines() {
        #expect(line(.idle, headline: Self.decide) == "需要你決定：甲")
        #expect(line(.idle, headline: Self.look) == "需要你看：乙")
        #expect(line(.idle, headline: Self.notMe) == nil)
        #expect(line(.idle) == nil)
    }

    @Test("在跑的列不寫上一輪的 headline；有完成標記就不算在跑")
    func staleHeadline() {
        #expect(line(.busy, headline: Self.decide) == nil)
        #expect(line(.shell, finish: Self.done, headline: Self.look) == "需要你看：乙")
    }

    @Test("在等你而沒有 headline：兩種等法，停住的 agent 有幾隻就說幾隻")
    func waiting() {
        #expect(line(.waiting(.permissionPrompt)) == "PERMISSION · 等待你批准一個工具呼叫")
        #expect(line(.waiting(.inputNeeded)) == "INPUT · 它在問你問題")
        #expect(line(.waiting(nil)) == "INPUT · 它在問你問題")
        #expect(line(.waiting(.inputNeeded), stalled: 2)
                == "INPUT · 它在問你問題 · 2 個 agent 跟著停住")
    }

    @Test("在等你又有 headline：要你的那種優先，「不需要你」不可以蓋掉在等你")
    func waitingWithHeadline() {
        #expect(line(.waiting(.inputNeeded), headline: Self.decide) == "需要你決定：甲")
        #expect(line(.waiting(.inputNeeded), headline: Self.notMe) == "INPUT · 它在問你問題")
    }

    @Test("總計行用分區的數字")
    func totals() {
        func row(_ id: String, _ status: SessionRowStatus, needs: Bool = false)
            -> PanelRowSummary {
            PanelRowSummary(id: id, status: status, needsHuman: needs,
                            headline: nil, idleSeconds: 0)
        }
        let s = PanelSections([row("a", .idle, needs: true), row("b", .busy), row("c", .busy),
                               row("d", .idle), row("e", .idle), row("f", .idle)])
        #expect(PanelCaption.totals(s) == "1 需要你 · 2 執行 · 3 閒置")
    }

    @Test("超過三天沒動的後半句：0 個就不寫，不知道的不計入")
    func staleSentence() {
        func sections(_ ages: [TimeInterval?]) -> PanelSections {
            PanelSections(ages.enumerated().map { i, age in
                PanelRowSummary(id: "\(i)", status: .idle, needsHuman: false,
                                headline: nil, idleSeconds: age)
            })
        }
        #expect(PanelCaption.stale(sections([60, nil]).idleSummary) == nil)
        #expect(PanelCaption.stale(sections([4 * 86_400, nil, 60]).idleSummary)
                == "其中 1 個超過 3 天沒動")
    }

    @Test("閒置多久：不知道是「—」，不是 0",
          arguments: [(nil, "—"), (TimeInterval.nan, "—"), (.infinity, "—"),
                      (-5, "不到 1 分"), (59.9, "不到 1 分"), (60, "1 分"), (3_599, "59 分"),
                      (3_600, "1 小時"), (86_399, "23 小時"), (86_400, "1 天"),
                      (12 * 86_400 + 5, "12 天")] as [(TimeInterval?, String)])
    func idleAge(seconds: TimeInterval?, expected: String) {
        #expect(PanelCaption.idleAge(seconds) == expected)
    }

    @Test("閒置秒數：完成標記優先，其次只認註冊表的 idle")
    func idleSeconds() {
        let since = Self.now.addingTimeInterval(-500)
        func s(_ status: SessionStatus, finish: SessionFinish? = nil,
               updated: Date? = since) -> TimeInterval? {
            PanelCaption.idleSeconds(session: live(status, statusUpdatedAt: updated),
                                     finish: finish, now: Self.now)
        }
        #expect(s(.idle) == 500)
        #expect(s(.idle, finish: Self.done) == 90)
        #expect(s(.shell, finish: Self.done) == 90)       // 註冊表黏著，標記壓過它
        #expect(s(.idle, updated: nil) == nil)
        #expect(s(.busy) == nil)
        #expect(s(.waiting(nil)) == nil)
        #expect(s(.idle, updated: Self.now.addingTimeInterval(30)) == 0)   // 時鐘偏移
    }

    @Test("ctx 右側的格子：缺的那一格留空白，有的那一格不換位置")
    func contextCells() {
        func cells(_ percent: Int, tokens: Int?) -> [String]? {
            ContextGauge(StatusLinePayload(sessionId: "s", capturedAt: Self.now,
                                           numbersAnchoredAt: nil, fiveHourDropped: false,
                                           contextUsedPercent: percent,
                                           totalInputTokens: tokens),
                         thresholds: .standard)
                .map { [$0.panelCells.tokens, $0.panelCells.separator, $0.panelCells.window] }
        }
        #expect(cells(90, tokens: 360_000) == ["36 萬", "/", "40 萬"])
        #expect(cells(5, tokens: 21_000) == ["2 萬", "", ""])   // 百分比太低，窗口反推不出來
        #expect(cells(50, tokens: nil) == ["", "", ""])
    }

    @Test("下面還有幾個：0 個就整句不寫")
    func moreBelow() {
        #expect(PanelCaption.moreBelow(3) == "還有 3 個在下面 ▾")
        #expect(PanelCaption.moreBelow(0) == nil)
        #expect(PanelCaption.moreBelow(-1) == nil)
    }

    @Test("＋N 個剛出現：計數減區裡的列數；0 或負的不畫")
    func newlyAppeared() {
        #expect(PanelCaption.newlyAppeared(waiting: 3, shown: 2) == "＋1 個剛出現")
        #expect(PanelCaption.newlyAppeared(waiting: 2, shown: 0) == "＋2 個剛出現")
        #expect(PanelCaption.newlyAppeared(waiting: 2, shown: 2) == nil)
        #expect(PanelCaption.newlyAppeared(waiting: 0, shown: 0) == nil)
        #expect(PanelCaption.newlyAppeared(waiting: 1, shown: 2) == nil)
    }
}
