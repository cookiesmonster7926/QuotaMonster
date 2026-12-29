import Testing
import AppKit
import SwiftUI
@testable import QuotaMonsterApp
@testable import QuotaMonsterCore

/// 圖釘與「先放著」。資料全部是合成的；視窗一律 borderless、開在螢幕外。
@Suite("圖釘與先放著的按鈕")
@MainActor
struct PinActionTests {

    let now = Date(timeIntervalSince1970: 2_000_000)
    let pixel = PanelQuotaWiringTests()
    let look = PanelLookWiringTests()

    final class Log {
        var actions: [PinAction] = []
        /// 連著按到同一顆只記一次。
        func add(_ action: PinAction) { if actions.last != action { actions.append(action) } }
    }

    func tempStore() -> DataStore {
        DataStore(home: FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-pinact-\(UUID().uuidString)"))
    }

    func items(_ scenario: String = "mixed") -> [SessionListItem] {
        DemoSections.items(scenario, now: now)!
    }

    func item(_ title: String) throws -> SessionListItem {
        try #require(items().first { $0.title == title })
    }

    func pinned(_ item: SessionListItem) -> PinnedSession {
        PinnedSession(item.session, title: item.title, configDir: nil)
    }

    func state(_ scenario: String = "mixed", pins: Bool = false) -> PanelListState {
        let state = PanelListState()
        state.synthetic = items(scenario)
        if pins { state.showDemoPins(scenario, now: now) }
        return state
    }

    func model(_ state: PanelListState) -> SessionListModel {
        SessionListModel(store: tempStore(), state: state)
    }

    func row(_ item: SessionListItem, _ log: Log) -> SessionRow {
        SessionRow(session: item.session, title: item.title, tree: item.tree,
                   context: item.context, finish: item.finish, headline: item.headline,
                   origin: item.origin, now: now, contextThresholds: .standard,
                   pinning: RowPinning(item: item, act: log.add))
    }

    /// 沿著一條橫線點過去，回傳按到了什麼。
    func pressed(y: CGFloat, _ view: (Log) -> some View) -> [PinAction] {
        let log = Log()
        look.click(view(log), look.across(y: y))
        return log.actions
    }

    /// 一般列：標題那一行、等什麼那一行的中心。
    let headerY: CGFloat = 17
    let needY: CGFloat = 37

    // ── 按鈕 ───────────────────────────────────────────────────

    @Test("一般列：標題那一行按得到圖釘；需要你決定的那一句旁按得到先放著")
    func rowButtons() throws {
        let decide = try item("示範：付款頁重構")
        #expect(pressed(y: headerY) { row(decide, $0) } == [.pin(pinned(decide))])
        #expect(pressed(y: needY) { row(decide, $0) } == [.setAside(decide.summary)])
    }

    @Test("等權限的列沒有先放著；執行中的列只有圖釘")
    func noSetAsideWhenNotAllowed() throws {
        let permission = try item("示範：匯出報表")
        #expect(pressed(y: needY) { row(permission, $0) } == [])
        #expect(pressed(y: headerY) { row(permission, $0) } == [.pin(pinned(permission))])
        let busy = try item("示範：登入流程")
        #expect(pressed(y: headerY) { row(busy, $0) } == [.pin(pinned(busy))])
    }

    @Test("精簡列：可以看的有先放著與圖釘；閒置的（含先放著過的）只有圖釘")
    func compactButtons() throws {
        let y = PanelListLayout.compactRow / 2
        func presses(_ state: PanelListState, _ area: PanelListLayout.Expansion) -> [PinAction] {
            let m = model(state)
            return pressed(y: y) { CompactRowsContent(model: m, area: area, now: now, act: $0.add) }
        }
        let look = try item("示範：版面草稿")
        let state = PanelListState()
        state.synthetic = [look]
        #expect(presses(state, .look) == [.setAside(look.summary), .pin(pinned(look))])
        state.perform(.setAside(look.summary))
        #expect(model(state).sections.idle.map(\.id) == [look.id])
        #expect(presses(state, .idle) == [.pin(pinned(look))])

        let idle = try item("示範：API 速率限制")
        state.synthetic = [idle]
        #expect(presses(state, .idle) == [.pin(pinned(idle))])
    }

    func pinnedRow(_ entry: PinEntry, _ log: Log) -> PinnedRowView {
        PinnedRowView(entry: entry, now: now, contextThresholds: .standard, act: log.add)
    }

    @Test("釘選列：圖釘是取消；做完了的還按得到先放著，等權限的沒有")
    func pinnedRowButtons() throws {
        let pins = model(state("pinned", pins: true)).pins
        #expect(pins.map { PanelCaption.pinState($0.row.state) } == ["執行中", "等你", "做完了"])
        let done = try #require(pins[2].item)
        #expect(pressed(y: 10) { pinnedRow(pins[0], $0) } == [.unpin(pins[0].id)])
        #expect(pressed(y: 10) { pinnedRow(pins[1], $0) } == [.unpin(pins[1].id)])
        #expect(pressed(y: 10) { pinnedRow(pins[2], $0) }
                == [.setAside(done.summary), .unpin(pins[2].id)])
    }

