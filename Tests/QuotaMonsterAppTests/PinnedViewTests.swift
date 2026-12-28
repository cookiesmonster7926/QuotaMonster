import Testing
import AppKit
import SwiftUI
@testable import QuotaMonsterApp
@testable import QuotaMonsterCore

/// 釘選區畫出來的樣子與接線。資料全部是合成的。
@Suite("釘選區的畫面")
@MainActor
struct PinnedViewTests {

    let now = Date(timeIntervalSince1970: 2_000_000)
    let pixel = PanelQuotaWiringTests()

    func tempStore() -> DataStore {
        DataStore(home: FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-pins-\(UUID().uuidString)"))
    }

    func model(_ scenario: String, pins: PinBoard? = nil) -> SessionListModel {
        let state = PanelListState()
        state.synthetic = DemoSections.items(scenario, now: now)
        if let pins { state.pins = pins } else { state.showDemoPins(scenario, now: now) }
        return SessionListModel(store: tempStore(), state: state)
    }

    func measured(_ view: some View, width: CGFloat = 380) -> CGFloat {
        NSHostingController(rootView: view.frame(width: width)).view.fittingSize.height
    }

    func board(_ items: [SessionListItem], closed: Int = 0) -> PinBoard {
        var board = PinBoard()
        for item in items {
            #expect(board.pin(PinnedSession(item.session, title: item.title,
                                            configDir: nil)) == nil)
        }
        for i in 0..<closed {
            #expect(board.pin(PinnedSession(
                sessionId: "gone-\(i)", process: ProcessIdentity(pid: Int32(10 + i), startedAt: now),
                configDir: nil, title: "示範：關掉的 \(i)", project: "demo")) == nil)
        }
        return board
    }

    func content(_ entries: [PinEntry], rows: Int, hidden: Int = 0) -> PinnedSectionContent {
        PinnedSectionContent(entries: entries, fit: .init(rows: rows, hidden: hidden),
                             now: now, contextThresholds: .standard)
    }

    @Test("五個合成釘選：至少四種狀態，含一個已關閉")
    func demoStates() {
        let pins = model("pinned-five").pins
        #expect(pins.count == 5)
        let words = Set(pins.map { PanelCaption.pinState($0.row.state) })
        #expect(words.count >= 4 && words.contains("已關閉"))
        #expect(model("pinned").pins.count == 3)
    }

    @Test("每一列都是 pinRow", arguments: ["pinned", "pinned-five", "pinned-tall"])
    func rowHeight(scenario: String) {
        for entry in model(scenario).pins {
            let row = PinnedRowView(entry: entry, now: now, contextThresholds: .standard)
            #expect(measured(row, width: 356) == PanelListLayout.pinRow)
        }
    }

    @Test("整區等於 PinFit.height", arguments: [(1, 0), (3, 0), (5, 0), (2, 3), (0, 5)])
    func sectionHeight(rows: Int, hidden: Int) {
        let view = content(model("pinned-five").pins, rows: rows, hidden: hidden)
        let fit = PanelListLayout.PinFit(rows: rows, hidden: hidden)
        #expect(measured(view).rounded(.up) == fit.height)
    }

    @Test("釘選數含已關閉的，一般區不重複", arguments: [1, 3, 5])
    func pinnedCount(count: Int) {
        let items = DemoSections.items("mixed", now: now)!
        let pins = board(Array(items.prefix(count - 1)), closed: 1)
        let m = model("mixed", pins: pins)
        #expect(m.lists.pinned == count)
        #expect(m.pins.count == count)
        #expect(m.sections.pinned.count == count - 1)
        let below = m.sections.needsYou + m.sections.look + m.sections.running + m.sections.idle
        #expect(Set(below.map(\.id)).isDisjoint(with: items.prefix(count - 1).map(\.id)))
        #expect(below.count == items.count - (count - 1))
        #expect(m.lists.fitted(into: 2000).pins.height
                == PanelListLayout.PinFit(rows: count, hidden: 0).height)
    }

    @Test("面板開著（凍結）時，釘選的不在下面再出現一次")
    func openKeepsPinsOut() {
        let items = DemoSections.items("mixed", now: now)!
        let state = PanelListState()
        state.synthetic = items
        state.pins = board(Array(items.prefix(1)))
        state.open(with: items)
        state.pins = PinBoard()
        // 取消釘選的接在區的最後，不是回到原位 —— 代表打開那一刻它沒被放進任何一區。
        let m = SessionListModel(store: tempStore(), state: state)
        #expect(m.sections.needsYou.map(\.id) == ["demo-2", "demo-1"])
    }

    @Test("出貨的清單最上面畫的就是那一塊", arguments: ["pinned", "pinned-five"])
    func listDrawsThePins(scenario: String) throws {
        let m = model(scenario)
        let height = m.lists.fitted(into: 2000).pins.height
        #expect(height > 0)
        let crop = CGRect(x: 0, y: 0, width: 380, height: height)
        let shipped = SessionLists(model: m, now: now, contextThresholds: .standard,
                                   offscreen: true, toggle: { _ in })
        let alone = content(m.pins, rows: m.pins.count)
        // 兩邊都給夠高的框再裁上緣；框只給釘選區那麼高，清單會照矮的重分。
        #expect(pixel.same(
            try pixel.pixels(shipped.frame(width: 380, height: 900, alignment: .top), crop: crop),
            try pixel.pixels(alone.frame(width: 380, height: 900, alignment: .top), crop: crop)))
    }

    @Test("矮到放不下時收掉後面的，寫還有幾個")
    func hiddenPinsAreCounted() throws {
        let pins = model("pinned-five").pins
        let crop = CGRect(x: 0, y: 0, width: 380, height: 92)
        func shot(_ view: some View) throws -> Data {
            try pixel.pixels(view.frame(width: 380, height: 92, alignment: .top), crop: crop)
        }
        let squeezed = PinnedSection(entries: pins, now: now, contextThresholds: .standard)
        #expect(pixel.same(try shot(squeezed), try shot(content(pins, rows: 1, hidden: 4))))
    }

    @Test("多久照狀態；已關閉的沒有")
    func ages() {
        let pins = model("pinned").pins
        #expect(pins.allSatisfy { $0.age(now: now) != nil })
        let closed = model("mixed", pins: board([], closed: 1)).pins
        #expect(closed.map { $0.age(now: now) } == [nil])
    }

    @Test("「另有 N 個在釘選區」掛在兩個區標與執行中那一行")
    func alsoPinnedIsWired() throws {
        let m = model("pinned")
        #expect(MainSection(kind: .needsYou, model: m).also == "另有 1 個在釘選區")
        #expect(MainSection(kind: .running, model: m).also == "另有 1 個在釘選區")
        #expect(RunningLine(model: m, expanded: false) {}.also == "另有 1 個在釘選區")
        #expect(MainSection(kind: .needsYou, model: model("mixed")).also == nil)
        // 畫得出來。
        let crop = CGRect(x: 0, y: 0, width: 300, height: 14)
        func shot(_ view: some View) throws -> Data {
            try pixel.pixels(view.frame(width: 300, height: 14, alignment: .leading), crop: crop)
        }
        var bare = MainSection(kind: .needsYou, model: m)
        let with = try shot(SectionHeader(section: bare))
        bare.also = nil
        #expect(!pixel.same(with, try shot(SectionHeader(section: bare))))
        #expect(!pixel.same(try shot(RunningLine(count: 3, also: "另有 1 個在釘選區",
                                                 expanded: false) {}),
                            try shot(RunningLine(count: 3, expanded: false) {})))
    }

    /// 可以看的精簡列在兩台電腦時標題實際拿到多寬。
    func titleWidth(origin: SessionOrigin, machine: String?) -> CGFloat {
        var item = DemoSections.items("mixed", now: now)!
            .first { $0.lookNote != nil && $0.title.contains("名稱故意寫得很長") }!
        item.origin = origin
        item.machine = machine
        var width: CGFloat = 0
        let row = CompactSessionRow(item: item, note: item.lookNote, now: now,
                                    titleWidth: { width = $0 })
        let hosting = NSHostingView(rootView: row.frame(width: 356))
        hosting.frame = NSRect(x: 0, y: 0, width: 356, height: PanelListLayout.compactRow)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.animationBehavior = .none
        window.orderFrontRegardless()
        defer { window.close() }
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        return width
    }

    @Test("兩台電腦、有那句話：不畫來源標，寬度給標題；一台電腦不變")
    func titleGetsTheOriginBadgesRoom() {
        let two = titleWidth(origin: .herdr, machine: "WIN-DESKTOP")
        #expect(two > 0)
        #expect(two == titleWidth(origin: .unknown, machine: "WIN-DESKTOP"))
        print("兩台電腦時可以看的標題寬 \(two)pt")
        #expect(titleWidth(origin: .herdr, machine: nil)
                < titleWidth(origin: .unknown, machine: nil))
    }

    @Test("示範情境：閒置、不知道、已關閉各一列，列高都是 pinRow")
    func idleAndUnknown() {
        let pins = model("pinned-idle").pins
        #expect(pins.map { PanelCaption.pinState($0.row.state) } == ["閒置", "不知道", "已關閉"])
        for entry in pins {
            let row = PinnedRowView(entry: entry, now: now, contextThresholds: .standard)
            #expect(measured(row, width: 356) == PanelListLayout.pinRow)
        }
    }

    @Test("ctx 百分比固定保留：很長的決定句＋工單＋agent，380pt 寬時完整露出")
    func contextSurvives() throws {
        let item = try #require(DemoSections.items("mixed", now: now)?
            .first { $0.context?.contextUsedPercent == 90 })
        func entry(_ wait: PinnedRow.Wait, extras: Bool, item: SessionListItem?) -> PinEntry {
            PinEntry(row: PinnedRow(
                id: "x", title: "示範", project: "demo", state: .waiting(wait),
                agents: extras ? .init(running: 3, done: 12) : nil,
                tickets: extras ? RowTicketProgress(done: 9, total: 10, running: 3) : nil),
                     item: item)
        }
        // 第二行右端：面板 380 − 區外距 12 − 列內距 9 ＝ 359，往左取一個百分比的寬。
        let top = PanelListLayout.sectionHeader + PanelListLayout.pinHeaderSpacing + 2 + 16
        func rightEnd(_ entry: PinEntry) throws -> Data {
            try pixel.pixels(content([entry], rows: 1).frame(width: 380, height: 80, alignment: .top),
                             crop: CGRect(x: 318, y: top, width: 41, height: 14))
        }
        let long = entry(.decision(String(repeating: "超過上限要排隊還是直接拒絕？", count: 4)),
                         extras: true, item: item)
        let alone = try rightEnd(entry(.input, extras: false, item: item))
        #expect(!pixel.same(alone, try rightEnd(entry(.input, extras: false, item: nil))))
        #expect(pixel.same(try rightEnd(long), alone))
    }

    @Test("沒有 session、有釘選：不寫「目前沒有執行中」，只畫釘選區")
    func emptyWithPins() {
        func height(_ pins: PinBoard) -> CGFloat {
            let state = PanelListState()
            state.synthetic = []
            state.pins = pins
            let store = tempStore()
            let panel = PanelView(store: store, listState: state, offscreen: true)
            let model = SessionListModel(store: store, state: state)
            return measured(VStack(spacing: 0) { panel.sessionList(model) }).rounded()
        }
        let bare = height(PinBoard())
        let pinned = height(board([], closed: 1))
        #expect(pinned - bare == PanelListLayout.PinFit(rows: 1, hidden: 0).height
                - PanelListLayout.emptyState)
    }

    @Test("出貨清單的執行中那一行與展開的區標都寫「另有 N 個」", arguments: [false, true])
    func shippedRunningLine(expanded: Bool) throws {
        let state = PanelListState()
        state.synthetic = DemoSections.items("pinned", now: now)
        state.showDemoPins("pinned", now: now)
        state.expanded = expanded ? .running : .nothing
        let m = SessionListModel(store: tempStore(), state: state)
        let lists = m.lists
        let height = try #require(expanded ? 900 : stride(from: lists.natural, through: 0, by: -1)
            .first { lists.fitted(into: $0).runningIsLine })
        let plan = lists.fitted(into: height)
        let top = plan.pins.height + plan.needsYou.total + plan.gap
        func shot(_ view: some View, y: CGFloat, height: CGFloat) throws -> Data {
            try pixel.pixels(view.frame(width: 380, height: height, alignment: .top),
                             crop: CGRect(x: 0, y: y, width: 380, height: 14))
        }
        func line(_ also: String?) throws -> Data {
            try shot(RunningLine(count: 2, also: also, expanded: expanded) {}, y: 0, height: 14)
        }
        let shipped = try shot(SessionLists(model: m, now: now, contextThresholds: .standard,
                                            offscreen: true, toggle: { _ in }),
                               y: top, height: height)
        #expect(!pixel.same(try line("另有 1 個在釘選區"), try line(nil)))
        #expect(pixel.same(shipped, try line("另有 1 個在釘選區")))
    }

    @Test("出貨清單「等你」的區標寫「另有 N 個」")
    func shippedNeedsYouHeader() throws {
        let m = model("pinned")
        let height: CGFloat = 900
        let top = m.lists.fitted(into: height).pins.height
        func shot(_ view: some View, y: CGFloat, height: CGFloat) throws -> Data {
            try pixel.pixels(view.frame(width: 380, height: height, alignment: .top),
                             crop: CGRect(x: 0, y: y, width: 380, height: PanelListLayout.sectionHeader))
        }
        var section = MainSection(kind: .needsYou, model: m)
        section.also = "另有 1 個在釘選區"
        let shipped = SessionLists(model: m, now: now, contextThresholds: .standard,
                                   offscreen: true, toggle: { _ in })
        #expect(pixel.same(try shot(shipped, y: top, height: height),
                           try shot(SectionHeader(section: section), y: 0,
                                    height: PanelListLayout.sectionHeader)))
    }

    @Test("渲染指令的 --demo-sections 有把釘選接上")
    func renderCommandSetsThePins() throws {
        func rowsImageHeight(_ scenario: String) throws -> Int {
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("qm-render-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            // 合成帳號用暫存家目錄；只做離屏渲染、不開視窗。
            RenderPanel.run(path: dir.appendingPathComponent("panel.png").path,
                            arguments: ["x", "--demo-accounts", "1", "--demo-sections", scenario,
                                        "--visible-height", "900", "--dark"])
            let data = try Data(contentsOf: dir.appendingPathComponent("panel-rows.png"))
            return try #require(NSBitmapImageRep(data: data)).pixelsHigh
        }
        // 兩個情境的清單一樣，差別只有釘選：釘走的列不在下面，整份清單就矮。
        #expect(try rowsImageHeight("pinned") < rowsImageHeight("mixed"))
    }

    @Test("最擠：釘 5、三個帳號、824pt 放得下")
    func crowdedFits() {
        let store = DemoAccounts.store(count: 3, now: Date())
        var p = store.preferences
        p.panelStyle = .full
        store.setPreferences(p, persist: false)
        let state = PanelListState()
        state.synthetic = DemoSections.items("pinned-five", now: store.lastRefresh)
        state.pins = DemoSections.pins("pinned-five", now: store.lastRefresh)
        let body = PanelView(store: store, listState: state, maxHeight: 824).panelBody
        #expect(NSHostingController(rootView: body)
                    .sizeThatFits(in: CGSize(width: 380, height: 824)).height <= 824)
        #expect(SessionListModel(store: store, state: state).lists.pinned == 5)
    }
}
