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

    let now = Date(timeIntervalSince1970: 2_000_000)

    func tempStore() -> DataStore {
        DataStore(home: FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-list-\(UUID().uuidString)"))
    }

    func model(_ scenario: String) -> SessionListModel {
        let state = PanelListState()
        state.synthetic = DemoSections.items(scenario, now: now)
        state.expanded = DemoSections.expansion(scenario)
        return SessionListModel(store: tempStore(), state: state)
    }

    func measured(_ view: some View) -> CGFloat {
        NSHostingController(rootView: view.frame(width: 380)).view.fittingSize.height
    }

    /// `StatusItemController` 在打開與關閉面板時呼叫這兩支；分區怎麼凍在 Core 有自己的測試。
    @Test("open 之後列不搬家；close 之後照新的分、展開的區收合回去",
          arguments: [PanelListLayout.Expansion.running, .look, .idle])
    func openAndClose(expanded: PanelListLayout.Expansion) {
        let mixed = DemoSections.items("mixed", now: now)!
        let state = PanelListState()
        state.open(with: mixed)
        state.expanded = expanded
        let onlyRunning = Array(mixed[2...4])
        #expect(state.sections(for: onlyRunning).running.count == 3)
        // 同一批列，現在全部拿掉完成／headline 之後歸區不同的那一種：換成另一個情境的同 id。
        let calm = DemoSections.items("calm", now: now)!       // id demo-1 這次是執行中
        #expect(state.sections(for: calm).needsYou.count == 1)  // 凍住時仍在「需要你」
        state.close()
        #expect(state.sections(for: calm).running.count == 1)
        #expect(state.expanded == .nothing)
    }

    @Test("按一區展開它、收起別區；再按一次收合")
    func oneAreaAtATime() {
        let state = PanelListState()
        state.toggle(.look)
        #expect(state.expanded == .look)
        state.toggle(.idle)
        #expect(state.expanded == .idle)
        state.toggle(.idle)
        #expect(state.expanded == .nothing)
    }

    @Test("需要你＋執行中", arguments: ["mixed", "calm", "crowded", "finished"])
    func mainList(scenario: String) {
        let m = model(scenario)
        let view = MainSectionsContent(model: m, now: now, contextThresholds: .standard)
        #expect(measured(view) == m.lists.mainContent)
    }

    @Test("有工單進度的列高一行，估算與畫出來的一樣")
    func ticketLine() throws {
        let item = try #require(DemoSections.items("mixed", now: now)!.first { $0.tickets != nil })
        var bare = item
        bare.tickets = nil
        #expect(item.shape.hasTicketLine && !bare.shape.hasTicketLine)
        #expect(item.summary.tickets == item.tickets)
        func row(_ item: SessionListItem) -> CGFloat {
            measured(SessionRow(session: item.session, title: item.title, tree: item.tree,
                                context: item.context, finish: item.finish,
                                tickets: item.tickets, now: now, contextThresholds: .standard,
                                pinning: RowPinning(item: item, act: { _ in })))
        }
        #expect(row(item) - row(bare) == PanelListLayout.detailLine)
        #expect(row(item) == PanelListLayout.rowHeight(item.shape))
    }

    @Test("可以看與閒置的精簡列、合成行", arguments: ["mixed", "crowded", "finished"])
    func compactRows(scenario: String) {
        let m = model(scenario)
        for (area, rows) in [(PanelListLayout.Expansion.look, m.sections.look),
                             (.idle, m.sections.idle)] {
            #expect(rows.count > 0)
            let view = CompactRowsContent(model: m, area: area, now: now)
            #expect(measured(view) == PanelListLayout.idleList(rows: rows.count).content)
        }
        for expanded in [PanelListLayout.Expansion.nothing, .look, .idle] {
            let summary = CombinedSummaryRow(lookCount: m.sections.look.count,
                                             idle: m.sections.idleSummary,
                                             expanded: expanded) { _ in }
            #expect(measured(summary) == PanelListLayout.combinedLine)
        }
    }

    @Test("執行中那一行", arguments: [false, true])
    func runningLine(expanded: Bool) {
        let line = RunningLine(count: 12, expanded: expanded) {}
        #expect(measured(line) == PanelListLayout.runningLine)
    }

    func shipped(_ m: SessionListModel) -> NSHostingController<some View> {
        NSHostingController(rootView: SessionLists(
            model: m, now: now, contextThresholds: .standard, toggle: { _ in }).frame(width: 380))
    }

    /// 出貨的那一塊（三個 `ScrollView`）被版面壓矮時，實際佔的高度就是 Core 分出來的高度。
    @Test("壓矮的清單照 Core 的分配", arguments: ["crowded", "expanded", "look", "running"],
          [CGFloat(900), 700, 500, 355, 300, 150])
    func squeezedLists(scenario: String, available: CGFloat) {
        let m = model(scenario)
        let plan = m.lists.fitted(into: available)
        #expect(shipped(m).sizeThatFits(in: CGSize(width: 380, height: available)).height
                == plan.total)
    }

    @Test("高度不受限時，出貨的清單是自然高度",
          arguments: ["crowded", "calm", "finished", "mixed", "look", "expanded", "running"])
    func naturalLists(scenario: String) {
        let m = model(scenario)
        #expect(shipped(m).view.fittingSize.height == m.lists.natural)
    }

    /// `expanded` 曾經把「執行中」整區收掉、閒置卻露六列（優先順序反了）。
    @Test("展開閒置：上半 5 列全在，閒置至少 2 列")
    func expandedKeepsTheUpperHalf() {
        let lists = model("expanded").lists
        #expect(lists.needsYou.rowBottoms.count == 2 && lists.running.rowBottoms.count == 3)
        // 剛好夠：上半的自然高度＋合成行＋閒置兩列與那一行。
        let available = lists.mainViewport + PanelListLayout.combinedLine + 42
            + PanelListLayout.moreLine
        let plan = lists.fitted(into: available)
        #expect(!plan.needsYou.hasMoreLine && !plan.running.hasMoreLine)
        #expect(lists.list.rowBottoms.filter { $0 <= plan.list.scroll }.count == 2)
    }

    /// `crowded` 曾經讓「需要你」露四張、「執行中 12」一列都捲不到。
    @Test("crowded：「需要你」擠滿時，執行中仍至少露一列")
    func crowdedKeepsARunningRow() {
        let lists = model("crowded").lists
        #expect(lists.needsYou.rowBottoms.count == 6 && lists.running.rowBottoms.count == 12)
        // 剛好放得下「需要你四張＋執行中的區標與那一行＋合成行」的高度。
        let available = lists.needsYou.header + lists.needsYou.rowBottoms[3]
            + PanelListLayout.moreLine + lists.gap + lists.running.minimum + lists.summary
        let plan = lists.fitted(into: available)
        #expect(plan.running.scroll >= lists.running.rowBottoms[0])
        #expect(plan.needsYou.scroll >= lists.needsYou.rowBottoms[0])
        #expect(plan.total <= available)
    }

    @Test("面板開著時有人開始等你：數字立刻變，區裡的列不動，差額寫成「＋N 個剛出現」")
    func countsAreNotFrozen() {
        let state = PanelListState()
        let store = tempStore()
        state.open(with: DemoSections.items("calm", now: now)!)      // demo-1 在執行中
        state.synthetic = DemoSections.items("mixed", now: now)      // demo-1 改成要你決定
        let m = SessionListModel(store: store, state: state)
        #expect(m.current.needsYou.count == 2)
        #expect(m.sections.needsYou.count == 1)
        #expect(m.newlyAppeared == "＋1 個剛出現")
    }
}