    @Test("已關閉的列按圖釘就取消，那一列消失")
    func closedRowUnpins() throws {
        let state = state("pinned-idle", pins: true)
        state.synthetic = items("pinned-idle")
        let closed = try #require(model(state).pins.last)
        #expect(closed.row.state == .closed)
        let got = pressed(y: 10) { pinnedRow(closed, $0) }
        #expect(got == [.unpin(closed.id)])
        got.forEach { state.perform($0) }
        #expect(!model(state).pins.map(\.id).contains(closed.id))
        #expect(model(state).pins.count == 2)
    }

    @Test("出貨清單的釘選列按得到")
    func theListForwardsPinnedRows() {
        let m = model(state("pinned", pins: true))
        let log = Log()
        let view = SessionLists(model: m, now: now, contextThresholds: .standard,
                                toggle: { _ in }, act: log.add)
            .frame(height: 900, alignment: .top)
        let y = PanelListLayout.sectionHeader + PanelListLayout.pinHeaderSpacing + 10
        // `click` 的視窗照 view 的高度開。
        look.click(view, { _ in [CGPoint(x: 353, y: y)] })
        #expect(log.actions == [.unpin(m.pins[0].id)])
    }

    @Test("出貨面板：按一般列的圖釘就釘上，而且叫注入端重算高度")
    func thePanelPins() throws {
        let state = state()
        let store = tempStore()
        var resized = 0
        var panel = PanelView(store: store, listState: state, offscreen: true)
        panel.onPanelStyleChange = { resized += 1 }
        let m = SessionListModel(store: store, state: state)
        let first = try #require(m.sections.needsYou.first)
        // 圖釘那一欄由上往下點，第一顆就是「等你」第一張卡片的。
        look.click(panel.sessionList(m),
                   { size in stride(from: 4, to: size.height, by: 4).map { CGPoint(x: 356, y: $0) } },
                   until: { !state.pins.pins.isEmpty })
        #expect(state.pins.pins.map(\.sessionId) == [first.id])
        #expect(resized == 1)
    }

    // ── 按下去之後 ─────────────────────────────────────────────

    @Test("釘、滿 5 個拒絕、取消；拒絕的字在下一個動作與開關面板時清掉")
    func perform() {
        let state = state()
        let all = items().map(pinned)
        all.prefix(5).forEach { state.perform(.pin($0)) }
        #expect(state.pins.pins.count == 5 && state.refusal == nil)
        state.perform(.pin(all[5]))
        #expect(state.refusal == .full)
        #expect(model(state).refusal == .full)
        #expect(state.pins.pins.count == 5)
        state.perform(.unpin(all[0].sessionId))
        #expect(state.refusal == nil && state.pins.pins.count == 4)
        state.perform(.pin(all[0]))
        state.perform(.pin(all[5]))
        state.close()
        #expect(state.refusal == nil)
        state.perform(.pin(all[5]))
        state.open(with: items())
        #expect(state.refusal == nil)
    }

