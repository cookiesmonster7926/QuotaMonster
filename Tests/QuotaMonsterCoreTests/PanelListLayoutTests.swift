import Testing
import Foundation
@testable import QuotaMonsterCore

@Suite("PanelListLayout —— 分區清單的高度")
struct PanelListLayoutTests {

    typealias L = PanelListLayout
    let plain = L.RowShape()                                   // 34
    let tall = L.RowShape(hasNeedLine: true, hasContextLine: true, detailLines: 2)

    func rows(_ n: Int, _ shape: L.RowShape = L.RowShape()) -> [L.RowShape] {
        Array(repeating: shape, count: n)
    }

    func lists(_ needsYou: [L.RowShape], _ running: [L.RowShape],
               idle: Int = 0, expanded: Bool = false) -> L.Lists {
        L.lists(pinned: 0, needsYou: needsYou, running: running, lookCount: 0, idleCount: idle,
                expanded: expanded ? .idle : .nothing)
    }

    func fit(header: CGFloat = 14, _ scroll: CGFloat, more: Bool) -> L.Fit {
        L.Fit(header: header, scroll: scroll, hasMoreLine: more)
    }

    /// 執行中一列都露不出來時縮成的那一行：只有區標高，沒有捲動區、沒有「還有 N 個」。
    var line: L.Fit { fit(header: L.runningLine, 0, more: false) }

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
        #expect(lists([], [plain]).mainContent == 66)
        #expect(lists([plain], []).mainContent == 66)
        // 14, 34, 14, 34 → 96 + 3×8 + 10
        #expect(lists([plain], [plain]).mainContent == 130)
    }

    @Test("兩區都空 → 整塊不畫")
    func emptyMainList() {
        let empty = lists([], [])
        #expect(empty.mainContent == 0 && empty.natural == 0)
        #expect(empty.fitted(into: 500).total == 0)
    }

    /// 切在列與列之間：不留底部間距（留了會露出下一列的上緣），改接「還有 N 個」那一行。
    @Test("需要你的列全部露出；執行中只露前三列，下面接「還有 N 個」那一行")
    func viewport() {
        let h = lists(rows(6), [plain, plain, plain, tall, tall])
        let shown = lists(rows(6), rows(3))
        #expect(shown.mainViewport == shown.mainContent)
        #expect(h.mainViewport == shown.mainContent - L.bottomPadding + L.moreLine)
        #expect(h.mainContent > h.mainViewport)
        let plan = h.fitted(into: 2000)
        #expect(plan.needsYou == fit(6 * 42, more: false))
        #expect(plan.running == fit(3 * 42, more: true))
        #expect(plan.total == h.mainViewport)
    }

    @Test("露出的是前三列，不是最高的三列（捲動從頂端開始）")
    func viewportIsTheFirstThree() {
        let h = lists([], [plain, plain, plain, tall])
        #expect(h.mainViewport == lists([], rows(3)).mainContent - L.bottomPadding + L.moreLine)
    }

    @Test("閒置精簡列：六列以內全部露出，多的捲動")
    func idleList() {
        #expect(L.idleList(rows: 0) == .none)
        #expect(L.idleList(rows: 1).content == 30 && L.idleList(rows: 1).natural == 30)
        // 6×20 + 5×2 + 10
        #expect(L.idleList(rows: 6).content == 140 && L.idleList(rows: 6).natural == 140)
        // 超過六列：130 + 「還有 N 個」那一行
        #expect(L.idleList(rows: 30).content == 668 && L.idleList(rows: 30).natural == 146)
    }

    @Test("每一列的下緣，各區從自己的捲動區頂端算")
    func rowBottoms() {
        let h = lists([plain], [plain, plain])
        #expect(h.needsYou.rowBottoms == [42])
        #expect(h.running.rowBottoms == [42, 84])
        #expect(L.idleList(rows: 3).rowBottoms == [20, 42, 64])
    }

    @Test("閒置收合：合成行固定佔 26，不影響上半")
    func collapsedIdleOnlyAddsTheSummary() {
        let without = lists(rows(2), rows(5))
        let with = lists(rows(2), rows(5), idle: 30)
        #expect(with.natural == without.natural + L.combinedLine)
        for available in stride(from: CGFloat(100), through: 400, by: 1) {
            let a = without.fitted(into: available), b = with.fitted(into: available + 26)
            #expect(a.needsYou == b.needsYou && a.running == b.running, "\(available)")
        }
    }

    /// 上面全露出、下面還有列的那一段，與分區捲動之前（整份一個捲動區）逐值相同。
    /// 98（需要你 2 列）＋ 8 ＋ 執行中（區標 14、下緣 42 84 126、那一行 16）。
    @Test("只收執行中的時候，高度與原本相同",
          arguments: [(CGFloat(1000), CGFloat(262)), (262, 262), (261, 220), (220, 220),
                      (219, 178), (178, 178)] as [(CGFloat, CGFloat)])
    func onlyRunningIsCut(available: CGFloat, total: CGFloat) {
        #expect(lists(rows(2), rows(5)).fitted(into: available).total == total)
    }

    @Test("整區一列都放不下：「需要你」的區標與「還有 N 個」照畫，執行中縮成一行")
    func headerSurvivesWithoutRows() {
        let h = lists(rows(2), rows(5))
        let plan = h.fitted(into: 135)
        #expect(plan.needsYou == fit(42, more: true))
        #expect(plan.running == line && plan.runningIsLine)
        #expect(plan.total == 94)                               // 72 ＋ 間距 8 ＋ 14
        #expect(h.running.hiddenRows(offset: 0, visible: plan.running.scroll) == 5)
    }

    @Test("執行中縮成一行：省下的高度不讓「需要你」長回第二張")
    func noSecondCardNextToTheRunningLine() {
        // 需要你一列 72 ＋ 間距 8 之後只剩 60，連執行中第一列的名稱（14＋33＋16）都露不出。
        // 需要你兩列要 98 ＋ 8 ＋ 14 ＝ 120，放得下也不長。
        let plan = lists(rows(2), rows(5)).fitted(into: 140)
        #expect(plan.needsYou == fit(42, more: true))
        #expect(plan.running == line && plan.runningIsLine)
    }

    // ── 保底：第一列露不出整列時露名稱那一行 ───────────────────

    @Test("第一列放不下整列：露到名稱那一行為止，不是整區 0 列")
    func firstRowShowsItsNameLine() {
        #expect(L.namePeek == 33)
        let card = L.RowShape(hasNeedLine: true, hasContextLine: true)          // 70
        let h = lists([], rows(3, card))
        // 區標 14 ＋ 名稱 33 ＋ 那一行 16
        #expect(h.fitted(into: 63).running == fit(33, more: true))
        #expect(h.fitted(into: 62).running == line)
    }

    /// 矮螢幕＋遠端區＋閒置展開：以前是執行中 0 列、閒置好幾列。
    @Test("上面有一區一列都沒露出時，展開的閒置最多佔它保底的兩列")
    func idleTakesOnlyItsFloorOverAnEmptyUpperZone() {
        let card = L.RowShape(hasNeedLine: true, hasContextLine: true)          // 70
        let busy = L.RowShape(hasContextLine: true, detailLines: 2)             // 87
        for h in [lists(rows(2, card), [busy] + rows(2), idle: 8, expanded: true),
                  lists(rows(2, card), rows(3, card), idle: 8, expanded: true),
                  lists(rows(1), rows(3), idle: 8, expanded: true),
                  lists(rows(3, card), [], idle: 8, expanded: true),
                  lists([], rows(3, card), idle: 8, expanded: true)] {
            let two = h.list.rowBottoms[1] + L.moreLine
            for available in stride(from: CGFloat(0), through: 900, by: 1) {
                let plan = h.fitted(into: available)
                if !h.needsYou.rowBottoms.isEmpty, plan.needsYou.scroll < L.namePeek {
                    #expect(plan.list.total <= two, "需要你 \(available)")
                }
                if !h.running.rowBottoms.isEmpty, plan.running.scroll < L.namePeek {
                    #expect(plan.list.total <= two, "執行中 \(available)")
                }
            }
        }
    }

    @Test("高度不夠三區都露時，展開那一區的兩列排在執行中的第一列前面")
    func expandedFloorOutranksRunning() {
        let card = L.RowShape(hasNeedLine: true, hasContextLine: true)          // 70
        let busy = L.RowShape(hasContextLine: true, detailLines: 2)             // 87
        let h = lists(rows(2, card), [busy] + rows(2), idle: 8, expanded: true)
        // 合成行 26 ＋ 間距 8 ＋ 需要你一列 108 ＋ 執行中一行 14 ＋ 閒置兩列 58 ＝ 214。
        let plan = h.fitted(into: 234)
        #expect(plan.needsYou == fit(78, more: true))
        #expect(plan.running == line && plan.runningIsLine)
        #expect(plan.list == fit(header: 0, 42, more: true))
        #expect(plan.total == 214)
        // 高一點：閒置保住兩列，多出來的給執行中露第一列的一截。
        #expect(h.fitted(into: 270).running == fit(40, more: true))
        #expect(h.fitted(into: 270).list == fit(header: 0, 42, more: true))
    }

    // ── 每一個非空的區都保底一列 ───────────────────────────────

    @Test("需要你自己放不下：收它的列，執行中仍露第一列")
    func needsYouIsCut() {
        let h = lists(rows(6), rows(3))
        let plan = h.fitted(into: 190)
        // 執行中保底：區標 14 ＋ 一列 42 ＋ 那一行 16 ＝ 72；需要你分到 190 − 8 − 72 ＝ 110 → 一列。
        #expect(plan.needsYou == fit(42, more: true))
        #expect(plan.running == fit(42, more: true))
        #expect(h.needsYou.hiddenRows(offset: 0, visible: plan.needsYou.scroll) == 5)
        #expect(plan.total <= 190)
    }

    /// `--demo-sections crowded` 的形狀：需要你 6 張卡、執行中 12、閒置 30 收合。
    @Test("需要你很多時，執行中仍露得出第一列（它實際的高度）")
    func runningKeepsOneRow() {
        let card = L.RowShape(hasNeedLine: true, hasContextLine: true)          // 70
        let first = L.RowShape(hasContextLine: true, detailLines: 2)            // 87
        let h = lists(rows(6, card), [first] + rows(11, .init(hasContextLine: true)), idle: 30)
        // 需要你三張（14＋234＋16）＋間距＋執行中一列（14＋95＋16）＋合成行。
        // 沒有執行中的保底時，這個高度全給需要你（四張），執行中一列都沒有。
        let plan = h.fitted(into: 264 + 8 + 125 + 26)
        #expect(plan.needsYou == fit(3 * 78, more: true))
        #expect(plan.running == fit(95, more: true))
        #expect(plan.total <= 423)
        // 兩區的保底都放得下（108 ＋ 8 ＋ 125 ＋ 26）之後，兩區永遠各至少一列。
        for available in stride(from: CGFloat(267), through: 1300, by: 1) {
            let p = h.fitted(into: available)
            #expect(p.needsYou.scroll >= 78, "\(available)")
            #expect(p.running.scroll >= 95, "\(available)")
        }
    }

    @Test("兩區的保底放不下時「需要你」優先")
    func needsYouWinsWhenBothCannotFit() {
        let card = L.RowShape(hasNeedLine: true, hasContextLine: true)
        let h = lists(rows(2, card), rows(5))
        // 需要你一列 108 ＋ 間距 8 ＋ 執行中一列 72 ＝ 188
        #expect(h.fitted(into: 188).needsYou == fit(78, more: true))
        #expect(h.fitted(into: 188).running == fit(42, more: true))
        // 整列放不下 → 執行中只露名稱那一截；再矮（需要你之後剩不到 63）就是 0。
        #expect(h.fitted(into: 187).needsYou == fit(78, more: true))
        #expect(h.fitted(into: 187).running == fit(41, more: true))
        #expect(h.fitted(into: 178).needsYou == fit(78, more: true))
        #expect(h.fitted(into: 178).running == line)
    }

    @Test("執行中是空的：不保留任何高度給它")
    func emptyRunningReservesNothing() {
        // 需要你分到整個 190：14 ＋ 三列 126 ＋ 那一行 16 ＝ 156（第四列差 10）。
        let plan = lists(rows(6), []).fitted(into: 190)
        #expect(plan.needsYou == fit(126, more: true))
        #expect(plan.running == .zero)
    }

    @Test("執行中第一列高到放不下：露一截，需要你拿其餘的")
    func tooTallRunningRowIsOnlyPeeked() {
        let card = L.RowShape(hasNeedLine: true, hasContextLine: true)
        let huge = L.RowShape(detailLines: 20)                                  // 394
        let h = lists(rows(6, card), rows(4, huge))
        // 保底＝區標 14 ＋ minPeek 78 ＋ 那一行 16 ＝ 108；需要你分到 500 − 8 − 108 ＝ 384。
        let plan = h.fitted(into: 500)
        #expect(plan.needsYou == fit(4 * 78, more: true))
        #expect(plan.running == fit(492 - 342 - 30, more: true))                // 剩 120 全給它
        #expect(plan.total == 500)
    }

    @Test("矮到什麼列都放不下：「需要你」的區標與「還有 N 個」、執行中那一行仍然在")
    func countsAlwaysVisible() {
        for available in [CGFloat(0), 10, 60, 68] {
            let plan = lists(rows(2), rows(5)).fitted(into: available)
            #expect(plan.needsYou == fit(0, more: true), "\(available)")
            #expect(plan.running == line && plan.runningIsLine, "\(available)")
        }
    }

    // ── 閒置展開 ───────────────────────────────────────────────

    /// `--demo-sections expanded` 的形狀：需要你 2 列、執行中 3 列、閒置 8 個。
    var expandedCase: L.Lists {
        lists([.init(hasNeedLine: true, hasContextLine: true), tall],
              [.init(hasContextLine: true, detailLines: 2), .init(hasContextLine: true),
               .init(hasContextLine: true)],
              idle: 8, expanded: true)
    }

    @Test("上半先拿到自然高度，閒置只拿剩下的（至少兩列）")
    func upperComesFirst() {
        let h = expandedCase
        #expect(h.mainViewport == 451)
        // 451 ＋ 合成行 26 ＋ 閒置兩列 42 ＋ 那一行 16
        let plan = h.fitted(into: 535)
        #expect(plan.needsYou.hasMoreLine == false && plan.running.hasMoreLine == false)
        #expect(plan.needsYou.total + 8 + plan.running.total == 451)
        #expect(plan.list == fit(header: 0, 42, more: true))
        #expect(plan.total == 535)
    }

    @Test("剩下的比兩列多 → 閒置多露，最多六列")
    func idleTakesTheRest() {
        let h = expandedCase
        #expect(h.fitted(into: 561).list == fit(header: 0, 64, more: true))
        #expect(h.fitted(into: 2000).list == fit(header: 0, 130, more: true))
        #expect(h.fitted(into: 2000).total == h.natural)
    }

    @Test("上半比（可用 − 閒置保底）高 → 才收上半的列，閒置仍是兩列")
    func upperIsCutOnlyAboveTheFloor() {
        let h = expandedCase
        let plan = h.fitted(into: 501)
        #expect(plan.needsYou.hasMoreLine == false)
        #expect(plan.running == fit(95 + 59, more: true))      // 執行中 3 列露 2 列
        #expect(h.running.hiddenRows(offset: 0, visible: plan.running.scroll) == 1)
        #expect(plan.list == fit(header: 0, 42, more: true))
        #expect(plan.total <= 501)
    }

    @Test("上半極高：閒置仍有保底的兩列")
    func idleKeepsItsFloor() {
        let h = lists(rows(20), rows(20), idle: 30, expanded: true)
        // 240 ＝ 摘要 30 ＋ 間距 8 ＋ 兩區各一列 144 ＋ 閒置保底 58。
        for available in [CGFloat(240), 500, 800] {
            let plan = h.fitted(into: available)
            #expect(plan.list == fit(header: 0, 42, more: true), "\(available)")
            #expect(plan.total <= available, "\(available)")
        }
    }

    @Test("閒置不到兩列：保底就是它全部")
    func shortIdleFloor() {
        let plan = lists(rows(20), [], idle: 1, expanded: true).fitted(into: 300)
        #expect(plan.list == fit(header: 0, 30, more: false))
    }

    @Test("連保底都放不下：兩個區標先留住，閒置拿剩下的")
    func floorThatDoesNotFit() {
        // 合成行 26 ＋ 間距 8 ＋ 需要你最小 30 ＋ 執行中一行 14 ＝ 78；128 剩 50 給閒置（保底要 58）。
        let plan = lists(rows(2), rows(5), idle: 30, expanded: true).fitted(into: 128)
        #expect(plan.needsYou == fit(0, more: true))
        #expect(plan.running == line)
        #expect(plan.list == fit(header: 0, 20, more: true))
        #expect(plan.total <= 128)
    }

    // ── 很高的列 ───────────────────────────────────────────────

    /// `--probe-panel-clamp --tall` 的形狀：2 列等你、4 列各 20 隻 agent。
    @Test("一列比分到的高度還高：露出它的一截讓人捲，不收到 0 列")
    func veryTallRowIsPartlyShown() {
        let waiting = L.RowShape(hasNeedLine: true)
        let huge = L.RowShape(detailLines: 20)                   // 394
        let plan = lists(rows(2, waiting), rows(4, huge)).fitted(into: 500)
        #expect(plan.needsYou == fit(122, more: false))
        // 500 − (14+122) − 8 − 14 − 16
        #expect(plan.running == fit(326, more: true))
        #expect(plan.total == 500)
        // 整塊只有這一列也一樣。
        #expect(lists([], [huge]).fitted(into: 200).running == fit(170, more: true))
    }

    /// 例外只有第一列：它放不下整列時露名稱那一行（`namePeek`），不然整區一列都沒有。
    @Test("露半列只在剩下的比一張一般的卡還高時；否則收到整列")
    func ordinaryRowsAreNeverSliced() {
        #expect(L.minPeek == 78)
        let card = L.RowShape(hasNeedLine: true, hasContextLine: true)   // 70，一般的卡
        for shape in [plain, card] {
            let h = lists(rows(3, shape), rows(5, shape), idle: 30, expanded: true)
            for available in stride(from: CGFloat(0), through: 900, by: 1) {
                let plan = h.fitted(into: available)
                for (block, f) in [(h.needsYou, plan.needsYou), (h.running, plan.running)] {
                    let namePeekOfFirstRow = f.scroll >= L.namePeek && f.scroll < block.rowBottoms[0]
                    #expect(([0] + block.rowBottoms).contains(f.scroll)
                            || namePeekOfFirstRow || !f.hasMoreLine, "\(available)")
                }
            }
        }
    }

    @Test("收過一次的高度再收一次不變（排版時拿到的是收過的高度）")
    func fittedIsStable() {
        let huge = L.RowShape(detailLines: 20)
        let cases = [lists(rows(2), rows(5)), lists(rows(6), rows(3), idle: 30, expanded: true),
                     lists(rows(2, tall), rows(4, huge), idle: 2, expanded: true),
                     lists([], [huge], idle: 30), expandedCase,
                     lists(rows(6, tall), rows(4, huge), idle: 30, expanded: true),
                     lists(rows(6, tall), [plain] + rows(3, huge)),
                     lists(rows(3, huge), rows(5, tall), idle: 30, expanded: true)]
        for (n, h) in cases.enumerated() {
            let floor = h.fitted(into: 0).total
            for available in stride(from: CGFloat(0), through: 1300, by: 1) {
                let once = h.fitted(into: available)
                #expect(once.total <= max(available, floor), "\(n) \(available)")
                #expect(h.fitted(into: once.total) == once, "\(n) \(available)")
            }
        }
    }

    @Test("全部的列都放得下：只少了底部間距就不寫那一行")
    func allRowsFit() {
        let h = lists([], [plain])                              // 區標 14 ＋ 下緣 42、內容 66
        #expect(h.fitted(into: 1000).running == fit(52, more: false))
        #expect(h.fitted(into: 60).running == fit(46, more: false))
    }

    @Test("看不到的列數：各區自己算，捲下去就少，捲到底是 0")
    func hiddenRows() {
        let block = lists([], rows(5)).running                  // 下緣 42 84 126 168 210
        #expect(block.hiddenRows(offset: 0, visible: 126) == 2)
        #expect(block.hiddenRows(offset: 0, visible: 0) == 5)
        #expect(block.hiddenRows(offset: 42, visible: 126) == 1)
        #expect(block.hiddenRows(offset: 94, visible: 126) == 0)
        #expect(block.hiddenRows(offset: -20, visible: 126) == 2)   // 回彈
    }
}
