import Testing
import AppKit
import SwiftUI
@testable import QuotaMonsterApp
@testable import QuotaMonsterCore

/// 簡易版面的釘選。資料全部是合成的。
@Suite("簡易版面的釘選")
@MainActor
struct SimplePinsTests {

    let now = Date(timeIntervalSince1970: 2_000_000)
    let pixel = PanelQuotaWiringTests()
    let look = PanelLookWiringTests()
    let pinned = PinnedViewTests()

    typealias Log = PinActionTests.Log

    func simpleStore() -> DataStore {
        let store = pinned.tempStore()
        var p = store.preferences
        p.panelStyle = .simple
        store.setPreferences(p, persist: false)
        return store
    }

    func pins(_ count: Int) -> [PinEntry] {
        let all = pinned.model("pinned-five").pins
        return Array(all.prefix(count))
    }

    func simple(_ store: DataStore, _ entries: [PinEntry], refusal: PinRefusal? = nil,
                act: @escaping (PinAction) -> Void = { _ in }) -> some View {
        SimplePanelBody(store: store, onDark: true, counts: PanelSections([]),
                        runningAgents: 0, likelyAgents: 0,
                        listState: PanelListState(), pins: entries, refusal: refusal,
                        act: act, select: { _ in })
            .frame(width: 380)
    }

    func block(_ entries: [PinEntry]) -> SimplePinnedBlock {
        SimplePinnedBlock(entries: entries, refusal: nil, now: now,
                          contextThresholds: .standard, act: { _ in })
    }

    func shot(_ view: some View, width: CGFloat = 380, y: CGFloat = 0,
              height: CGFloat) throws -> Data {
        try pixel.pixels(view, crop: CGRect(x: 0, y: y, width: width, height: height))
    }

    // ── 高度 ───────────────────────────────────────────────────

    @Test("釘選那一塊的高度就是估算值", arguments: [1, 3, 5])
    func blockHeight(count: Int) {
        let expected = SimplePinnedBlock.top
            + PanelListLayout.PinFit(rows: count, hidden: 0).height
        #expect(pinned.measured(block(pins(count))) == expected)
    }

    @Test("整頁高度多出一條分隔線與那一塊", arguments: [3, 5])
    func bodyAddsTheBlock(count: Int) {
        let store = simpleStore()
        let grown = pinned.measured(simple(store, pins(count)))
            - pinned.measured(simple(store, []))
        #expect(grown == pinned.measured(Divider()) + pinned.measured(block(pins(count))))
    }