    @Test("面板開著時：先放著立刻到閒置的最後，圖釘立刻進釘選")
    func performWhileOpen() throws {
        let state = state()
        state.open(with: items())
        let decide = try item("示範：付款頁重構")
        #expect(model(state).sections.needsYou.map(\.id).contains(decide.id))
        state.perform(.setAside(decide.summary))
        #expect(model(state).sections.idle.last?.id == decide.id)
        let busy = try item("示範：登入流程")
        state.perform(.pin(pinned(busy)))
        #expect(model(state).pins.map(\.id) == [busy.id])
        #expect(!model(state).sections.running.map(\.id).contains(busy.id))
    }

    @Test("釘選列先放著之後是閒置，按鈕收掉")
    func setAsidePinnedRow() throws {
        let state = state("pinned", pins: true)
        let done = try #require(model(state).pins.last)
        let row = try #require(done.setAsideRow)
        state.perform(.setAside(row))
        let after = try #require(model(state).pins.last)
        #expect(after.row.state == .idle && after.setAsideRow == nil)
    }

    // ── 被拒絕的字 ─────────────────────────────────────────────

    @Test("滿 5 個：釘選區標旁寫拒絕的字，出貨清單也是")
    func refusalIsDrawn() throws {
        let state = state("pinned-five", pins: true)
        let m = model(state)
        func content(_ refusal: PinRefusal?) -> PinnedSectionContent {
            PinnedSectionContent(entries: m.pins, fit: .init(rows: 5, hidden: 0), refusal: refusal,
                                 now: now, contextThresholds: .standard, act: { _ in })
        }
        let head = CGRect(x: 0, y: 0, width: 380, height: PanelListLayout.sectionHeader)
        func shot(_ view: some View) throws -> Data {
            try pixel.pixels(view.frame(width: 380, height: 900, alignment: .top), crop: head)
        }
        #expect(!pixel.same(try shot(content(.full)), try shot(content(nil))))
        state.perform(.pin(pinned(try item("示範：付款頁重構"))))
        let shipped = SessionLists(model: model(state), now: now, contextThresholds: .standard,
                                   offscreen: true, toggle: { _ in })
        #expect(pixel.same(try shot(shipped), try shot(content(.full))))
    }

    // ── 滑過 ───────────────────────────────────────────────────

    /// 兩張圖不一樣的像素落在哪一個框裡（點）。nil ＝ 一模一樣。
    func changed(_ a: some View, _ b: some View, size: CGSize) throws -> CGRect? {
        let crop = CGRect(origin: .zero, size: size)
        func shot(_ view: some View) throws -> [UInt8] {
            [UInt8](try pixel.pixels(view.frame(width: size.width, height: size.height,
                                                alignment: .top), crop: crop))
        }
        let (x, y) = (try shot(a), try shot(b))
        #expect(x.count == y.count)
        let wide = Int(size.width) * 2
        var box = CGRect.null
        for i in stride(from: 0, to: min(x.count, y.count), by: 4)
        where (0..<4).contains(where: { abs(Int(x[i + $0]) - Int(y[i + $0])) > 8 }) {
            box = box.union(CGRect(x: CGFloat(i / 4 % wide) / 2, y: CGFloat(i / 4 / wide) / 2,
                                   width: 0.5, height: 0.5))
        }
        return box.isNull ? nil : box
    }

    func measured(_ view: some View) -> CGFloat {
        NSHostingController(rootView: view.frame(width: 356)).view.fittingSize.height
    }

    /// 356pt 寬的列，內容的右緣（卡片內距 9pt）。
    let edge: CGFloat = 356 - 9

