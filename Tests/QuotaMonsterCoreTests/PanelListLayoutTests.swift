import Testing
import Foundation
@testable import QuotaMonsterCore

@Suite("PanelListLayout —— 分區清單的高度")
struct PanelListLayoutTests {

    typealias L = PanelListLayout
    let plain = L.RowShape()                                   // 34
    let tall = L.RowShape(hasNeedLine: true, hasContextLine: true, detailLines: 2)

    @Test("一列的高度：每一行各加各的")
    func rowHeights() {
        #expect(L.rowHeight(plain) == 34)
        #expect(L.rowHeight(.init(hasNeedLine: true)) == 53)
        #expect(L.rowHeight(.init(hasContextLine: true)) == 51)
        #expect(L.rowHeight(.init(detailLines: 3)) == 88)
        #expect(L.rowHeight(tall) == 106)
    }

    @Test("區標算在高度裡；兩區之間也只有一般的間距")
    func headersAreCounted() {
        // 區標 14 + 間距 8 + 列 34 + 底 10
        #expect(L.mainList(needsYou: [], running: [plain]).content == 66)
        #expect(L.mainList(needsYou: [plain], running: []).content == 66)
        // 14, 34, 14, 34 → 96 + 3×8 + 10
        #expect(L.mainList(needsYou: [plain], running: [plain]).content == 130)
    }

    @Test("兩區都空 → 整塊不畫")
    func emptyMainList() {
        #expect(L.mainList(needsYou: [], running: []) == .none)
    }

    /// 切在列與列之間：不留底部間距（留了會露出下一列的上緣），改接「還有 N 個」那一行。
    @Test("需要你的列全部露出；執行中只露前三列，下面接「還有 N 個」那一行")
    func viewport() {
        let h = L.mainList(needsYou: Array(repeating: plain, count: 6),
                           running: [plain, plain, plain, tall, tall])
        let shown = L.mainList(needsYou: Array(repeating: plain, count: 6),
                               running: [plain, plain, plain])
        #expect(shown.viewport == shown.content)
        #expect(h.viewport == shown.content - L.bottomPadding + L.moreLine)
        #expect(h.content > h.viewport)
        #expect(h.fitted(into: h.viewport)
                == L.Fit(scroll: shown.content - L.bottomPadding, hasMoreLine: true))
    }

    @Test("露出的是前三列，不是最高的三列（捲動從頂端開始）")
    func viewportIsTheFirstThree() {
        let h = L.mainList(needsYou: [], running: [plain, plain, plain, tall])
        #expect(h.viewport == L.mainList(needsYou: [], running: [plain, plain, plain]).content
                - L.bottomPadding + L.moreLine)
    }

    @Test("閒置精簡列：六列以內全部露出，多的捲動")
    func idleList() {
        #expect(L.idleList(rows: 0) == .none)
        #expect(L.idleList(rows: 1).content == 30 && L.idleList(rows: 1).viewport == 30)
        // 6×20 + 5×2 + 10
        #expect(L.idleList(rows: 6).content == 140 && L.idleList(rows: 6).viewport == 140)
        // 超過六列：130 + 「還有 N 個」那一行
        #expect(L.idleList(rows: 30).content == 668 && L.idleList(rows: 30).viewport == 146)
    }

    @Test("每一列的下緣，跨區合在一起")
    func rowBottoms() {
        // 區標 0–14；列 22–56；區標 64–78；列 86–120、128–162
        #expect(L.mainList(needsYou: [plain], running: [plain, plain]).rowBottoms == [56, 120, 162])
        #expect(L.idleList(rows: 3).rowBottoms == [20, 42, 64])
    }

    /// 下緣 [56, 98]（需要你）＋ [162, 204, 246, 288, 330]（執行中），內容 340。
    var crowded: L.Height {
        L.mainList(needsYou: [plain, plain], running: Array(repeating: plain, count: 5))
    }

    @Test("被壓矮時收到整列為止",
          arguments: [(CGFloat(1000), CGFloat(246), true),   // 上限是 viewport（前三列）
                      (262, 246, true), (261, 204, true), (178, 162, true),
                      (177, 98, true), (72, 56, true)] as [(CGFloat, CGFloat, Bool)])
    func fitsWholeRows(available: CGFloat, scroll: CGFloat, more: Bool) {
        #expect(crowded.rowBottoms == [56, 98, 162, 204, 246, 288, 330])
        #expect(crowded.fitted(into: available) == L.Fit(scroll: scroll, hasMoreLine: more))
    }

    @Test("收過一次的高度再收一次不變（畫那一行字的人拿的是收過的高度）")
    func fittedIsStable() {
        for available in stride(from: CGFloat(0), through: 400, by: 1) {
            let once = crowded.fitted(into: available)
            #expect(once.total <= available, "\(available)")
            #expect(crowded.fitted(into: once.total) == once, "\(available)")
        }
    }

    @Test("連一列都放不下：露半列、仍然捲得動；矮到連那一行都放不下就不畫那一行")
    func tooSmallForOneRow() {
        #expect(crowded.fitted(into: 50) == L.Fit(scroll: 34, hasMoreLine: true))
        #expect(crowded.fitted(into: 10) == L.Fit(scroll: 10, hasMoreLine: false))
        #expect(crowded.fitted(into: 0) == L.Fit(scroll: 0, hasMoreLine: false))
    }

    @Test("全部的列都放得下：只少了底部間距就不寫那一行")
    func allRowsFit() {
        let h = L.mainList(needsYou: [], running: [plain])     // 下緣 56、內容 66
        #expect(h.fitted(into: 1000) == L.Fit(scroll: 66, hasMoreLine: false))
        #expect(h.fitted(into: 60) == L.Fit(scroll: 60, hasMoreLine: false))
        #expect(L.Height.none.fitted(into: 100) == L.Fit(scroll: 0, hasMoreLine: false))
    }

    @Test("看不到的列數：跨區合計，捲下去就少，捲到底是 0")
    func hiddenRows() {
        #expect(crowded.hiddenRows(offset: 0, visible: 246) == 2)
        #expect(crowded.hiddenRows(offset: 0, visible: 56) == 6)
        #expect(crowded.hiddenRows(offset: 42, visible: 246) == 1)
        #expect(crowded.hiddenRows(offset: 94, visible: 246) == 0)
        #expect(crowded.hiddenRows(offset: -20, visible: 246) == 2)   // 回彈
    }
}
