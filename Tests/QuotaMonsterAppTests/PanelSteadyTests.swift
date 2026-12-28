import AppKit
import SwiftUI
import Testing
@testable import QuotaMonsterApp
@testable import QuotaMonsterCore

/// 面板用量段在開著時只收不放。監看器是假的（`MainWindowTests.Rig`）、列全部是編的，
/// 版面在沒有放上螢幕的 hosting view 裡排。
@Suite("面板用量段 —— 開著時只收不放", .serialized)
@MainActor
struct PanelSteadyTests {

    typealias Rig = MainWindowTests.Rig
    typealias Host = SettingsPageTests.Host

    /// 三個帳號、1 張等你、展開「執行中」、釘 3 個；只有執行中那張的 agent 行數會變。
    @MainActor
    struct Scene {
        let rig: Rig
        let store: DataStore
        let usage: PanelUsageModel
        let now: Date

        init() async throws {
            rig = try Rig()
            try await rig.start()
            now = Date()
            store = DemoAccounts.store(count: 3, now: now)
            var p = store.preferences
            p.panelStyle = .full
            p.showsPanelUsage = true
            store.setPreferences(p, persist: false)
            usage = PanelUsageModel(store: store, feeds: rig.shell.feeds)
        }

        private func item(_ id: String, pid: Int32, _ status: SessionStatus,
                          agents: Int) -> SessionListItem {
            let session = LiveSession(session: ClaudeSession(
                pid: pid, sessionId: id, cwd: "/tmp/demo/\(id)",
                startedAt: now.addingTimeInterval(-600), status: status))
            let nodes = (0..<agents).map { i in
                AgentNode(meta: AgentMeta(agentId: "\(id)-\(i)", agentType: "general-purpose",
                                          description: "sample agent \(i)", spawnDepth: 1),
                          runState: .running)
            }
            let tree = nodes.isEmpty ? nil : AgentTree(sessionId: id, agents: nodes, workflows: [])
            return SessionListItem(session: session, title: "sample \(id)", tree: tree,
                                   context: nil, finish: nil, idleSeconds: nil)
        }

        func list(agents: Int) -> PanelListState {
            let list = PanelListState()
            list.synthetic = [item("wait", pid: 90_001, .waiting(.inputNeeded), agents: 0),
                              item("run", pid: 90_002, .busy, agents: agents)]
            list.pins = DemoSections.pins("pinned", now: now)
            list.expanded = .running
            return list
        }

        func panel(agents: Int, cap: CGFloat?, usage shown: PanelUsageModel? = nil) -> PanelView {
            PanelView(store: store, listState: list(agents: agents), maxHeight: cap,
                      usage: shown ?? usage)
        }

        /// 剛好畫得出用量段的最小上限高度。
        func threshold(agents: Int) -> CGFloat? {
            var p = store.preferences
            p.showsPanelUsage = false
            store.setPreferences(p, persist: false)
            let height = NSHostingController(rootView: panel(agents: agents, cap: nil))
                .view.fittingSize.height
            p.showsPanelUsage = true
            store.setPreferences(p, persist: false)
            let lists = SessionListModel(store: store, state: list(agents: agents)).lists
            let section = NSHostingController(rootView: VStack(spacing: 0) {
                PanelUsageSection(summary: nil, status: .preparing, open: {})
                Divider()
            }.frame(width: 380)).view.fittingSize.height
            return stride(from: CGFloat(300), through: 2_000, by: 1).first {
                PanelFit.drawsOptional(section, top: height - lists.natural, block: lists.natural,
                                       lists: lists, into: $0)
            }
        }
    }

    /// 排版；版面的回報排在下一拍。
    private func lay(_ view: NSView, height: CGFloat? = nil) async throws {
        let fitting = view.fittingSize
        view.frame = NSRect(x: 0, y: 0, width: fitting.width, height: height ?? fitting.height)
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
    }

