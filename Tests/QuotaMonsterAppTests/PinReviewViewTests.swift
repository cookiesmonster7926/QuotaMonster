import Testing
import AppKit
import SwiftUI
@testable import QuotaMonsterApp
@testable import QuotaMonsterCore

/// 精簡列的先放著、合成行的「另有 N 個」、等你列的記號、收掉的釘選，與面板到畫面的接線。
/// 資料全部是合成的；視窗一律 borderless、開在螢幕外。
@Suite("可以看、等你與釘選區的畫面")
@MainActor
struct PinReviewViewTests {

    let actions = PinActionTests()
    var now: Date { actions.now }
    var pixel: PanelQuotaWiringTests { actions.pixel }

    // ── 精簡列滑過 ─────────────────────────────────────────────

    /// 兩台電腦、長標題。時間寫「—」，那句話才寫得到按鈕那一塊。
    func crowdedLook(_ note: String) throws -> SessionListItem {
        var item = actions.crowded(try actions.item("示範：版面草稿"), idle: nil)
        item.headline = TurnHeadline(kind: .look, text: note)
        return item
    }

    /// 短標題、單機；時間寫「—」，按鈕那一塊本來是空的。
    func roomyLook(_ note: String) throws -> SessionListItem {
        let base = try actions.item("示範：版面草稿")
        return SessionListItem(
            session: base.session, title: base.title, tree: base.tree, context: base.context,
            finish: nil, headline: TurnHeadline(kind: .look, text: note), origin: base.origin,
            idleSeconds: nil)
    }

    func titleWidth(_ item: SessionListItem, hovered: Bool) -> CGFloat {
        var width: CGFloat = 0
        var row = actions.compactRow(item)
        row.titleWidth = { width = $0 }
        actions.look.click(row.environment(\.forcedHoverRow, hovered ? item.id : nil)
            .frame(width: 356), { _ in [] })
        return width
    }

    /// 「先放著」佔的那一塊：圖釘左邊 4pt。
    var buttonRect: CGRect {
        let width = NSHostingController(rootView: SetAsideButton(title: "甲") {})
            .view.fittingSize.width
        let right = actions.edge - PinButton.slot - 4
        return CGRect(x: right - width, y: 3, width: width, height: 14)
    }

    func shot(_ view: some View, width: CGFloat = 356, height: CGFloat,
              crop: CGRect) throws -> Data {
        try pixel.pixels(view.frame(width: width, height: height, alignment: .top), crop: crop)
    }

    @Test("滑過擠的那種列：標題寬度與位置不變，讓位的是後面那句話")
    func theNoteYields() throws {
        let item = try crowdedLook(String(repeating: "甲乙丙丁", count: 8))
        let other = try crowdedLook(String(repeating: "戊己庚辛", count: 8))
        let width = titleWidth(item, hovered: false)
        #expect(width > 40)
        #expect(titleWidth(item, hovered: true) == width)

        let box = try actions.hoverChange(actions.compactRow(item), id: item.id)
        // 標題從內距 9 ＋ 點 10 ＋ 間距 7 開始。
        #expect(box.minX >= 26 + width, "\(box) 動到標題（寬 \(width)）")

        func row(_ item: SessionListItem, hovered: Bool) -> some View {
            actions.compactRow(item).environment(\.forcedHoverRow, hovered ? item.id : nil)
        }
        let rect = buttonRect
        let left = CGRect(x: rect.minX - 45, y: 0, width: 40, height: 20)
        func differs(hovered: Bool, _ crop: CGRect) throws -> Bool {
            !pixel.same(try shot(row(item, hovered: hovered), height: 20, crop: crop),
                        try shot(row(other, hovered: hovered), height: 20, crop: crop))
        }
        // 前提：沒滑過時那句話本來就寫到按鈕那一塊。
        #expect(try differs(hovered: false, rect))
        #expect(try !differs(hovered: true, rect), "那句話疊在按鈕底下")
        #expect(try differs(hovered: true, left), "讓位之後那句話不見了")

        // 兩句只差在看不到的地方：原字沒藏掉的話，它會從截短的那一份後面透出來。
        let first = try crowdedLook("甲甲甲甲甲" + String(repeating: "乙", count: 20))
        let second = try crowdedLook("甲甲甲甲甲" + String(repeating: "丙", count: 20))
        let whole = CGRect(x: 0, y: 0, width: 356, height: 20)
        func shots(hovered: Bool) throws -> Bool {
            pixel.same(try shot(row(first, hovered: hovered), height: 20, crop: whole),
                       try shot(row(second, hovered: hovered), height: 20, crop: whole))
        }
        #expect(try !shots(hovered: false))
        #expect(try shots(hovered: true), "原字跟截短的字疊在一起")
    }