    @Test("排在 session 數字下面；上面整頁一個像素都沒變")
    func pinsSitBelowActivity() throws {
        let store = simpleStore()
        let without = simple(store, [])
        // 量到的高度進位到整點，畫出來的圖可能少半點：少比最後 1pt。
        let short = pinned.measured(without) - 1
        #expect(pixel.same(try shot(without, height: short),
                           try shot(simple(store, pins(3)), height: short)))
    }

    @Test("拒絕的字畫得出來")
    func refusalIsDrawn() throws {
        let store = simpleStore()
        let height = pinned.measured(simple(store, pins(5)))
        #expect(!pixel.same(
            try shot(simple(store, pins(5)), height: height),
            try shot(simple(store, pins(5), refusal: .full), height: height)))
    }

    @Test("矮螢幕：釘選收整列、寫還有幾個，面板高度跟著算")
    func shortScreenShrinks() {
        let store = simpleStore()
        let state = PanelListState()
        state.synthetic = DemoSections.items("mixed", now: now)
        state.showDemoPins("pinned-five", now: now)
        func height(_ cap: CGFloat?) -> CGFloat {
            pinned.measured(PanelView(store: store, listState: state, maxHeight: cap))
        }
        let natural = height(nil)
        let full = PanelListLayout.PinFit(rows: 5, hidden: 0).height
        let fit = PanelListLayout.PinFit.fitting(5, into: full - 60)
        #expect(fit.rows > 0 && fit.hidden > 0)
        #expect(height(natural - 60) == natural - full + fit.height)
    }

    // ── 按得到 ─────────────────────────────────────────────────

    @Test("整頁上按得到每一列的圖釘與先放著")
    func buttonsReachOut() throws {
        let entries = pins(3)
        #expect(entries.map { PanelCaption.pinState($0.row.state) } == ["執行中", "等你", "做完了"])
        let done = try #require(entries[2].item)
        let log = Log()
        let view = simple(simpleStore(), entries, act: log.add)
        // 圖釘那一欄由上往下點。
        look.click(view, { size in
            stride(from: 4, to: size.height, by: 5).map { CGPoint(x: 353, y: $0) }
        })
        #expect(log.actions == entries.map { .unpin($0.id) })
        // 「先放著」在狀態字左邊，只有做完了那一列有。
        log.actions = []
        look.click(view, { size in
            stride(from: size.height - 110, to: size.height - 4, by: 6).flatMap { y in
                stride(from: CGFloat(200), to: 330, by: 10).map { CGPoint(x: $0, y: y) }
            }
        }, until: { log.actions.contains(.setAside(done.summary)) })
        #expect(log.actions.contains(.setAside(done.summary)))
    }

    @Test("出貨面板：簡易版面按圖釘就取消，而且叫注入端重算高度")
    func thePanelIsWired() throws {
        let store = simpleStore()
        let state = PanelListState()
        state.synthetic = DemoSections.items("mixed", now: now)
        state.showDemoPins("pinned", now: now)
        var resized = 0
        var panel = PanelView(store: store, listState: state)
        panel.onPanelStyleChange = { resized += 1 }
        let m = SessionListModel(store: store, state: state)
        let first = try #require(m.pins.first)
        look.click(panel.simpleContent(m), { size in
            stride(from: 4, to: size.height, by: 5).map { CGPoint(x: 353, y: $0) }
        }, until: { state.pins.pins.count < 3 })
        #expect(!state.pins.isPinned(first.id))
        #expect(state.pins.pins.count == 2)
        #expect(resized == 1)
    }

    @Test("出貨面板把被拒絕的原因交給簡易版面")
    func thePanelPassesTheRefusal() throws {
        let store = simpleStore()
        let state = PanelListState()
        state.synthetic = DemoSections.items("mixed", now: now)
        state.showDemoPins("pinned-five", now: now)
        let panel = PanelView(store: store, listState: state)
        let before = SessionListModel(store: store, state: state)
        let other = try #require(state.synthetic?.first { !state.pins.isPinned($0.id) })
        state.perform(.pin(PinnedSession(other.session, title: other.title, configDir: nil)))
        let after = SessionListModel(store: store, state: state)
        #expect(after.refusal == .full)
        let height = pinned.measured(panel.simpleContent(before))
        #expect(!pixel.same(
            try shot(panel.simpleContent(before).frame(width: 380), height: height),
            try shot(panel.simpleContent(after).frame(width: 380), height: height)))
    }

    // ── 渲染指令 ───────────────────────────────────────────────

    @Test("--demo-sections 配 --panel simple 畫的是簡易版面，帶著釘選")
    func renderKeepsSimple() throws {
        func size(_ scenario: String) throws -> CGSize {
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("qm-render-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let png = dir.appendingPathComponent("panel.png")
            // 合成帳號用暫存家目錄；只做離屏渲染、不開視窗。
            RenderPanel.run(path: png.path,
                            arguments: ["x", "--demo-accounts", "1", "--demo-sections", scenario,
                                        "--panel", "simple", "--visible-height", "900", "--dark"])
            // 簡易版面沒有清單圖。
            #expect(!FileManager.default.fileExists(
                atPath: dir.appendingPathComponent("panel-rows.png").path))
            let rep = try #require(NSBitmapImageRep(data: try Data(contentsOf: png)))
            return CGSize(width: rep.pixelsWide, height: rep.pixelsHigh)
        }
        let grown = try size("pinned").height - size("mixed").height
        let expected = pinned.measured(Divider()) + SimplePinnedBlock.top
            + PanelListLayout.PinFit(rows: 3, hidden: 0).height
        #expect(grown == expected * 2)
    }
}

/// 只看額度區的舊測試用：沒有釘選。
extension SimplePanelBody {
    init(store: DataStore, onDark: Bool, counts: PanelSections, listState: PanelListState,
         select: @escaping (String) -> Void) {
        self.init(store: store, onDark: onDark, counts: counts, runningAgents: 0,
                  likelyAgents: 0, listState: listState,
                  pins: [], refusal: nil, act: { _ in }, select: select)
    }
}
