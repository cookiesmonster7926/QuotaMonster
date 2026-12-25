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

    @Test("需要你的列全部露出；執行中只露前三列")
    func viewport() {
        let h = L.mainList(needsYou: Array(repeating: plain, count: 6),
                           running: [plain, plain, plain, tall, tall])
        let shown = L.mainList(needsYou: Array(repeating: plain, count: 6),
                               running: [plain, plain, plain])
        #expect(h.viewport == shown.content)
        #expect(h.content > h.viewport)
    }

    @Test("露出的是前三列，不是最高的三列（捲動從頂端開始）")
    func viewportIsTheFirstThree() {
        let h = L.mainList(needsYou: [], running: [plain, plain, plain, tall])
        #expect(h.viewport == L.mainList(needsYou: [], running: [plain, plain, plain]).content)
    }

    @Test("閒置精簡列：六列以內全部露出，多的捲動")
    func idleList() {
        #expect(L.idleList(rows: 0) == .none)
        #expect(L.idleList(rows: 1) == .init(content: 30, viewport: 30))
        // 6×20 + 5×2 + 10
        #expect(L.idleList(rows: 6) == .init(content: 140, viewport: 140))
        #expect(L.idleList(rows: 30) == .init(content: 668, viewport: 140))
    }
}