    @Test("放不下收掉一次，agent 行數降回去也不再冒出來；關掉再開才重判")
    func latchesUntilClosed() async throws {
        let scene = try await Scene()
        defer { scene.rig.close() }
        let two = try #require(scene.threshold(agents: 2))
        let three = try #require(scene.threshold(agents: 3))
        try #require(two < three, "前提：第三行讓它放不下")
        let cap = three - 1
        let usage = scene.usage
        let view = NSHostingView(rootView: scene.panel(agents: 2, cap: cap))
        usage.open()
        try await lay(view)
        #expect(!usage.dropped)
        #expect(try await scene.rig.usageRunsAfter100Seconds(), "前提：兩行時畫得出來")

        view.rootView = scene.panel(agents: 3, cap: cap)
        try await lay(view)
        #expect(usage.dropped)
        #expect(try await !scene.rig.usageRunsAfter100Seconds())

        // 收掉之前就排好隊、收掉之後才到的回報。
        usage.placed(fits: true)
        #expect(try await !scene.rig.usageRunsAfter100Seconds())

        view.rootView = scene.panel(agents: 2, cap: cap)
        try await lay(view)
        #expect(usage.dropped, "同一次打開期間不可以清掉")
        #expect(try await !scene.rig.usageRunsAfter100Seconds(), "又冒出來了")

        usage.close()
        #expect(!usage.dropped)
        usage.open()
        try await lay(view)
        #expect(!usage.dropped)
        #expect(try await scene.rig.usageRunsAfter100Seconds(), "重開要重新判斷")
    }

    @Test("收掉之後那一段不在 view 樹裡：可及性樹沒有、按不到")
    func droppedSectionIsGone() async throws {
        let scene = try await Scene()
        defer { scene.rig.close() }
        let two = try #require(scene.threshold(agents: 2))
        let three = try #require(scene.threshold(agents: 3))
        try #require(two < three)
        var opened = 0
        func panel(_ agents: Int) -> PanelView {
            var view = scene.panel(agents: agents, cap: three - 1)
            view.openUsage = { opened += 1 }
            return view
        }
        let hosting = NSHostingView(rootView: panel(2))
        // 有標題列、不 order：不會出現在螢幕上。
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: three),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.contentView = hosting
        defer { window.close() }
        scene.usage.open()
        try await lay(hosting)
        let host = Host(existing: window)
        #expect(host.ids.contains("panel.usage"), "前提")

