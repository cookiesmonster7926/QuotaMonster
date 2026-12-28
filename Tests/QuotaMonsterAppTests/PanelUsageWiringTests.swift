import AppKit
import SwiftUI
import Testing
@testable import QuotaMonsterApp
@testable import QuotaMonsterCore

/// 面板用量段接上真資料之後的接線。監看器是假的（`MainWindowTests.Rig`）、資料全部是編的；
/// popover 只建物件、不展開，面板的版面在沒有視窗的 hosting view 裡排。
@Suite("面板用量段 —— 接線", .serialized)
@MainActor
struct PanelUsageWiringTests {

    typealias Rig = MainWindowTests.Rig
    typealias Host = SettingsPageTests.Host

    private final class FakeHost: StatusButtonHost {
        let statusButton: NSButton? = NSButton()
    }

    private func change(_ store: DataStore, _ edit: (inout Preferences) -> Void) {
        var p = store.preferences
        edit(&p)
        store.setPreferences(p)
    }

    /// 打開面板、版面回報放得下。
    private func openWithRoom(_ rig: Rig) -> PanelUsageModel {
        let usage = rig.shell.panelUsage
        usage.open()
        usage.placed(fits: true)
        return usage
    }

    /// 不開視窗地排一次版；版面的回報排在下一拍。
    private func lay(_ view: NSView) async throws {
        view.frame = NSRect(origin: .zero, size: view.fittingSize)
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
    }

    private func todayOnPage(_ rig: Rig) -> String? {
        guard case .page(let page, _) = rig.window.pages?.usage.screen else { return nil }
        return page.today.value
    }

    // ── 資料 ───────────────────────────────────────────────────

    @Test("面板關著不算；打開就有今天與這 7 天")
    func computesOnlyWhileOpen() async throws {
        let rig = try Rig()
        defer { rig.close() }
        try await rig.start()
        let usage = rig.shell.panelUsage
        #expect(usage.summary == nil && usage.status == .preparing)
        usage.open()
        #expect(usage.status == .ready)
        #expect(usage.summary?.todayText == "1,000")
        #expect(usage.summary?.weekText == "1 萬")

        usage.close()
        rig.advance(86_400)
        rig.feeds.usage.poll()
        try await rig.idle()
        #expect(usage.summary?.todayText == "1,000", "關著的時候不重算")
    }

    @Test("帳本更新時視窗與面板都收到；跨日跟著重算")
    func bothSidesHearTheLedger() async throws {
        let rig = try Rig()
        defer { rig.close() }
        try await rig.start()
        _ = try await rig.open(.usage)
        let usage = openWithRoom(rig)
        try await rig.idle()
        #expect(todayOnPage(rig) == "1,000")
        #expect(usage.summary?.todayText == "1,000")

        rig.advance(86_400)
        rig.feeds.usage.poll()
        try await rig.idle()
        #expect(todayOnPage(rig) != "1,000", "視窗那一邊沒收到")
        #expect(usage.summary?.todayText != "1,000", "面板那一邊沒收到")
    }

