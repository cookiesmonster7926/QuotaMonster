import Testing
import Foundation
@testable import QuotaMonsterCore

/// 等你／可以看／執行中／閒置，加上釘選與「先放著」在分區上的效果。
private enum Rows {
    static let finish = SessionFinish(sessionId: "s",
                                      finishedAt: Date(timeIntervalSince1970: 1_000_000),
                                      ranFor: 60)
    static let decide = TurnHeadline(kind: .decide, text: "甲", turn: .ended)
    static let look = TurnHeadline(kind: .look, text: "乙", turn: .ended)
    static let notMe = TurnHeadline(kind: .noNeed, text: "丙", turn: .ended)

    static func row(_ id: String, _ status: SessionRowStatus = .idle, needsHuman: Bool = false,
                    headline: TurnHeadline? = nil, aside: Bool = false,
                    pin: Int? = nil) -> PanelRowSummary {
        PanelRowSummary(id: id, status: status, needsHuman: needsHuman, headline: headline,
                        idleSeconds: 0, isSetAside: aside, pinOrder: pin)
    }
}

private func ids(_ rows: [PanelRowSummary]) -> [String] { rows.map(\.id) }

@Suite("PanelSections —— 等你與可以看分開")
struct PanelLookSectionsTests {

    @Test("等你只剩在等你的與要你決定的；要你看與剛做完歸可以看")
    func lookIsSeparate() {
        let s = PanelSections([
            Rows.row("done", .finished(Rows.finish)),
            Rows.row("look", headline: Rows.look),
            Rows.row("decide", headline: Rows.decide),
            Rows.row("wait", needsHuman: true, headline: Rows.look),
            Rows.row("doneLook", .finished(Rows.finish), headline: Rows.look),
            Rows.row("doneDecide", .finished(Rows.finish), headline: Rows.decide),
            Rows.row("doneNo", .finished(Rows.finish), headline: Rows.notMe),
            Rows.row("run", .busy),
        ])
        #expect(ids(s.needsYou) == ["decide", "wait", "doneDecide"])
        // 只因為剛做完的排在有寫「需要你看」的後面。
        #expect(ids(s.look) == ["look", "doneLook", "done"])
        #expect(ids(s.running) == ["run"])
        #expect(ids(s.idle) == ["doneNo"])
        #expect(s.waitingCount == 3 && s.lookCount == 3 && s.runningCount == 1
                && s.idleCount == 1)
    }

    @Test("先放著：要你決定與可以看的歸閒置；在等你的不理它")
    func setAsideGoesIdle() {
        let s = PanelSections([
            Rows.row("decide", headline: Rows.decide, aside: true),
            Rows.row("look", headline: Rows.look, aside: true),
            Rows.row("done", .finished(Rows.finish), aside: true),
            Rows.row("wait", needsHuman: true, headline: Rows.decide, aside: true),
            Rows.row("run", .busy, aside: true),
        ])
        #expect(ids(s.idle) == ["decide", "look", "done"])
        #expect(ids(s.needsYou) == ["wait"])
        #expect(s.look.isEmpty)
        // 不是那兩區的列，旗標沒有作用。
        #expect(ids(s.running) == ["run"])
    }

    @Test("釘選的不在下面重複，照釘的先後排；各區的計數照樣含它們")
    func pinnedIsListedOnce() {
        let s = PanelSections([
            Rows.row("run", .busy, pin: 1),
            Rows.row("wait", needsHuman: true, pin: 0),
            Rows.row("look", headline: Rows.look, pin: 2),
            Rows.row("aside", headline: Rows.decide, aside: true, pin: 3),
            Rows.row("other", headline: Rows.decide),
            Rows.row("run2", .busy),
        ])
        #expect(ids(s.pinned) == ["wait", "run", "look", "aside"])
        #expect(ids(s.needsYou) == ["other"])
        #expect(ids(s.running) == ["run2"])
        #expect(s.look.isEmpty && s.idle.isEmpty)
        #expect(ids(s.waiting) == ["wait", "other"])
        #expect(s.waitingCount == 2)
        #expect(s.runningCount == 2)
        #expect(s.lookCount == 1)
        #expect(s.idleCount == 1)
        // 閒置摘要列只講清單上的閒置列。
        #expect(s.idleSummary.total == 0)
    }

    @Test("總計行：等你、執行、可以看、閒置")
    func totals() {
        let s = PanelSections([
            Rows.row("wait", needsHuman: true, pin: 0), Rows.row("look", headline: Rows.look),
            Rows.row("run", .busy), Rows.row("run2", .busy), Rows.row("a"), Rows.row("b"),
            Rows.row("c"),
        ])
        #expect(PanelCaption.totals(s) == "1 等你 · 2 執行 · 1 可以看 · 3 閒置")
    }

    @Test("簡易版面第一行：等你、執行、可以看，數字含釘選的")
    func simpleNow() {
        let now = PanelCaption.simpleNow(PanelSections([
            Rows.row("wait", needsHuman: true, pin: 0), Rows.row("run", .busy, pin: 1),
            Rows.row("run2", .busy), Rows.row("look", headline: Rows.look, pin: 2),
            Rows.row("a"),
        ]))
        #expect(now.waiting == "1 等你")
        #expect(now.rest == " · 2 執行 · 1 可以看")
    }

    @Test("簡易版面第一行：0 的不寫")
    func simpleNowSkipsZeros() {
        let running = PanelCaption.simpleNow(PanelSections([Rows.row("run", .busy)]))
        #expect(running.waiting == "")
        #expect(running.rest == "1 執行")
        let waiting = PanelCaption.simpleNow(PanelSections([Rows.row("w", needsHuman: true)]))
        #expect(waiting.waiting == "1 等你")
        #expect(waiting.rest == "")
        let nothing = PanelCaption.simpleNow(PanelSections([Rows.row("a")]))
        #expect(nothing.waiting == "")
        #expect(nothing.rest == "")
    }

    @Test("簡易版面第二行：總數含每一列、閒置、在跑的 agent；0 的不寫")
    func simpleTotals() {
        let s = PanelSections([
            Rows.row("wait", needsHuman: true, pin: 0), Rows.row("run", .busy),
            Rows.row("a"), Rows.row("aside", headline: Rows.decide, aside: true),
        ])
        #expect(PanelCaption.simpleTotals(s, agents: 5, likely: 0)
                == "4 個 session · 2 閒置 · 5 個 agent 在跑")
        #expect(PanelCaption.simpleTotals(s, agents: 5, likely: 2)
                == "4 個 session · 2 閒置 · 5 個 agent 在跑（其中 2 個推定）")
        #expect(PanelCaption.simpleTotals(PanelSections([Rows.row("run", .busy)]),
                                          agents: 0, likely: 0) == "1 個 session")
    }

    @Test("＋N 個剛出現：只數等你；釘選區裡看得到的不算")
    func newlyAppeared() {
        let shown = PanelSections([Rows.row("a", needsHuman: true),
                                   Rows.row("p", .busy, pin: 0)])
        let current = PanelSections([Rows.row("a", needsHuman: true),
                                     Rows.row("p", needsHuman: true, pin: 0),
                                     Rows.row("b", needsHuman: true),
                                     Rows.row("l", headline: Rows.look)])
        #expect(PanelCaption.newlyAppeared(current: current, shown: shown) == "＋1 個剛出現")
        // 打開時在別區、現在開始等你的釘選列，不用寫。
        let moved = PanelSections([Rows.row("p", needsHuman: true, pin: 0)])
        #expect(PanelCaption.newlyAppeared(current: moved, shown: shown) == nil)
    }
}