        hosting.rootView = panel(3)
        try await lay(hosting)
        Host.settle()
        #expect(!host.ids.contains("panel.usage"))
        #expect(!host.press("panel.usage"))
        #expect(opened == 0)
        ScreenGuard.check()
    }

    /// 版面單獨排：分到 `height`、上限 `cap`。回傳回報過的「畫不畫」與放不下的次數。
    private func report(height: CGFloat, cap: CGFloat?) async throws
        -> (shows: [Bool], overflows: Int) {
        final class Seen { var shows: [Bool] = []; var overflows = 0 }
        let seen = Seen()
        let outside = OutsideHeight()
        outside.value = 40
        let view = NSHostingView(rootView: PanelUsageRoom(
            opening: 0,
            lists: PanelListLayout.lists(pinned: 0, needsYou: [], running: [], lookCount: 0,
                                         idleCount: 0, expanded: .nothing),
            cap: cap, outside: outside, overflowed: { seen.overflows += 1 },
            placed: { seen.shows.append($0) }) {
                Color.clear.frame(width: 380, height: 100)
                Color.clear.frame(width: 380, height: 50)
                Color.clear.frame(width: 380).frame(minHeight: 20, idealHeight: 200, maxHeight: 200)
            }
            .frame(height: height, alignment: .top))
        try await lay(view)
        return (seen.shows, seen.overflows)
    }

    @Test("過渡中的暫時高度只藏這一拍；放不放得下只拿上限問（扣掉外面那一塊）")
    func onlyTheCapLatches() async throws {
        let squeezed = try await report(height: 320, cap: 600)
        #expect(squeezed.shows.last == false, "前提：暫時高度下版面沒畫它")
        #expect(squeezed.overflows == 0)

        // 內容 100＋50＋200＝350，外面 40：上限 390 剛好、389 放不下。
        #expect(try await report(height: 350, cap: 390).overflows == 0)
        #expect(try await report(height: 350, cap: 389).overflows > 0)
        #expect(try await report(height: 320, cap: nil).overflows == 0, "不知道上限")
    }

    /// 出貨的面板自己量外面那一塊：剛好夠的上限不收，少 1pt 收。
    @Test("面板量得到用量版面以外那一塊的高度")
    func panelMeasuresTheOutside() async throws {
        let scene = try await Scene()
        defer { scene.rig.close() }
        let two = try #require(scene.threshold(agents: 2))
        for (cap, dropped) in [(two, false), (two - 1, true)] {
            let view = NSHostingView(rootView: scene.panel(agents: 2, cap: cap))
            scene.usage.open()
            try await lay(view)
            #expect(scene.usage.dropped == dropped, "上限 \(cap)")
            scene.usage.close()
        }
    }

    @Test("不知道上限（量自然高度）與上限很大都不立旗標")
    func naturalHeightDoesNotLatch() async throws {
        let scene = try await Scene()
        defer { scene.rig.close() }
        let usage = scene.usage
        usage.open()
        for cap in [nil, 5_000] as [CGFloat?] {
            let view = NSHostingView(rootView: scene.panel(agents: 3, cap: cap))
            _ = view.fittingSize
            try await lay(view)
            try await lay(view, height: 320)
            #expect(!usage.dropped, "\(String(describing: cap))")
        }
    }

    @Test("面板關著時的回報不立旗標")
    func closedPanelDoesNotLatch() async throws {
        let scene = try await Scene()
        defer { scene.rig.close() }
        scene.usage.overflowed()
        #expect(!scene.usage.dropped)
        let view = NSHostingView(rootView: scene.panel(agents: 3, cap: 500))
        try await lay(view)
        #expect(!scene.usage.dropped)
        scene.usage.open()
        try await lay(view)
        #expect(scene.usage.dropped, "打開後照上限重判")
    }

    // ── 版面收掉時丟到畫面外 ───────────────────────────────────

    final class SeenX: @unchecked Sendable { var minX: CGFloat? }

    struct RecordX: Layout {
        let seen: SeenX

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews,
                          cache: inout ()) -> CGSize {
            subviews.first?.sizeThatFits(proposal) ?? .zero
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: Subviews, cache: inout ()) {
            seen.minX = bounds.minX
            subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                                  proposal: ProposedViewSize(bounds.size))
        }
    }

    @Test("版面不畫的那一段擺在畫面外", arguments: [(340, false), (600, true)] as [(CGFloat, Bool)])
    func hiddenSectionIsPlacedOffscreen(cap: CGFloat, shown: Bool) async throws {
        let seen = SeenX()
        let view = NSHostingView(rootView: CappedHeight(cap: cap) {
            PanelUsageRoom(opening: 0,
                           lists: PanelListLayout.lists(pinned: 0, needsYou: [], running: [],
                                                        lookCount: 0, idleCount: 0,
                                                        expanded: .nothing),
                           placed: { _ in }) {
                Color.clear.frame(width: 380, height: 100)
                RecordX(seen: seen) { Color.clear.frame(width: 380, height: 50) }
                Color.clear.frame(width: 380).frame(minHeight: 20, idealHeight: 200, maxHeight: 200)
            }
        })
        try await lay(view)
        let x = try #require(seen.minX)
        if shown {
            #expect(x > -1_000)
        } else {
            #expect(x <= -5_000)
        }
    }
}