    @Test("沒寫那句話、標題很長：滑過標題一樣寬，按鈕底下不疊別的字")
    func longTitleWithoutNote() throws {
        let base = try actions.item("示範：版面草稿")
        var item = actions.crowded(base, idle: 180,
                                   finish: actions.finish(base, ranFor: nil))
        item.headline = nil
        item.machine = nil
        item.account = nil
        #expect(item.lookNote == nil)
        #expect(titleWidth(item, hovered: true) == titleWidth(item, hovered: false))
        var other = item
        other.origin = .herdr
        #expect(item.origin != other.origin)
        func shots(hovered: Bool) throws -> Bool {
            func one(_ item: SessionListItem) throws -> Data {
                try shot(actions.compactRow(item)
                    .environment(\.forcedHoverRow, hovered ? item.id : nil),
                         height: 20, crop: buttonRect)
            }
            return pixel.same(try one(item), try one(other))
        }
        // 前提：沒滑過時來源標在那一塊裡。
        #expect(try !shots(hovered: false))
        #expect(try shots(hovered: true))
    }

    @Test("按鈕只在滑過時看得見；沒滑過跟沒有按鈕的版面逐像素相同")
    func theButtonOnlyShowsOnHover() throws {
        let brief = try roomyLook("短")
        let row = actions.compactRow(brief)
        #expect(try actions.ink(row, in: buttonRect) == nil)
        #expect(try actions.ink(row.environment(\.forcedHoverRow, brief.id), in: buttonRect) != nil)
        let long = try crowdedLook(String(repeating: "甲乙丙丁", count: 8))
        for item in [try actions.item("示範：版面草稿"), brief, long] {
            let view = actions.compactRow(item)
            #expect(try actions.changed(view, view.environment(\.omitsRowPins, true),
                                        size: CGSize(width: 356, height: 20)) == nil)
        }
    }

    // ── 合成行的「另有 N 個在釘選區」 ──────────────────────────

    func summary(stale: Bool, look: Bool, idle: Bool) -> CombinedSummaryRow {
        let rows = (0..<8).map {
            PanelRowSummary(id: "\($0)", status: .idle, needsHuman: false, headline: nil,
                            idleSeconds: stale ? 10 * 86_400 : 60)
        }
        return CombinedSummaryRow(lookCount: 3, idle: PanelSections(rows).idleSummary,
                                  expanded: .nothing,
                                  lookAlso: look ? "另有 1 個在釘選區" : nil,
                                  idleAlso: idle ? "另有 2 個在釘選區" : nil) { _ in }
    }

    func line(_ view: some View, width: CGFloat) throws -> Data {
        let height = PanelListLayout.combinedLine
        return try shot(view, width: width, height: height,
                        crop: CGRect(x: 0, y: 0, width: width, height: height))
    }

    @Test("兩半各寫各的「另有 N 個」")
    func eachHalfSaysItsOwn() throws {
        let width: CGFloat = 600
        let none = try line(summary(stale: false, look: false, idle: false), width: width)
        let look = try line(summary(stale: false, look: true, idle: false), width: width)
        let idle = try line(summary(stale: false, look: false, idle: true), width: width)
        #expect(!pixel.same(none, look))
        #expect(!pixel.same(none, idle))
        #expect(!pixel.same(look, idle))
    }

    @Test("放不下時先丟「超過 3 天」，再丟「另有 N 個」")
    func dropOrder() throws {
        func ideal(_ view: some View) -> CGFloat {
            NSHostingController(rootView: view.fixedSize()).view.fittingSize.width.rounded(.up)
        }
        let full = ideal(summary(stale: true, look: true, idle: true))
        let noStale = ideal(summary(stale: false, look: true, idle: true))
        let bare = ideal(summary(stale: false, look: false, idle: false))
        #expect(full > noStale && noStale > bare, "\(full) \(noStale) \(bare)")
        func same(_ width: CGFloat, stale: Bool, also: Bool) throws -> Bool {
            pixel.same(
                try line(summary(stale: true, look: true, idle: true), width: width),
                try line(summary(stale: stale, look: also, idle: also), width: width))
        }
        #expect(try !same(full + 2, stale: false, also: true))
        #expect(try same(full - 3, stale: false, also: true))
        #expect(try same(noStale + 2, stale: false, also: true))
        #expect(try !same(noStale + 2, stale: false, also: false))
        #expect(try same(noStale - 3, stale: false, also: false))
    }

    @Test("清單上的合成行帶著釘選的個數")
    func theListPassesThePinnedCounts() throws {
        let state = actions.state()
        for title in ["示範：版面草稿", "示範：API 速率限制"] {
            state.perform(.pin(actions.pinned(try actions.item(title))))
        }
        let m = actions.model(state)
        let height = m.lists.natural
        let plan = m.lists.fitted(into: height)
        let y = plan.pins.height + plan.needsYou.total + plan.gap + plan.running.total
        let crop = CGRect(x: 0, y: y, width: 380, height: PanelListLayout.combinedLine)
        let shipped = try shot(SessionLists(model: m, now: now, contextThresholds: .standard,
                                            offscreen: true, toggle: { _ in }),
                               width: 380, height: height, crop: crop)
        func expected(_ also: String?) throws -> Data {
            try line(CombinedSummaryRow(
                lookCount: m.sections.look.count, idle: m.sections.idleSummary,
                expanded: .nothing, lookAlso: also, idleAlso: also) { _ in }, width: 380)
        }
        #expect(pixel.same(shipped, try expected("另有 1 個在釘選區")))
        #expect(!pixel.same(shipped, try expected(nil)))
    }

    // ── 需要你決定的一般列 ─────────────────────────────────────

    func labels(_ item: SessionListItem) -> [String] {
        actions.withAccessibilityTree {
            actions.hosted(actions.row(item, .init())) { view, _ in actions.labels(view) }
        }
    }

    /// 名稱前那一顆點的中心是不是橘色。
    func orangeDot(_ item: SessionListItem) throws -> Bool {
        let row = actions.row(item, .init())
        let bytes = [UInt8](try shot(row, height: actions.measured(row),
                                     crop: CGRect(x: 13, y: 16, width: 2, height: 2)))
        return bytes[0] > 200 && (100...200).contains(bytes[1]) && bytes[2] < 90
    }

    @Test("需要你決定：橘點加「等你」，不是灰點加 IDLE；剛講完的也一樣")
    func decisionRows() throws {
        let decide = try actions.item("示範：付款頁重構")
        var finished = decide
        finished = SessionListItem(
            session: decide.session, title: decide.title, tree: decide.tree,
            context: decide.context, finish: actions.finish(decide, ranFor: 312),
            headline: decide.headline, origin: decide.origin, idleSeconds: 40)
        for item in [decide, finished] {
            let found = labels(item)
            #expect(found.contains("等你"), "\(found)")
            #expect(!found.contains("IDLE"), "\(found)")
            #expect(!found.contains(FinishCaption.label(
                finishedAt: now.addingTimeInterval(-40), now: now)), "\(found)")
            #expect(try orangeDot(item))
        }
        // 圖釘仍按得到。
        #expect(actions.pressed(y: actions.headerY) { actions.row(finished, $0) }
                == [.pin(actions.pinned(finished))])

        let permission = labels(try actions.item("示範：匯出報表"))
        #expect(permission.contains("等你回覆") && !permission.contains("等你"), "\(permission)")
        let idle = try actions.item("示範：API 速率限制")
        #expect(labels(idle).contains("IDLE"))
        #expect(try !orangeDot(idle))
    }

    // ── 收掉的釘選裡有等你的 ───────────────────────────────────

    @Test("「還有 N 個釘選」只數收掉的裡面在等你的（完整、簡易版面）")
    func hiddenWaitingPins() throws {
        let pins = actions.model(actions.state("pinned-five", pins: true)).pins
        #expect(pins.map { PanelCaption.pinState($0.row.state) }
                == ["執行中", "等你", "做完了", "已關閉", "等你"])
        let fit = PanelListLayout.PinFit(rows: 3, hidden: 2)
        let more = CGRect(x: 0, y: fit.height - PanelListLayout.pinBottom - PanelListLayout.moreLine,
                          width: 380, height: PanelListLayout.moreLine)
        // 露出的裡面有一個在等你；收掉的兩個一個都沒有。
        let quiet = Array(pins.prefix(4)) + [pins[3]]
        // 哪裡都沒有在等你的。
        let none = [pins[0], pins[2], pins[3], pins[3], pins[3]]

        func full(_ entries: [PinEntry]) throws -> Data {
            try shot(PinnedSectionContent(entries: entries, fit: fit, now: now,
                                          contextThresholds: .standard),
                     width: 380, height: fit.height, crop: more)
        }
        func simple(_ entries: [PinEntry]) throws -> Data {
            let height = SimplePinnedBlock.top + fit.height
            return try shot(SimplePinnedBlock(entries: entries, refusal: nil, now: now,
                                              contextThresholds: .standard, act: { _ in }),
                            width: 380, height: height,
                            crop: more.offsetBy(dx: 0, dy: SimplePinnedBlock.top))
        }
        for draw in [full, simple] {
            #expect(!pixel.same(try draw(pins), try draw(quiet)))
            #expect(pixel.same(try draw(quiet), try draw(none)))
        }
    }

    // ── 面板到畫面的接線 ───────────────────────────────────────

    /// 打開時是 `calm`、現在是 `mixed` 的那一份，與直接打開 `mixed` 的那一份。
    func openedAndFresh(_ store: DataStore) throws -> (PanelListState, PanelListState) {
        let state = actions.state()
        state.open(with: actions.items("calm"))
        let fresh = actions.state()
        let frozen = SessionListModel(store: store, state: state)
        #expect(frozen.sections.waitingCount < frozen.current.waitingCount)
        return (state, fresh)
    }

    func full(_ store: DataStore, _ state: PanelListState, crop: CGRect) throws -> Data {
        let panel = PanelView(store: store, listState: state, offscreen: true)
        let model = SessionListModel(store: store, state: state)
        return try shot(panel.sessionList(model), width: 380, height: 900, crop: crop)
    }

    func simple(_ store: DataStore, _ state: PanelListState) throws -> Data {
        let panel = PanelView(store: store, listState: state, offscreen: true)
        let model = SessionListModel(store: store, state: state)
        return try shot(panel.simpleContent(model), width: 380, height: 900,
                        crop: CGRect(x: 0, y: 0, width: 380, height: 900))
    }

    @Test("面板開著時有人開始等你：清單的總計行與簡易版面的數字立刻變")
    func countsFollowNow() throws {
        let store = actions.tempStore()
        let (opened, fresh) = try openedAndFresh(store)
        let totals = CGRect(x: 190, y: 0, width: 190, height: 28)
        #expect(pixel.same(try full(store, opened, crop: totals),
                           try full(store, fresh, crop: totals)))
        #expect(pixel.same(try simple(store, opened), try simple(store, fresh)))
        // 對照：裁下來的那一塊看得到數字。
        let calm = actions.state("calm")
        #expect(!pixel.same(try full(store, calm, crop: totals),
                            try full(store, fresh, crop: totals)))
        #expect(!pixel.same(try simple(store, calm), try simple(store, fresh)))
    }

    @Test("按清單上的「先放著」：列到閒置，而且叫注入端重算高度")
    func setAsideResizes() throws {
        let state = actions.state()
        let store = actions.tempStore()
        var resized = 0
        var panel = PanelView(store: store, listState: state, offscreen: true)
        panel.onPanelStyleChange = { resized += 1 }
        let m = SessionListModel(store: store, state: state)
        let decide = try actions.item("示範：付款頁重構")
        #expect(m.sections.needsYou.first?.id == decide.id)
        // 第一張卡片「需要你決定」那一行右邊。
        actions.look.click(panel.sessionList(m), { size in
            stride(from: 4, to: size.height, by: 4).map { CGPoint(x: 338, y: $0) }
        }, until: { resized > 0 })
        #expect(SessionListModel(store: store, state: state).sections.idle.map(\.id)
            .contains(decide.id))
        #expect(resized == 1)
    }

    /// 黃 10、紅 20：62% 那一列從綠變紅。
    func lowThresholds() -> DataStore {
        let store = actions.tempStore()
        var p = store.preferences
        p.contextYellow = 10
        p.contextRed = 20
        store.setPreferences(p, persist: false)
        return store
    }

    @Test("釘選列的 ctx 用使用者調過的門檻（完整、簡易版面）")
    func pinnedRowsUseTheUsersThresholds() throws {
        let tuned = lowThresholds(), standard = actions.tempStore()
        func state() -> PanelListState { actions.state("pinned", pins: true) }
        // 清單標題與釘選區，不含底下的卡片。
        let pins = CGRect(x: 0, y: 0, width: 380, height: 150)
        #expect(!pixel.same(try full(tuned, state(), crop: pins),
                            try full(standard, state(), crop: pins)))
        #expect(!pixel.same(try simple(tuned, state()), try simple(standard, state())))
    }

    @Test("簡易版面釘選列的「多久」用當下時間")
    func simplePinnedAgeIsNow() throws {
        let store = actions.tempStore()
        store.refresh()      // 空的家目錄；沒讀過的話「這一拍」是很久以前。
        #expect(abs(store.lastRefresh.timeIntervalSinceNow) < 60)
        func state(startedEarlier seconds: TimeInterval) -> PanelListState {
            let then = store.lastRefresh.addingTimeInterval(-seconds)
            let state = PanelListState()
            state.synthetic = DemoSections.items("pinned", now: then)
            state.showDemoPins("pinned", now: then)
            return state
        }
        let fresh = try simple(store, state(startedEarlier: 0))
        #expect(!pixel.same(fresh, try simple(store, state(startedEarlier: 7200))))
        // 起點差 1 秒寫出來的字一樣。拿別的時刻算會印成一長串秒數，1 秒就看得出來。
        #expect(pixel.same(fresh, try simple(store, state(startedEarlier: 1))))
    }
}