@Suite("PanelSectionsFreeze —— 可以看、釘選與先放著")
struct PanelLookFreezeTests {

    @Test("可以看的列打開後不搬家")
    func lookIsFrozen() {
        var freeze = PanelSectionsFreeze()
        let first = freeze.sections(for: [Rows.row("l", headline: Rows.look),
                                          Rows.row("r", .busy)])
        #expect(ids(first.look) == ["l"])
        let later = freeze.sections(for: [Rows.row("l", .busy), Rows.row("r", headline: Rows.look)])
        #expect(ids(later.look) == ["l"])
        #expect(ids(later.running) == ["r"])
    }

    @Test("按先放著：那一列立刻到閒置的最後，其他列不動")
    func setAsideMovesAtOnce() {
        var freeze = PanelSectionsFreeze()
        _ = freeze.sections(for: [Rows.row("a", headline: Rows.decide),
                                  Rows.row("b", headline: Rows.decide),
                                  Rows.row("c", .busy), Rows.row("i")])
        // 同一拍裡別的列狀態也變了：它們不動。
        let after = freeze.sections(for: [Rows.row("a", headline: Rows.decide, aside: true),
                                          Rows.row("b", .busy),
                                          Rows.row("c", needsHuman: true), Rows.row("i")])
        #expect(ids(after.needsYou) == ["b"])
        #expect(ids(after.running) == ["c"])
        #expect(ids(after.idle) == ["i", "a"])
    }

