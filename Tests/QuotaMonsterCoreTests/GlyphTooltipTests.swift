import Testing
import Foundation
@testable import QuotaMonsterCore

/// 圖示的警示只算註冊表的等待；回覆第一行的「需要你」另外寫成一段。
@Suite("圖示的 tooltip")
struct GlyphTooltipTests {

    func state(blocked: Int, freshness: Freshness = .live) -> GlyphState {
        GlyphState(fiveHourRemaining: 0.5, sevenDayRemaining: 0.25, runningAgents: 2,
                   blockedSessions: blocked, exhausted: false, freshness: freshness,
                   quotaThresholds: .standard, gaugeWindows: [.fiveHour, .sevenDay])
    }

    func row(_ id: String, _ kind: TurnHeadline.Kind?, turn: TurnHeadline.Turn = .ended,
             status: SessionRowStatus = .idle, needsHuman: Bool = false) -> PanelRowSummary {
        PanelRowSummary(id: id, status: status, needsHuman: needsHuman,
                        headline: kind.map { TurnHeadline(kind: $0, text: "示範", turn: turn) },
                        idleSeconds: nil)
    }

    @Test("沒有在等你看的回覆 → 那兩段整個不寫")
    func nothingToReadWritesNothing() {
        #expect(GlyphTooltip.text(state(blocked: 0), replies: .init(decide: 0, look: 0))
                == "5 小時剩 50% · 7 天剩 25% · 2 隻 agent 在跑")
    }

    @Test("有 → 加段，排在「在等你」後面、「已過期」前面")
    func repliesGetTheirOwnSegment() {
        #expect(GlyphTooltip.text(state(blocked: 1, freshness: .expired),
                                  replies: .init(decide: 3, look: 2))
                == "5 小時剩 50% · 7 天剩 25% · 2 隻 agent 在跑 · ⚠︎ 1 個 session 在等你"
                 + " · 3 個回覆在等你決定 · 2 個可以看 · （讀數已過期）")
    }

    @Test("要你決定與要你看分開數；不需要你與沒有標記的不算")
    func countsDecideAndLookOnly() {
        #expect(GlyphTooltip.replies([
            row("a", .decide), row("b", .look), row("c", .noNeed), row("d", nil),
        ]) == .init(decide: 1, look: 1))
    }

    @Test("註冊表已經在等的列不重複算")
    func waitingRowsAreAlreadyCounted() {
        #expect(GlyphTooltip.replies([row("a", .decide, needsHuman: true)])
                == .init(decide: 0, look: 0))
    }

    @Test("已經往下做的那一句不算；沒有結束證據而還在跑的也不算")
    func staleRepliesAreNotCounted() {
        #expect(GlyphTooltip.replies([
            row("a", .decide, turn: .movedOn),
            row("b", .decide, turn: .unsettled, status: .busy),
        ]) == .init(decide: 0, look: 0))
    }

    @Test("講完而註冊表還報在跑的那一句照算 —— 與面板的「等你」同一個判斷")
    func endedTurnCountsEvenWhenTheRegistrySticks() {
        let rows = [row("a", .decide, status: .busy)]
        #expect(GlyphTooltip.replies(rows) == .init(decide: 1, look: 0))
        #expect(PanelSections(rows).needsYou.map(\.id) == ["a"])
    }
}
