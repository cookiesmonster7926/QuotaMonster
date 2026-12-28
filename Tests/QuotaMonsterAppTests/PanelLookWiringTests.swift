import AppKit
import SwiftUI
import Testing
@testable import QuotaMonsterApp
@testable import QuotaMonsterCore

/// 「可以看」跟閒置合成一行、展開的區、執行中縮成的一行接到畫面上的那幾條線。
/// 少接一行，那幾列就整個從面板上消失，或那顆按鈕按了沒反應。
///
/// session 與時間全部是編的；家目錄是暫存目錄；視窗開在螢幕外。
@Suite("面板 —— 可以看、展開、執行中一行的接線")
@MainActor
struct PanelLookWiringTests {

    typealias Area = PanelListLayout.Expansion

    let pixel = PanelQuotaWiringTests()
    let now = Date(timeIntervalSince1970: 2_000_000)

    func tempStore() -> DataStore {
        DataStore(home: FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-look-\(UUID().uuidString)"))
    }

    func item(_ id: String, title: String = "示範：看一下", status: SessionStatus = .idle,
              look: String? = nil) -> SessionListItem {
        SessionListItem(
            session: LiveSession(session: ClaudeSession(
                pid: 100, sessionId: id, cwd: "/tmp/synthetic/demo",
                startedAt: Date(timeIntervalSince1970: 1_000_000), status: status)),
            title: title, tree: nil, context: nil, finish: nil,
            headline: look.map { TurnHeadline(kind: .look, text: $0, turn: .ended) },
            idleSeconds: nil)
    }

    func model(_ items: [SessionListItem], expanded: Area = .nothing) -> SessionListModel {
        let state = PanelListState()
        state.synthetic = items
        state.expanded = expanded
        return SessionListModel(store: tempStore(), state: state)
    }

    func demo(_ scenario: String, expanded: Area = .nothing) -> SessionListModel {
        model(DemoSections.items(scenario, now: now)!, expanded: expanded)
    }

    func differs(_ a: some View, _ b: some View, width: CGFloat = 380,
                 crop: CGRect) throws -> Bool {
        func shot(_ view: some View) throws -> Data {
            try pixel.pixels(view.frame(width: width, height: crop.maxY, alignment: .top),
                             crop: crop)
        }
        return !pixel.same(try shot(a), try shot(b))
    }

    // ── 交給版面的值 ───────────────────────────────────────────

    @Test("只有可以看的列時：有合成行；展開後畫得到那一列")
    func lookRowsAreDrawn() {
        let closed = model([item("demo-look", look: "示範")])
        #expect(closed.sections.needsYou.isEmpty && closed.sections.look.count == 1)
        #expect(closed.lists.summary == PanelListLayout.combinedLine)
        #expect(closed.lists.needsYou.rowBottoms.isEmpty)
        #expect(closed.lists.list == .none)

        let open = model([item("demo-look", look: "示範")], expanded: .look)
        #expect(open.lists.expanded == .look)
        #expect(open.lists.list.rowBottoms.count == 1)
        #expect(open.rows(in: open.sections.look).map(\.id) == ["demo-look"])
    }

    @Test("展開哪一區就把哪一區的列數交給版面")
    func theExpandedAreaReachesTheLayout() {
        let look = demo("mixed", expanded: .look), idle = demo("mixed", expanded: .idle)
        #expect(look.sections.look.count == 3 && idle.sections.idle.count == 8)
        #expect(look.lists.list.rowBottoms.count == 3)
        #expect(idle.lists.list.rowBottoms.count == 8)
        #expect(demo("mixed", expanded: .running).lists.expanded == .running)
    }

    // ── 那一行上的字 ───────────────────────────────────────────

    func summary(stale: Bool = true, expanded: Area = .nothing) -> CombinedSummaryRow {
        let rows = (0..<8).map {
            PanelRowSummary(id: "\($0)", status: .idle, needsHuman: false, headline: nil,
                            idleSeconds: stale ? 10 * 86_400 : 60)
        }
        return CombinedSummaryRow(lookCount: 3, idle: PanelSections(rows).idleSummary,
                                  expanded: expanded) { _ in }
    }

    var line: CGRect { CGRect(x: 0, y: 0, width: 380, height: PanelListLayout.combinedLine) }

    @Test("寬度夠寫「超過 3 天」，窄的時候整段不寫、其餘照舊")
    func theAsideIsDroppedFirst() throws {
        #expect(try differs(summary(), summary(stale: false), crop: line))
        let narrow = CGRect(x: 0, y: 0, width: 260, height: PanelListLayout.combinedLine)
        #expect(!(try differs(summary(), summary(stale: false), width: 260, crop: narrow)))
    }

    @Test("展開的那一半寫收合")
    func theOpenHalfSaysSo() throws {
        #expect(try differs(summary(), summary(expanded: .look), crop: line))
        #expect(try differs(summary(), summary(expanded: .idle), crop: line))
        #expect(try differs(summary(expanded: .look), summary(expanded: .idle), crop: line))
    }

    @Test("清單上的那一行照展開的區寫收合")
    func theListPassesTheExpandedArea() throws {
        func lists(_ m: SessionListModel) -> some View {
            SessionLists(model: m, now: now, contextThresholds: .standard, offscreen: true,
                         toggle: { _ in })
        }
        let closed = demo("mixed"), open = demo("mixed", expanded: .look)
        // 兩邊都給展開時的高度：壓矮的話合成行會位移，不靠那幾個字也「不一樣」。
        let height = open.lists.natural
        let plan = closed.lists.fitted(into: height), opened = open.lists.fitted(into: height)
        let y = plan.needsYou.total + plan.gap + plan.running.total
        #expect(opened.needsYou.total + opened.gap + opened.running.total == y)
        let crop = CGRect(x: 0, y: y, width: 380, height: PanelListLayout.combinedLine)
        func shot(_ m: SessionListModel) throws -> Data {
            try pixel.pixels(lists(m).frame(width: 380, height: height, alignment: .top),
                             crop: crop)
        }
        #expect(!pixel.same(try shot(closed), try shot(open)))
    }

    @Test("清單裡展開可以看，下面畫的是可以看的列")
    func theListDrawsTheExpandedRows() throws {
        func shot(_ look: String) throws -> Data {
            let m = model([item("demo-look", look: look)], expanded: .look)
            let height = m.lists.natural
            let list = m.lists.fitted(into: height).list.total
            #expect(list > 0)
            let view = SessionLists(model: m, now: now, contextThresholds: .standard,
                                    offscreen: true, toggle: { _ in })
            return try pixel.pixels(view.frame(width: 380, height: height, alignment: .top),
                                    crop: CGRect(x: 0, y: height - list, width: 380, height: list))
        }
        #expect(!pixel.same(try shot("甲甲甲甲"), try shot("乙乙乙乙")))
    }

    @Test("可以看的列在標題後面帶那句話，標題再長也看得到；閒置區不帶")
    func theNoteIsDrawn() throws {
        let long = String(repeating: "示範：很長的標題", count: 6)
        let row = CGRect(x: 0, y: 0, width: 380, height: PanelListLayout.compactRow)
        func rows(_ items: [SessionListItem]) -> CompactRowsContent {
            CompactRowsContent(model: model(items), area: .look, now: now)
        }
        for title in ["示範：看一下", long] {
            #expect(try differs(rows([item("demo-a", title: title, look: "甲甲甲甲")]),
                                rows([item("demo-a", title: title, look: "乙乙乙乙")]),
                                crop: row))
        }
        // 凍在閒置區的列後來寫了「需要你看」：列不搬家，也不帶那句話。
        func frozen(_ look: String) -> CompactRowsContent {
            let state = PanelListState()
            state.open(with: [item("demo-a")])
            state.synthetic = [item("demo-a", look: look)]
            let m = SessionListModel(store: tempStore(), state: state)
            #expect(m.sections.idle.count == 1)
            return CompactRowsContent(model: m, area: .idle, now: now)
        }
        #expect(!(try differs(frozen("甲甲甲甲"), frozen("乙乙乙乙"), crop: row)))
    }

    @Test("「等你」是空的時候，剛出現的人數寫在清單標題旁（下面有可以看的列也一樣）")
    func newlyAppearedWithOnlyLookRows() throws {
        func list(_ later: SessionStatus) -> some View {
            let state = PanelListState()
            state.open(with: [item("demo-a", status: .busy), item("demo-b", look: "示範")])
            state.synthetic = [item("demo-a", status: later), item("demo-b", look: "示範")]
            let store = tempStore()
            let m = SessionListModel(store: store, state: state)
            #expect(m.sections.needsYou.isEmpty)
            return PanelView(store: store, listState: state, offscreen: true).sessionList(m)
        }
        // 只比標題左半邊：右邊的總計與下面的列本來就會不一樣。
        #expect(try differs(list(.waiting(.inputNeeded)), list(.busy),
                            crop: CGRect(x: 0, y: 0, width: 190, height: 28)))
    }

    // ── 按得到 ─────────────────────────────────────────────────

    /// 把 view 放進螢幕外的視窗，照 `points` 一個一個點，直到 `done`。
    func click(_ view: some View, _ points: (CGSize) -> [CGPoint],
               until done: () -> Bool = { false }) {
        let hosting = NSHostingView(rootView: view.frame(width: 380))
        let size = hosting.fittingSize
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        // ⚠️ 每個測試視窗都要關動畫：AppKit 替每個動畫佔一條執行緒，累積到六十幾條時
        // 背景工作排不進去，等它們的測試就整組逾時〔實測，65 → 0 條〕。
        window.animationBehavior = .none
        window.orderFrontRegardless()
        defer { window.close() }
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        for point in points(size) where !done() {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: point.x, y: size.height - point.y),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                    clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) {
                    window.sendEvent(event)
                }
            }
            // 這一段佔著主執行緒：太長會讓別組等子行程的測試超過上限。
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
    }

    /// 沿著一條橫線由左往右點。
    func across(y: CGFloat) -> (CGSize) -> [CGPoint] {
        { size in stride(from: CGFloat(4), to: size.width, by: 8).map { CGPoint(x: $0, y: y) } }
    }

    /// 連續同一區的只記一次。
    final class Presses {
        var areas: [Area] = []
        func add(_ area: Area) { if areas.last != area { areas.append(area) } }
    }

    @Test("合成行的兩半各按各的；0 的那一半沒有")
    func bothHalvesArePressable() {
        for (look, idle, expected) in [(3, 8, [Area.look, .idle]), (0, 8, [.idle]),
                                       (3, 0, [.look])] {
            let seen = Presses()
            let rows = (0..<idle).map {
                PanelRowSummary(id: "\($0)", status: .idle, needsHuman: false, headline: nil,
                                idleSeconds: 60)
            }
            click(CombinedSummaryRow(lookCount: look, idle: PanelSections(rows).idleSummary,
                                     expanded: .nothing, toggle: seen.add),
                  across(y: PanelListLayout.combinedLine / 2))
            #expect(seen.areas == expected, "\(look) \(idle)")
        }
    }

    /// 出貨的那一塊，在 `height` 高裡。
    func lists(_ m: SessionListModel, _ seen: Presses, height: CGFloat) -> some View {
        SessionLists(model: m, now: now, contextThresholds: .standard, toggle: seen.add)
            .frame(height: height, alignment: .top)
    }

    @Test("清單上的合成行按得到")
    func theListForwardsTheSummary() {
        let m = demo("mixed")
        let height = m.lists.natural
        let plan = m.lists.fitted(into: height)
        let y = plan.needsYou.total + plan.gap + plan.running.total
        let seen = Presses()
        click(lists(m, seen, height: height), across(y: y + PanelListLayout.combinedLine / 2))
        #expect(seen.areas == [.look, .idle])
    }

    @Test("執行中縮成一行時，整行都按得到")
    func theRunningLineIsPressable() {
        let m = demo("crowded")
        let plan = m.lists.fitted(into: 170)
        #expect(plan.runningIsLine)
        let y = plan.needsYou.total + plan.gap + PanelListLayout.runningLine / 2
        for x in [CGFloat(20), 200, 360] {
            let seen = Presses()
            click(lists(m, seen, height: 170), { _ in [CGPoint(x: x, y: y)] })
            #expect(seen.areas == [.running], "\(x)")
        }
    }

    @Test("執行中展開後，區標是收合鍵")
    func theExpandedHeaderCollapses() {
        let m = demo("crowded", expanded: .running)
        let plan = m.lists.fitted(into: 500)
        #expect(!plan.runningIsLine && plan.running.scroll > 0)
        let seen = Presses()
        let y = plan.needsYou.total + plan.gap + PanelListLayout.sectionHeader / 2
        click(lists(m, seen, height: 500), { _ in [CGPoint(x: 300, y: y)] })
        #expect(seen.areas == [.running])
    }

    @Test("沒展開時，執行中的區標不是按鈕")
    func thePlainHeaderIsNotAButton() {
        let m = demo("mixed")
        let plan = m.lists.fitted(into: m.lists.natural)
        #expect(!plan.runningIsLine)
        let seen = Presses()
        click(lists(m, seen, height: m.lists.natural),
              across(y: plan.needsYou.total + plan.gap + PanelListLayout.sectionHeader / 2))
        #expect(seen.areas == [])
    }

    @Test("面板上按下去：展開狀態改了、叫注入端重算高度")
    func thePanelIsWired() {
        let state = PanelListState()
        state.synthetic = DemoSections.items("mixed", now: now)
        let store = tempStore()
        var panel = PanelView(store: store, listState: state)
        final class Seen { var heights = 0 }
        let seen = Seen()
        panel.onPanelStyleChange = { seen.heights += 1 }
        // 清單那一段上只有展開／收合是按鈕；沿左緣往下點到第一個有反應的。
        click(panel.sessionList(SessionListModel(store: store, state: state)),
              { size in stride(from: CGFloat(4), to: size.height, by: 5)
                  .map { CGPoint(x: 30, y: $0) } },
              until: { state.expanded != .nothing })
        #expect(state.expanded == .look)
        #expect(seen.heights == 1)
    }
}