    /// 一般列的時間（10pt）與精簡列的時間（9.5pt）實際多寬。
    func timeWidth(_ text: String, size: CGFloat = 10) -> CGFloat {
        NSHostingController(rootView: Text(text).font(.system(size: size, design: .monospaced))
            .monospacedDigit().fixedSize()).view.fittingSize.width
    }

    /// 「時間＋圖釘」那一格：右緣貼著內容，寬取兩者大的那個。
    func cell(_ time: CGFloat, y: CGFloat) -> CGRect {
        let width = max(time, PinButton.slot).rounded(.up)
        return CGRect(x: edge - width, y: y, width: width, height: 16)
    }

    /// `rect` 裡有墨的範圍（列的座標）。底色取 `rect` 左上角那一點。nil ＝ 整塊空白。
    func ink(_ view: some View, in rect: CGRect) throws -> CGRect? {
        let height = measured(view)
        let bytes = [UInt8](try pixel.pixels(view.frame(width: 356, height: height), crop: rect))
        let wide = Int((rect.width * 2).rounded())
        var box = CGRect.null
        for i in stride(from: 0, to: bytes.count, by: 4)
        where (0..<4).contains(where: { abs(Int(bytes[i + $0]) - Int(bytes[$0])) > 8 }) {
            box = box.union(CGRect(x: rect.minX + CGFloat(i / 4 % wide) / 2,
                                   y: rect.minY + CGFloat(i / 4 / wide) / 2,
                                   width: 0.5, height: 0.5))
        }
        return box.isNull ? nil : box
    }

    /// 同一列滑過前後：列高一樣，差的像素回傳出來。
    func hoverChange(_ view: some View, id: String) throws -> CGRect {
        let hovered = view.environment(\.forcedHoverRow, id)
        let height = measured(view)
        #expect(measured(hovered) == height)
        return try #require(try changed(view, hovered, size: CGSize(width: 356, height: height)))
    }

    func compactRow(_ item: SessionListItem, _ log: Log = Log()) -> CompactSessionRow {
        CompactSessionRow(item: item, note: item.lookNote, now: now,
                          pinning: RowPinning(item: item, act: log.add))
    }

    /// 兩台電腦那種最擠的列：長標題、電腦標、帳號標。
    func crowded(_ item: SessionListItem, idle: TimeInterval?, finish: SessionFinish? = nil,
                 startedAt: Date? = nil) -> SessionListItem {
        let s = item.session.session
        let session = LiveSession(session: ClaudeSession(
            pid: s.pid, sessionId: s.sessionId, cwd: "/demo/a-rather-long-project-name",
            startedAt: startedAt ?? s.startedAt, status: s.status))
        var out = SessionListItem(
            session: session, title: String(repeating: "很長的標題", count: 8), tree: item.tree,
            context: item.context, finish: finish, headline: item.headline, origin: item.origin,
            idleSeconds: idle)
        out.machine = "桌機"
        out.account = "公司"
        return out
    }

    func crowdedRow(_ item: SessionListItem, _ log: Log = Log()) -> SessionRow {
        var view = row(item, log)
        view.machine = item.machine
        view.account = item.account
        return view
    }

    func finish(_ item: SessionListItem, ranFor: TimeInterval?) -> SessionFinish {
        SessionFinish(sessionId: item.id, finishedAt: now.addingTimeInterval(-40), ranFor: ranFor)
    }

    @Test("沒滑過的列跟沒有圖釘的版面逐像素相同，時間貼著右緣（一般列、精簡列）")
    func pinTakesNoWidth() throws {
        let item = crowded(try item("示範：登入流程"), idle: 180)
        func check(_ view: some View, y: CGFloat) throws {
            let size = CGSize(width: 356, height: measured(view))
            #expect(try changed(view, view.environment(\.omitsRowPins, true), size: size) == nil)
            // 時間最後一個字到右緣，中間沒有留給圖釘的空位。
            let time = try #require(try ink(view, in: CGRect(x: 300, y: y, width: 55, height: 16)))
            #expect(time.maxX >= edge - 2 && time.maxX <= edge, "\(time)")
        }
        try check(crowdedRow(item), y: 9)
        try check(compactRow(item), y: 2)
    }