    @Test("打開後才講完的列，按先放著也立刻移走")
    func setAsideFromAnotherSection() {
        var freeze = PanelSectionsFreeze()
        _ = freeze.sections(for: [Rows.row("a", .busy), Rows.row("i")])
        _ = freeze.sections(for: [Rows.row("a", headline: Rows.decide), Rows.row("i")])
        let after = freeze.sections(for: [Rows.row("a", headline: Rows.decide, aside: true),
                                          Rows.row("i")])
        #expect(after.running.isEmpty)
        #expect(ids(after.idle) == ["i", "a"])
    }

    /// 自動失效（回覆換了、又開始跑）不是使用者按的，列不可以自己搬回去。
    @Test("先放著自動失效時列不搬家")
    func expiryDoesNotMove() {
        var freeze = PanelSectionsFreeze()
        _ = freeze.sections(for: [Rows.row("a", headline: Rows.decide, aside: true),
                                  Rows.row("i")])
        let after = freeze.sections(for: [Rows.row("a", headline: Rows.decide), Rows.row("i")])
        #expect(after.needsYou.isEmpty)
        #expect(ids(after.idle) == ["a", "i"])
    }

    @Test("按圖釘：那一列立刻進釘選；取消時回到該區最後；其他列不動")
    func pinningMovesAtOnce() {
        var freeze = PanelSectionsFreeze()
        _ = freeze.sections(for: [Rows.row("a", .busy), Rows.row("b", .busy),
                                  Rows.row("c", .busy)])
        let pinned = freeze.sections(for: [Rows.row("a", .busy, pin: 0), Rows.row("b"),
                                           Rows.row("c", .busy)])
        #expect(ids(pinned.pinned) == ["a"])
        #expect(ids(pinned.running) == ["b", "c"])
        let unpinned = freeze.sections(for: [Rows.row("a", .busy), Rows.row("b"),
                                             Rows.row("c", .busy)])
        #expect(unpinned.pinned.isEmpty)
        #expect(ids(unpinned.running) == ["b", "c", "a"])
    }

    /// `/clear` 只換編號：新編號要落在同一格。
    @Test("釘選區照釘的先後排，不照出現的先後")
    func pinnedSlotsAreStable() {
        var freeze = PanelSectionsFreeze()
        _ = freeze.sections(for: [Rows.row("a", pin: 0), Rows.row("b", pin: 1),
                                  Rows.row("c", pin: 2)])
        let after = freeze.sections(for: [Rows.row("a", pin: 0), Rows.row("c", pin: 2),
                                          Rows.row("b2", pin: 1)])
        #expect(ids(after.pinned) == ["a", "b2", "c"])
    }
}

@Suite("圖示的 tooltip —— 要決定與可以看分開寫")
struct GlyphTooltipRepliesTests {

    func state(blocked: Int) -> GlyphState {
        GlyphState(fiveHourRemaining: nil, sevenDayRemaining: nil, runningAgents: 0,
                   blockedSessions: blocked, exhausted: false, freshness: .live,
                   quotaThresholds: .standard, gaugeWindows: [.fiveHour, .sevenDay])
    }

    @Test("問 PanelSections：要你決定與可以看分開數，含釘選、不含先放著與已經在等的")
    func counts() {
        let replies = GlyphTooltip.replies([
            Rows.row("d1", headline: Rows.decide), Rows.row("d2", headline: Rows.decide, pin: 0),
            Rows.row("d3", headline: Rows.decide, aside: true),
            Rows.row("w", needsHuman: true, headline: Rows.decide),
            Rows.row("l1", headline: Rows.look, pin: 1), Rows.row("l2", .finished(Rows.finish)),
            Rows.row("l3", headline: Rows.look), Rows.row("n", headline: Rows.notMe),
        ])
        #expect(replies == GlyphTooltip.Replies(decide: 2, look: 3))
    }

    @Test("兩段字各寫各的；0 的那一段不寫")
    func words() {
        #expect(GlyphTooltip.text(state(blocked: 1), replies: .init(decide: 2, look: 3))
                == "0 隻 agent 在跑 · ⚠︎ 1 個 session 在等你 · 2 個回覆在等你決定 · 3 個可以看")
        #expect(GlyphTooltip.text(state(blocked: 0), replies: .init(decide: 1, look: 0))
                == "0 隻 agent 在跑 · 1 個回覆在等你決定")
        #expect(GlyphTooltip.text(state(blocked: 0), replies: .init(decide: 0, look: 1))
                == "0 隻 agent 在跑 · 1 個可以看")
    }
}
