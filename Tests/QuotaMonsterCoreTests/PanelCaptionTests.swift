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

    @Test("等權限或被問問題時寫它在等什麼，不被上一句回覆蓋掉",
          arguments: [decide, look, notMe,
                      TurnHeadline(kind: .decide, text: "甲", turn: .ended)])
    func waitingBeatsHeadline(headline: TurnHeadline) {
        #expect(line(.waiting(.permissionPrompt), headline: headline)
                == "PERMISSION · 等待你批准一個工具呼叫")
        #expect(line(.waiting(.inputNeeded), headline: headline) == "INPUT · 它在問你問題")
        #expect(line(.waiting(.permissionPrompt), headline: headline, stalled: 3)
                == "PERMISSION · 等待你批准一個工具呼叫 · 3 個 agent 跟著停住")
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
        #expect(PanelCaption.totals(s) == "1 等你 · 2 執行 · 0 可以看 · 3 閒置")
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
        // 先標型別：CI 的編譯器把陣列字面值裡的 `4 * 86_400` 推成 Int，編不過。
        let fourDays: TimeInterval = 4 * 86_400
        #expect(PanelCaption.stale(sections([fourDays, nil, 60]).idleSummary)
                == "（其中 1 個超過 3 天）")
    }

    @Test("可以看的精簡列：只帶「需要你看」後面的字")
    func lookNote() {
        func note(_ headline: TurnHeadline?, _ status: SessionRowStatus = .idle) -> String? {
            PanelCaption.lookNote(headline: headline, status: status)
        }
        #expect(note(Self.look) == "乙")
        #expect(note(Self.look, .finished(Self.done)) == "乙")
        #expect(note(nil, .finished(Self.done)) == nil)
        #expect(note(Self.decide) == nil && note(Self.notMe) == nil)
        // 那一輪之後又動過了：舊的那句話不寫。
        #expect(note(TurnHeadline(kind: .look, text: "乙", turn: .movedOn)) == nil)
    }

    @Test("工單進度那一行：在跑幾張不知道就只寫前半")
    func ticketLine() {
        #expect(PanelCaption.tickets(.init(done: 9, total: 10, running: 2))
                == "工單 9／10 · 2 張在跑")
        #expect(PanelCaption.tickets(.init(done: 9, total: 10, running: nil)) == "工單 9／10")
        // 0 是知道的數字。
        #expect(PanelCaption.tickets(.init(done: 10, total: 10, running: 0))
                == "工單 10／10 · 0 張在跑")
    }

    @Test("展開與收合的字樣")
    func expandToggle() {
        #expect(PanelCaption.expandToggle(false) == "展開 ▸")
        #expect(PanelCaption.expandToggle(true) == "收合 ▾")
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

    func asking(_ ids: [String]) -> PanelSections {
        PanelSections(ids.map {
            PanelRowSummary(id: $0, status: .idle, needsHuman: true,
                            headline: nil, idleSeconds: 0)
        })
    }

    func appeared(_ current: [String], _ shown: [String]) -> String? {
        PanelCaption.newlyAppeared(current: asking(current), shown: asking(shown))
    }

    @Test("＋N 個剛出現：現在要你、但區裡沒列出來的個數")
    func newlyAppeared() {
        #expect(appeared(["a", "b", "c"], ["a", "b"]) == "＋1 個剛出現")
        #expect(appeared(["a", "b"], []) == "＋2 個剛出現")
        #expect(appeared(["a", "b"], ["b", "a"]) == nil)
        #expect(appeared([], []) == nil)
        #expect(appeared(["a"], ["a", "b"]) == nil)
    }

    /// 只比兩邊的數量的話，一進一出會抵銷。
    @Test("一進一出：數量相同也要寫")
    func oneInOneOut() {
        #expect(appeared(["b"], ["a"]) == "＋1 個剛出現")
        #expect(appeared(["c", "d"], ["a", "b", "c"]) == "＋1 個剛出現")
    }

    // ── 徽章 ───────────────────────────────────────────────────

    @Test("在等你的列寫「等你回覆」，不是註冊表那一格的 IDLE")
    func badge() {
        #expect(PanelCaption.badge(.idle, needsHuman: true) == "等你回覆")
        #expect(PanelCaption.badge(.busy, needsHuman: true) == "等你回覆")
        #expect(PanelCaption.badge(.idle, needsHuman: false) == "IDLE")
        #expect(PanelCaption.badge(.busy, needsHuman: false) == "BUSY")
        // 剛完成的那一格畫勾，沒有徽章。
        #expect(PanelCaption.badge(.finished(Self.done), needsHuman: false) == nil)
        #expect(PanelCaption.badge(.finished(Self.done), needsHuman: true) == nil)
    }

    @Test("回合已停在那句話上：註冊表還報在跑也寫；之後又動了就不寫")
    func needLineFollowsTurn() {
        let ended = TurnHeadline(kind: .decide, text: "甲", turn: .ended)
        let old = TurnHeadline(kind: .decide, text: "甲", turn: .movedOn)
        #expect(line(.busy, headline: ended) == "需要你決定：甲")
        #expect(line(.shell, headline: ended) == "需要你決定：甲")
        #expect(line(.idle, headline: old) == nil)
        #expect(line(.waiting(.permissionPrompt), headline: old)
                == "PERMISSION · 等待你批准一個工具呼叫")
    }
}