    @Test("一般列滑過：只有「時間＋圖釘」那一格變，時間藏起來", arguments: [
        "示範：付款頁重構", "示範：匯出報表", "示範：登入流程",
    ])
    func hoverOnRows(title: String) throws {
        let item = try item(title)
        let time = timeWidth(SessionElapsed.label(startedAt: item.session.session.startedAt,
                                                  now: now))
        try expectSwap(row(item, Log()), id: item.id, time: time, y: 9)
    }

    @Test("沒有先放著的精簡列也一樣")
    func hoverOnCompactRows() throws {
        let item = try item("示範：API 速率限制")
        try expectSwap(compactRow(item), id: item.id,
                       time: timeWidth(PanelCaption.idleAge(item.idleSeconds), size: 9.5), y: 2)
    }

    /// 時間比圖釘寬的列：滑過前那一格左半有字，滑過後那裡是空的。
    func expectSwap(_ view: some View, id: String, time: CGFloat, y: CGFloat) throws {
        let cell = cell(time, y: y)
        let box = try hoverChange(view, id: id)
        #expect(cell.contains(box), "\(box) 超出 \(cell)")
        // 圖釘左邊、時間原本所在的那一段。
        let left = CGRect(x: cell.minX, y: y, width: (cell.width - PinButton.slot - 1).rounded(.down),
                          height: 16)
        #expect(left.width >= 6, "時間太窄，量不到：\(time)")
        #expect(try ink(view, in: left) != nil)
        #expect(try ink(view.environment(\.forcedHoverRow, id), in: left) == nil)
    }

    @Test("做完了的列：有「跑了多久」就蓋在那一格；沒有就放進右邊內距，不蓋狀態字")
    func finishedRows() throws {
        let base = try item("示範：登入流程")
        let timed = crowded(base, idle: 40, finish: finish(base, ranFor: 312))
        try expectSwap(crowdedRow(timed), id: timed.id,
                       time: timeWidth(try #require(FinishCaption.ranFor(312))), y: 9)

        let bare = crowded(base, idle: 40, finish: finish(base, ranFor: nil))
        let box = try hoverChange(crowdedRow(bare), id: bare.id)
        #expect(box.minX >= edge && box.maxX <= 356, "\(box)")
        #expect(pressed(y: headerY) { crowdedRow(bare, $0) } == [.pin(pinned(bare))])
        // 沒滑過時一樣跟沒有圖釘的版面相同。
        #expect(try changed(crowdedRow(bare),
                            crowdedRow(bare).environment(\.omitsRowPins, true),
                            size: CGSize(width: 356, height: measured(crowdedRow(bare)))) == nil)
    }

