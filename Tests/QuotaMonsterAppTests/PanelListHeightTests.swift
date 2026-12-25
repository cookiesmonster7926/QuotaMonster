import Testing
import AppKit
import SwiftUI
@testable import QuotaMonsterApp
@testable import QuotaMonsterCore

/// `PanelListLayout` 的高度是同步估算的；這裡拿真的 view 量來對。
///
/// 估少了，不捲動看得到的那一框會切掉列；估多了，清單下面多一塊空白。
/// 資料是 `--demo-sections` 的合成清單。
@Suite("分區清單的估算高度 — 對得上畫出來的 view")
@MainActor
struct PanelListHeightTests {

    func model(_ scenario: String) -> SessionListModel {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-list-\(UUID().uuidString)")
        let state = PanelListState()
        state.synthetic = DemoSections.items(scenario, now: Date(timeIntervalSince1970: 2_000_000))
        return SessionListModel(store: DataStore(home: home), state: state)
    }

    func measured(_ view: some View) -> CGFloat {
        NSHostingController(rootView: view.frame(width: 380)).view.fittingSize.height
    }

    /// `StatusItemController` 在打開與關閉面板時呼叫這兩支；分區怎麼凍在 Core 有自己的測試。
    @Test("open 之後列不搬家；close 之後照新的分、閒置收合回去")
    func openAndClose() {
        let now = Date(timeIntervalSince1970: 2_000_000)
        let mixed = DemoSections.items("mixed", now: now)!
        let state = PanelListState()
        state.open(with: mixed)
        state.idleExpanded = true
        let onlyRunning = Array(mixed[2...4])
        #expect(state.sections(for: onlyRunning).running.count == 3)
        // 同一批列，現在全部拿掉完成／headline 之後歸區不同的那一種：換成另一個情境的同 id。
        let calm = DemoSections.items("calm", now: now)!       // id demo-1 這次是執行中
        #expect(state.sections(for: calm).needsYou.count == 1)  // 凍住時仍在「需要你」
        state.close()
        #expect(state.sections(for: calm).running.count == 1)
        #expect(state.idleExpanded == false)
    }

    @Test("需要你＋執行中", arguments: ["mixed", "calm", "crowded", "finished"])
    func mainList(scenario: String) {
        let m = model(scenario)
        let view = MainSectionsContent(model: m, now: Date(timeIntervalSince1970: 2_000_000),
                                       contextThresholds: .standard)
        #expect(measured(view) == m.mainHeight.content)
    }

    @Test("閒置精簡列與摘要列", arguments: ["mixed", "crowded"])
    func idle(scenario: String) {
        let m = model(scenario)
        let rows = IdleRowsContent(model: m, now: Date(timeIntervalSince1970: 2_000_000))
        #expect(measured(rows) == m.idleHeight.content)
        let summary = IdleSummaryRow(summary: m.sections.idleSummary, expanded: false) {}
        #expect(measured(summary) == PanelListLayout.idleSummary)
    }

    /// 出貨的那一塊（`ScrollView`）被版面壓矮時，實際佔的高度就是 Core 算的整列高度。
    @Test("壓矮的清單收到整列＋那一行", arguments: [CGFloat(700), 500, 300])
    func squeezedViewport(available: CGFloat) {
        let m = model("crowded")
        let fit = m.mainHeight.fitted(into: available)
        #expect(fit.hasMoreLine && fit.total < available)        // 前提：真的有東西被收掉
        let view = ListViewport(height: m.mainHeight, offscreen: false) {
            MainSectionsContent(model: m, now: Date(timeIntervalSince1970: 2_000_000),
                                contextThresholds: .standard)
        }
        let hosting = NSHostingController(rootView: view.frame(width: 380))
        #expect(hosting.sizeThatFits(in: CGSize(width: 380, height: available)).height == fit.total)
    }

    @Test("面板開著時有人開始等你：數字立刻變，區裡的列不動，差額寫成「＋N 個剛出現」")
    func countsAreNotFrozen() {
        let now = Date(timeIntervalSince1970: 2_000_000)
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-list-\(UUID().uuidString)")
        let state = PanelListState()
        let store = DataStore(home: home)
        state.open(with: DemoSections.items("calm", now: now)!)      // demo-1 在執行中
        state.synthetic = DemoSections.items("mixed", now: now)      // demo-1 改成要你決定
        let m = SessionListModel(store: store, state: state)
        #expect(m.current.needsYou.count == 2)
        #expect(m.sections.needsYou.count == 1)
        #expect(m.newlyAppeared == "＋1 個剛出現")
    }
}
