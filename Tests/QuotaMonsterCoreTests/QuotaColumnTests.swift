import Testing
import Foundation
@testable import QuotaMonsterCore

/// 面板、簡易版面、選單列要畫哪幾個總量窗口。
@Suite("額度要畫哪幾欄")
struct QuotaColumnTests {

    func usage(noFiveHour: Bool, five: Int? = nil) -> UsageSnapshot {
        UsageSnapshot(fiveHour: five.map { UsageWindow(percent: $0, resetsAt: nil) },
                      sevenDay: UsageWindow(percent: 40, resetsAt: nil),
                      perModel: [:], freshness: .live, fetchedAt: Fixture.now,
                      hasNoFiveHourWindow: noFiveHour)
    }

    @Test("判定沒有 5 小時窗口 → 只畫 7 天，而且它佔主位")
    func noFiveHourWindowDrawsSevenDayOnly() {
        #expect(QuotaColumn.totals(for: usage(noFiveHour: true)) == [.sevenDay])
    }

    @Test("有 5 小時讀數 → 兩欄，5 小時在前")
    func fiveHourComesFirst() {
        #expect(QuotaColumn.totals(for: usage(noFiveHour: false, five: 12))
                == [.fiveHour, .sevenDay])
    }

    @Test("不能斷定沒有（false、讀數缺）→ 照舊兩欄，缺的畫「—」")
    func unknownKeepsBothColumns() {
        #expect(QuotaColumn.totals(for: usage(noFiveHour: false)) == [.fiveHour, .sevenDay])
    }

    @Test("沒有快照 → 照舊兩欄")
    func noSnapshotKeepsBothColumns() {
        #expect(QuotaColumn.totals(for: nil) == [.fiveHour, .sevenDay])
    }

    // ── 面板兩個版面讀的那一份 ────────────────────────────────

    @Test("面板讀的那一份：欄位清單與主欄一起給")
    func theBoardCarriesColumnsAndPrimary() {
        let both = QuotaBoard(usage(noFiveHour: false, five: 12))
        #expect(both.columns == [.fiveHour, .sevenDay])
        #expect(both.primary == .fiveHour)
        let one = QuotaBoard(usage(noFiveHour: true))
        #expect(one.columns == [.sevenDay])
        #expect(one.primary == .sevenDay)
        #expect(QuotaBoard(nil) == QuotaBoard(usage(noFiveHour: false)))
    }

    // ── 選單列的弧照同一份清單 ────────────────────────────────

    @Test("沒有 5 小時窗口 → 圖示只畫 7 天那一條（在外弧）；換完成訊號不可以弄丟")
    func glyphCarriesTheSameList() {
        let g = GlyphState.from(usage: usage(noFiveHour: true), sessions: [],
                                runningAgents: 0, thresholds: .standard)
        #expect(g.gaugeWindows == [.sevenDay])
        #expect(g.with(finishGlow: .fresh).gaugeWindows == [.sevenDay])
    }

    @Test("有 5 小時窗口或沒有快照 → 圖示兩條弧照舊")
    func glyphKeepsTwoArcs() {
        for u in [usage(noFiveHour: false, five: 12), nil] {
            let g = GlyphState.from(usage: u, sessions: [], runningAgents: 0,
                                    thresholds: .standard)
            #expect(g.gaugeWindows == [.fiveHour, .sevenDay])
        }
    }
}