    @Test("時間比圖釘窄（不知道時畫「—」）：圖釘按得到，不蓋到狀態字")
    func narrowTime() throws {
        let base = try item("示範：登入流程")
        let unknown = crowded(base, idle: nil, startedAt: Date(timeIntervalSince1970: .nan))
        let time = timeWidth(SessionElapsed.label(startedAt: unknown.session.session.startedAt,
                                                  now: now))
        #expect(time < PinButton.slot)
        let box = try hoverChange(crowdedRow(unknown), id: unknown.id)
        // 狀態字的右緣在時間左邊 6pt。
        #expect(box.minX >= edge - time - 6 && box.maxX <= edge, "\(box)")
        #expect(pressed(y: headerY) { crowdedRow(unknown, $0) } == [.pin(pinned(unknown))])

        let compact = try hoverChange(compactRow(unknown), id: unknown.id)
        #expect(cell(0, y: 2).contains(compact), "\(compact)")
        #expect(pressed(y: PanelListLayout.compactRow / 2) { compactRow(unknown, $0) }
                == [.pin(pinned(unknown))])
    }

    @Test("別台電腦的列沒有圖釘：滑過什麼都不變，右邊的字貼著右緣")
    func remoteRowsHaveNoPin() throws {
        let store = tempStore()
        DemoMachines.apply("two", to: store, now: now)
        let state = PanelListState()
        state.synthetic = []
        let remote = try #require(SessionListModel(store: store, state: state).remote
            .first { $0.row.status != .idle })
        func check(_ view: some View, y: CGFloat) throws {
            let size = CGSize(width: 356, height: measured(view))
            #expect(try changed(view, view.environment(\.forcedHoverRow, remote.id),
                                size: size) == nil)
            let word = try #require(try ink(view, in: CGRect(x: 300, y: y, width: 55, height: 16)))
            #expect(word.maxX >= edge - 2 && word.maxX <= edge, "\(word)")
        }
        try check(RemoteSessionRowView(item: remote), y: 9)
        try check(CompactRemoteRow(item: remote), y: 2)
    }

    /// 螢幕外的視窗。`body` 拿到裝著 view 的那一個。
    func hosted<T>(_ view: some View, _ body: (NSView, NSWindow) throws -> T) rethrows -> T {
        let hosting = NSHostingView(rootView: view.frame(width: 356))
        hosting.frame = NSRect(origin: .zero, size: hosting.fittingSize)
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
        return try body(hosting, window)
    }

    func snapshot(_ view: NSView) throws -> Data {
        view.layoutSubtreeIfNeeded()
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        return try #require(rep.tiffRepresentation)
    }

    /// 游標移進、移出列。事件是合成的，送給 view 自己掛的追蹤區。
    func hover(_ view: NSView, _ window: NSWindow, entering: Bool) throws {
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        let middle = NSPoint(x: view.bounds.midX, y: view.bounds.midY)
        for target in all(view) {
            for area in target.trackingAreas {
                let event = try #require(NSEvent.enterExitEvent(
                    with: entering ? .mouseEntered : .mouseExited,
                    location: entering ? middle : NSPoint(x: -50, y: -50),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                    trackingNumber: unsafeBitCast(area, to: Int.self), userData: nil))
                let owner = area.owner as? NSResponder
                if entering { owner?.mouseEntered(with: event) } else { owner?.mouseExited(with: event) }
            }
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    }

    /// 送事件、等畫面變成要的樣子，最多 5 秒。
    ///
    /// ⚠️ 整套一起跑時，測試行程偶爾整個收不到合成的滑鼠事件，連沒有我們程式碼的對照畫面
    /// 都收不到〔實測〕。螢幕鎖著時單獨跑也會，沒鎖時也發生過，為什麼還沒查到。
    /// 那時測不出接線對不對：記成已知問題，不算失敗也不算通過。
    /// 對照收得到而我們的列沒變，才是接線壞了。
    func settles(_ view: NSView, _ window: NSWindow, entering: Bool,
                 _ done: (Data) -> Bool) throws {
        func areas(_ view: NSView) -> Int {
            view.trackingAreas.count + view.subviews.map(areas).reduce(0, +)
        }
        let deadline = Date().addingTimeInterval(5)
        repeat {
            try hover(view, window, entering: entering)
            if done(try snapshot(view)) { return }
        } while Date() < deadline
        let control = HoverControl.Log()
        let controlChanged = try hosted(HoverControl(log: control)) { view, window in
            let before = try snapshot(view)
            try hover(view, window, entering: true)
            return try snapshot(view) != before
        }
        if control.calls == 0 {
            withKnownIssue("這次測不了滑鼠移入：對照畫面也收不到事件") {
                Issue.record("測不了，不是通過")
            }
            return
        }
        Issue.record("""
            畫面沒變：entering=\(entering) 追蹤區=\(areas(view)) \
            visible=\(window.isVisible) occluded=\(!window.occlusionState.contains(.visible)) \
            對照收到=\(control.calls) 對照變了=\(controlChanged) 無障礙樹=\(accessibilityTreeOn)
            """)
    }

    @Test("游標移進去畫面就變、移出去變回來（一般列與精簡列）")
    func onHoverIsWired() throws {
        let look = try item("示範：版面草稿")
        let compact = CompactSessionRow(item: look, note: look.lookNote, now: now,
                                        pinning: RowPinning(item: look, act: { _ in }))
        func check(_ row: some View) throws {
            try hosted(row) { view, window in
                let before = try snapshot(view)
                try settles(view, window, entering: true) { $0 != before }
                try settles(view, window, entering: false) { $0 == before }
            }
        }
        try check(compact)
        try check(self.row(try item("示範：登入流程"), Log()))
    }

    /// 無障礙樹上的每一個名字。
    func labels(_ element: Any) -> [String] {
        guard let node = element as? NSObject else { return [] }
        var out: [String] = []
        // 按鈕的名字在 label，單純的字在 value。
        for name in ["accessibilityLabel", "accessibilityValue"] {
            let selector = NSSelectorFromString(name)
            if node.responds(to: selector),
               let text = node.perform(selector)?.takeUnretainedValue() as? String {
                out.append(text)
            }
        }
        let children = NSSelectorFromString("accessibilityChildren")
        if node.responds(to: children),
           let kids = node.perform(children)?.takeUnretainedValue() as? [Any] {
            out += kids.flatMap(labels)
        }
        return out
    }

    static let enhancedUI = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")

    var accessibilityTreeOn: Bool {
        (NSApplication.shared.accessibilityAttributeValue(Self.enhancedUI) as? NSNumber)?
            .boolValue ?? false
    }

    /// SwiftUI 只在有輔助工具時才建無障礙樹；這裡只對測試行程自己開，用完還原。
    func withAccessibilityTree<T>(_ body: () throws -> T) rethrows -> T {
        let before = accessibilityTreeOn
        NSApplication.shared.accessibilitySetValue(true, forAttribute: Self.enhancedUI)
        defer { NSApplication.shared.accessibilitySetValue(before, forAttribute: Self.enhancedUI) }
        return try body()
    }

    @Test("打開的無障礙樹用完還原")
    func accessibilityTreeIsRestored() {
        // 先關掉：別的測試留下的值會讓沒還原也看起來一樣。
        NSApplication.shared.accessibilitySetValue(false, forAttribute: Self.enhancedUI)
        withAccessibilityTree { #expect(accessibilityTreeOn) }
        #expect(!accessibilityTreeOn)
    }

    @Test("VoiceOver 念得到：沒滑過的圖釘也在")
    func voiceOverLabels() throws {
        try withAccessibilityTree { try checkLabels() }
    }

    private func checkLabels() throws {
        let decide = try item("示範：付款頁重構")
        let found = hosted(row(decide, Log())) { view, _ in labels(view) }
        #expect(found.contains("釘選示範：付款頁重構"), "\(found)")
        #expect(found.contains("先放著示範：付款頁重構"), "\(found)")
        // 滑過時時間變透明，但還念得到。
        let time = SessionElapsed.label(startedAt: decide.session.session.startedAt, now: now)
        let over = hosted(row(decide, Log()).environment(\.forcedHoverRow, decide.id)) { view, _ in
            labels(view)
        }
        #expect(over.contains(time), "\(time)／\(over)")
        let pin = try #require(model(state("pinned", pins: true)).pins.first)
        let pinnedFound = hosted(pinnedRow(pin, Log())) { view, _ in labels(view) }
        #expect(pinnedFound.contains("取消釘選示範：登入流程"), "\(pinnedFound)")

        // 精簡列的先放著沒滑過也在；滑過時讓位的那句話仍念得到，而且只念一次。
        let look = try item("示範：版面草稿")
        let note = try #require(look.lookNote)
        for hovered in [nil, look.id] {
            let found = hosted(compactRow(look).environment(\.forcedHoverRow, hovered)) { view, _ in
                labels(view)
            }
            #expect(found.contains("先放著示範：版面草稿"), "\(found)")
            #expect(found.filter { $0 == note }.count == 1, "\(found)")
        }
    }

    // ── 版面與字 ───────────────────────────────────────────────

    @Test("釘選列多了先放著，標題仍有 170pt 以上")
    func titleStaysReadable() throws {
        let entry = try #require(model(state("pinned-five", pins: true)).pins.last)
        #expect(entry.setAsideRow != nil)
        let long = PinEntry(row: PinnedRow(
            id: entry.id, title: String(repeating: "很長的標題", count: 8), project: "demo",
            state: entry.row.state, agents: nil, tickets: nil),
                            item: entry.item)
        var width: CGFloat = 0
        var view = pinnedRow(long, Log())
        view.titleWidth = { width = $0 }
        look.click(view.frame(width: 356), { _ in [] })
        print("釘選列有「先放著」時標題寬 \(width)pt")
        #expect(width >= 170)
    }

    @Test("help 與 VoiceOver 的字")
    func captions() {
        #expect(PanelCaption.pinAction("甲", pinned: false) == "釘選甲")
        #expect(PanelCaption.pinAction("甲", pinned: true) == "取消釘選甲")
        #expect(PanelCaption.setAsideAction("甲") == "先放著甲")
    }
}