    @Test("第一次整理好的那一刻，開著的面板就換成數字")
    func firstResultArrivesWhileOpen() async throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.held.mutate { $0 = true }
        rig.shell.start()
        let usage = openWithRoom(rig)
        #expect(usage.status == .preparing && usage.summary == nil)
        rig.held.mutate { $0 = false }
        try await rig.idle()
        #expect(usage.status == .ready)
        #expect(usage.summary?.todayText == "1,000")
    }

    @Test("單位照偏好：存好的與開著時換的都算數")
    func followsTheUnit() async throws {
        let rig = try Rig(preferences: { $0.tokenUnit = .kmb })
        defer { rig.close() }
        try await rig.start()
        let usage = openWithRoom(rig)
        #expect(usage.summary?.todayText == "1.0K")
        change(rig.store) { $0.tokenUnit = .wanYi }
        try await monitorWait(5) { usage.summary?.todayText == "1,000" }
        #expect(usage.summary?.todayText == "1,000")
    }

    @Test("摘要沒變就不通知（一拍不重畫）")
    func unchangedSummaryDoesNotNotify() async throws {
        let rig = try Rig()
        defer { rig.close() }
        try await rig.start()
        let usage = openWithRoom(rig)
        try await rig.idle()
        let notified = Locked(false)
        withObservationTracking {
            _ = (usage.summary, usage.status)
        } onChange: {
            notified.mutate { $0 = true }
        }
        let scans = rig.usageCalls.value
        rig.advance(100)
        rig.feeds.usage.poll()
        try await rig.idle()
        #expect(rig.usageCalls.value > scans, "前提：真的又跑了一輪")
        #expect(!notified.value)
    }

    // ── 有沒有人在看 ───────────────────────────────────────────

    @Test("打開且放得下才回報在看；關掉收回")
    func watchesOnlyWhileShown() async throws {
        let rig = try Rig()
        defer { rig.close() }
        try await rig.start()
        let usage = rig.shell.panelUsage
        #expect(try await rig.usageRunsAfter100Seconds() == false)
        usage.open()
        #expect(try await rig.usageRunsAfter100Seconds() == false, "版面還沒說放得下")
        usage.placed(fits: true)
        #expect(try await rig.usageRunsAfter100Seconds())
        usage.placed(fits: false)
        #expect(try await rig.usageRunsAfter100Seconds() == false, "因高度收掉還在回報")
        usage.placed(fits: true)
        usage.close()
        #expect(try await rig.usageRunsAfter100Seconds() == false, "關掉面板沒收回")
    }

    @Test("面板與視窗各算各的：面板關掉不收走視窗的那一份")
    func viewersAreIndependent() async throws {
        let rig = try Rig()
        defer { rig.close() }
        try await rig.start()
        _ = try await rig.open(.usage)
        let usage = openWithRoom(rig)
        usage.close()
        #expect(try await rig.usageRunsAfter100Seconds())
    }

    @Test("開關關掉或簡易版面：不回報、不算；開著時切回來跟得上", arguments: [true, false])
    func followsTheSwitch(bySwitch: Bool) async throws {
        let off: (inout Preferences) -> Void = {
            if bySwitch { $0.showsPanelUsage = false } else { $0.panelStyle = .simple }
        }
        let rig = try Rig(preferences: off)
        defer { rig.close() }
        try await rig.start()
        let usage = openWithRoom(rig)
        #expect(!usage.isOn && usage.summary == nil)
        #expect(try await rig.usageRunsAfter100Seconds() == false)

        change(rig.store) { $0.showsPanelUsage = true; $0.panelStyle = .full }
        try await monitorWait(5) { usage.summary != nil }
        #expect(usage.isOn && usage.summary != nil)
        #expect(try await rig.usageRunsAfter100Seconds())

        change(rig.store, off)
        try await Task.sleep(for: .milliseconds(100))
        #expect(try await rig.usageRunsAfter100Seconds() == false)
    }

    // ── 接線 ───────────────────────────────────────────────────

    @Test("app 啟動把面板的用量段接到狀態列面板上")
    func appControllerConnectsThePanel() throws {
        let rig = try Rig()
        defer { rig.close() }
        let app = AppController(
            launch: { controller in
                controller.statusItem = StatusItemController(store: rig.store, host: FakeHost())
                return rig.store
            },
            makeShell: { _ in rig.shell },
            reply: {})
        app.applicationDidFinishLaunching(Notification(name: .init("qm-test")))
        let item = try #require(app.statusItem)
        #expect(item.panelUsage === rig.shell.panelUsage)
        #expect(item.probeHosting.rootView.usage === rig.shell.panelUsage)
    }

    @Test("popover 打開回報、關掉收回；重開一次還是回報得到")
    func popoverOpensAndCloses() async throws {
        let rig = try Rig()
        defer { rig.close() }
        try await rig.start()
        let item = StatusItemController(store: rig.store, host: FakeHost())
        item.panelUsage = rig.shell.panelUsage
        let center = NotificationCenter.default
        for round in 1...2 {
            center.post(name: NSPopover.willShowNotification, object: item.probePopover)
            try await lay(item.probeHosting.view)
            #expect(rig.shell.panelUsage.summary != nil)
            #expect(try await rig.usageRunsAfter100Seconds(), "第 \(round) 次打開")
            center.post(name: NSPopover.didCloseNotification, object: item.probePopover)
            #expect(try await rig.usageRunsAfter100Seconds() == false, "第 \(round) 次關掉")
        }
    }

    @Test("別的 popover 的通知不算")
    func otherPopoversDoNotCount() async throws {
        let rig = try Rig()
        defer { rig.close() }
        try await rig.start()
        let item = StatusItemController(store: rig.store, host: FakeHost())
        item.panelUsage = rig.shell.panelUsage
        NotificationCenter.default.post(name: NSPopover.willShowNotification, object: NSPopover())
        #expect(rig.shell.panelUsage.summary == nil)
    }

    @Test("按用量段：開主視窗的用量頁")
    func clickingOpensTheUsagePage() async throws {
        let rig = try Rig()
        defer { rig.close() }
        try await rig.start()
        let item = StatusItemController(store: rig.store, host: FakeHost())
        item.panelUsage = rig.shell.panelUsage
        var opened: [MainTab] = []
        rig.store.openMainWindow = { opened.append($0) }
        let usage = openWithRoom(rig)

        var view = PanelView(store: rig.store, usage: usage)
        view.openUsage = item.probeHosting.rootView.openUsage
        let host = Host(view)
        defer { host.window.close() }
        #expect(host.press("panel.usage"))
        #expect(opened == [.usage])
    }

    // ── 版面 ───────────────────────────────────────────────────

    /// 用量段加它下面的分隔線。
    private var sectionHeight: CGFloat {
        let usage = VStack(spacing: 0) {
            PanelUsageSection(summary: nil, status: .preparing, open: {})
            Divider()
        }
        return NSHostingController(rootView: usage.frame(width: 380)).view.fittingSize.height
    }

    /// 最擠的那一組：三個帳號、釘 5 個、完整版面。
    private func crowded(cap: CGFloat?, on: Bool) -> CGFloat {
        let store = DemoAccounts.store(count: 3, now: Date())
        var p = store.preferences
        p.panelStyle = .full
        p.showsPanelUsage = on
        store.setPreferences(p, persist: false)
        let state = PanelListState()
        state.synthetic = DemoSections.items("pinned-five", now: store.lastRefresh)
        state.pins = DemoSections.pins("pinned-five", now: store.lastRefresh)
        #expect(SessionListModel(store: store, state: state).lists.pinned == 5)
        let usage = PanelUsageModel(store: store, feeds: nil)
        return NSHostingController(rootView: PanelView(store: store, listState: state,
                                                       maxHeight: cap, usage: usage))
            .view.fittingSize.height
    }

    @Test("最擠：放得下才畫，畫了釘選與清單一列都不多收；收掉時不留空白",
          arguments: [600, 680, 760, 900, 1_000, 1_100, 1_300, 2_000] as [CGFloat])
    func theSectionNeverSqueezesTheList(cap: CGFloat) {
        let natural = crowded(cap: nil, on: false)
        let off = crowded(cap: cap, on: false), on = crowded(cap: cap, on: true)
        #expect(on <= cap)
        if natural + sectionHeight <= cap {
            #expect(on == natural + sectionHeight, "放得下卻沒畫，或高度沒算進去")
        } else {
            #expect(on == off, "不夠高時要跟沒有這一段一模一樣")
        }
    }

    @Test("剛好放得下的高度照畫，少 1pt 就收掉")
    func theBoundaryIsExact() {
        let natural = crowded(cap: nil, on: false)
        let room = natural + sectionHeight
        #expect(crowded(cap: room, on: true) == room)
        #expect(crowded(cap: room - 1, on: true) == crowded(cap: room - 1, on: false))
    }

    @Test("版面回報的跟畫出來的一致，同一個高度排幾次都一樣", arguments: [349, 350, 600] as [CGFloat])
    func theLayoutIsStable(cap: CGFloat) async throws {
        final class Seen { var shows: [Bool] = [] }
        let seen = Seen()
        let rest = PlacedHeights()
        let view = NSHostingView(rootView: CappedHeight(cap: cap) {
            PanelUsageRoom(opening: 0, placed: { seen.shows.append($0) }) {
                Color.clear.frame(width: 380, height: 100)
                Color.clear.frame(width: 380, height: 50)
                RecordPlacement(seen: rest) {
                    Color.clear.frame(width: 380).frame(minHeight: 20, idealHeight: 200, maxHeight: 200)
                }
            }
        })
        for _ in 0..<3 {
            try await lay(view)
            view.needsLayout = true
        }
        #expect(view.fittingSize.height == (cap >= 350 ? 350 : 300))
        #expect(!seen.shows.isEmpty && seen.shows.allSatisfy { $0 == (cap >= 350) }, "\(seen.shows)")
        #expect(rest.last == 200)
    }

    // ── 渲染指令 ───────────────────────────────────────────────

    @Test("--render-panel 畫得出用量段；--demo-usage off 是關掉開關的樣子")
    func renderCommandShowsTheSection() throws {
        func height(_ state: String) throws -> Int {
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("qm-render-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let png = dir.appendingPathComponent("panel.png")
            RenderPanel.run(path: png.path,
                            arguments: ["x", "--demo-accounts", "1", "--demo-usage", state,
                                        "--visible-height", "2000", "--dark"])
            return try #require(NSBitmapImageRep(data: try Data(contentsOf: png))).pixelsHigh
        }
        let grown = try height("ready") - height("off")
        #expect(grown == Int(sectionHeight) * 2)
    }
}