// MARK: - 只給既有的畫面測試

// 那些測試只看版面與像素，不看按鈕；出貨的程式碼沒有這些預設值。

extension SessionLists {
    init(model: SessionListModel, now: Date, contextThresholds: ContextThresholds,
         offscreen: Bool = false, toggle: @escaping (PanelListLayout.Expansion) -> Void) {
        self.init(model: model, now: now, contextThresholds: contextThresholds,
                  offscreen: offscreen, toggle: toggle, act: { _ in })
    }
}

extension MainSectionsContent {
    init(model: SessionListModel, now: Date, contextThresholds: ContextThresholds) {
        self.init(model: model, now: now, contextThresholds: contextThresholds, act: { _ in })
    }
}

extension CompactRowsContent {
    init(model: SessionListModel, area: PanelListLayout.Expansion, now: Date) {
        self.init(model: model, area: area, now: now, act: { _ in })
    }
}

extension CompactSessionRow {
    init(item: SessionListItem, note: String?, now: Date,
         titleWidth: @escaping (CGFloat) -> Void) {
        self.init(item: item, note: note, now: now,
                  pinning: RowPinning(item: item, act: { _ in }), titleWidth: titleWidth)
    }
}

extension PinnedSection {
    init(entries: [PinEntry], now: Date, contextThresholds: ContextThresholds) {
        self.init(entries: entries, refusal: nil, now: now,
                  contextThresholds: contextThresholds, act: { _ in })
    }
}

/// 滑過就變色，別的都沒有。
private struct HoverControl: View {
    @MainActor final class Log { var calls = 0 }
    let log: Log
    @State private var on = false
    var body: some View {
        Rectangle().fill(on ? Color.red : Color.blue).frame(width: 100, height: 30)
            .onHover { log.calls += 1; on = $0 }
    }
}

extension PinnedSectionContent {
    init(entries: [PinEntry], fit: PanelListLayout.PinFit, now: Date,
         contextThresholds: ContextThresholds) {
        self.init(entries: entries, fit: fit, refusal: nil, now: now,
                  contextThresholds: contextThresholds, act: { _ in })
    }
}

extension PinnedRowView {
    init(entry: PinEntry, now: Date, contextThresholds: ContextThresholds) {
        self.init(entry: entry, now: now, contextThresholds: contextThresholds, act: { _ in })
    }
}
