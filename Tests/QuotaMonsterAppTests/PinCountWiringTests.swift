import Foundation
import SwiftUI
import Testing
@testable import QuotaMonsterApp
@testable import QuotaMonsterCore

/// 數字有沒有套到釘選與先放著：tooltip、`--dump`、表頭、總計行、簡易版面。
/// 資料全部是合成的；假家目錄，pid 用測試行程自己的。
@Suite("釘選與先放著 —— 各處的數字")
@MainActor
struct PinCountWiringTests {

    static let id = "00000000-0000-0000-0000-00000000f101"
    let now = Date(timeIntervalSince1970: 2_000_000)
    let pixel = PanelQuotaWiringTests()

    // ── 真的 store：tooltip 與 --dump ──────────────────────────

    private func home(reply: String, status: String = "idle") throws -> URL {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("qm-counts-\(UUID().uuidString)")
        let sessions = root.appendingPathComponent(".claude/sessions")
        let slug = root.appendingPathComponent(".claude/projects/-tmp-fake")
        try fm.createDirectory(at: sessions, withIntermediateDirectories: true)
        try fm.createDirectory(at: slug, withIntermediateDirectories: true)

        let pid = getpid()
        let started = try #require(ProcessLiveness.processStartTime(pid))
        let ms = Int(started.timeIntervalSince1970 * 1000)
        let entry = """
        {"pid":\(pid),"sessionId":"\(Self.id)","cwd":"/tmp/fake","startedAt":\(ms),\
        "status":"\(status)","entrypoint":"claude-desktop"}
        """
        try Data(entry.utf8).write(to: sessions.appendingPathComponent("0.json"))
        let line = """
        {"type":"assistant","message":{"id":"m","stop_reason":"end_turn",\
        "content":[{"type":"text","text":"\(reply)"}]}}

        """
        try Data(line.utf8).write(to: slug.appendingPathComponent("\(Self.id).jsonl"))
        return root
    }

    private func store(_ home: URL) -> DataStore {
        let store = DataStore(home: home)
        store.refresh()
        #expect(store.sessions.count == 1)
        return store
    }

    private func row(_ store: DataStore) throws -> PanelRowSummary {
        try #require(store.sessionListItems.first).summary
    }

    private func pin(_ store: DataStore) throws {
        let s = try #require(store.sessions.first)
        #expect(store.perform(.pin(PinnedSession(s, title: "示範：釘的", configDir: nil))) == nil)
    }

    private func tooltip(_ store: DataStore) -> String {
        StatusItemController.tooltip(store.glyph, store: store)
    }

    static let quiet = "0 隻 agent 在跑 · （讀數已過期）"
    static let decide = "0 隻 agent 在跑 · 1 個回覆在等你決定 · （讀數已過期）"

    @Test("tooltip：釘選的在等你決定，數字含它")
    func tooltipCountsPinnedDecision() throws {
        let h = try home(reply: "需要你決定：示範內容")
        defer { try? FileManager.default.removeItem(at: h) }
        let store = store(h)
        try pin(store)
        #expect(tooltip(store) == Self.decide)
    }

    @Test("tooltip：釘選的在等你批准，數字含它")
    func tooltipCountsPinnedPrompt() throws {
        let h = try home(reply: "不需要你：示範內容", status: "waiting")
        defer { try? FileManager.default.removeItem(at: h) }
        let store = store(h)
        try pin(store)
        #expect(tooltip(store).contains("1 個 session 在等你"))
    }

    @Test("tooltip：先放著的不算在等你，圖示不因此改變", arguments: [false, true])
    func tooltipSkipsSetAside(pinned: Bool) throws {
        let h = try home(reply: "需要你決定：示範內容")
        defer { try? FileManager.default.removeItem(at: h) }
        let store = store(h)
        if pinned { try pin(store) }
        #expect(tooltip(store) == Self.decide)
        let glyph = store.glyph
        #expect(store.perform(.setAside(try row(store))) == nil)
        #expect(tooltip(store) == Self.quiet)
        #expect(store.glyph == glyph)
    }

    private func dump(_ home: URL, _ store: DataStore) -> String {
        Dump.sectionsLine(store.sessions, headlines: store.headlines, home: home)
    }

    @Test("--dump 的分區行：釘選的在等你，數字含它")
    func dumpCountsPinned() throws {
        let h = try home(reply: "需要你決定：示範內容")
        defer { try? FileManager.default.removeItem(at: h) }
        let store = store(h)
        try pin(store)
        #expect(dump(h, store) == "1 等你 · 0 執行 · 0 可以看 · 0 閒置")
    }

    @Test("--dump 的分區行：讀存下來的先放著")
    func dumpSkipsSetAside() throws {
        let h = try home(reply: "需要你決定：示範內容")
        defer { try? FileManager.default.removeItem(at: h) }
        let store = store(h)
        #expect(store.perform(.setAside(try row(store))) == nil)
        #expect(dump(h, store) == "0 等你 · 0 執行 · 0 可以看 · 1 閒置")
    }

    @Test("--dump 只讀：解不開的 pins.json 原地不動，並寫出沒套用")
    func dumpNeverWrites() throws {
        let h = try home(reply: "需要你決定：示範內容")
        defer { try? FileManager.default.removeItem(at: h) }
        let store = store(h)
        let file = PinStore.defaultURL(home: h)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data("壞掉".utf8).write(to: file)
        #expect(dump(h, store)
                == "1 等你 · 0 執行 · 0 可以看 · 0 閒置（pins.json 讀不懂，沒套用先放著）")
        #expect(try Data(contentsOf: file) == Data("壞掉".utf8))
        #expect(try FileManager.default.contentsOfDirectory(
            atPath: file.deletingLastPathComponent().path) == ["pins.json"])
    }

    // ── 面板：表頭、總計行、簡易版面 ───────────────────────────

    private func tempStore() -> DataStore {
        DataStore(home: FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-counts-\(UUID().uuidString)"))
    }

    private func item(_ id: String, status: SessionStatus = .idle,
                      decide: Bool = false, agents: Int = 0) -> SessionListItem {
        let tree = AgentTree(sessionId: id, agents: (0..<agents).map {
            AgentNode(meta: AgentMeta(agentId: "\(id)-\($0)", agentType: "general-purpose",
                                      description: "示範：子工作", spawnDepth: 1,
                                      toolUseId: nil),
                      runState: .running)
        }, workflows: [])
        return SessionListItem(
            session: LiveSession(session: ClaudeSession(
                pid: 100, sessionId: id, cwd: "/tmp/synthetic/demo",
                startedAt: Date(timeIntervalSince1970: 1_000_000), status: status)),
            title: "示範：\(id)", tree: agents > 0 ? tree : nil, context: nil, finish: nil,
            headline: decide ? TurnHeadline(kind: .decide, text: "示範", turn: .ended) : nil,
            idleSeconds: nil)
    }

    private struct Scene {
        let store: DataStore
        let panel: PanelView
        let model: SessionListModel
    }

    private func scene(_ items: [SessionListItem], pin: [String] = [],
                       setAside: [String] = []) -> Scene {
        let store = tempStore()
        let state = PanelListState()
        state.synthetic = items
        for id in pin {
            let found = items.first { $0.id == id }!
            state.perform(.pin(PinnedSession(found.session, title: found.title, configDir: nil)))
        }
        for id in setAside {
            state.perform(.setAside(items.first { $0.id == id }!.summary))
        }
        return Scene(store: store, panel: PanelView(store: store, listState: state),
                     model: SessionListModel(store: store, state: state))
    }

    private func shot(_ view: some View, height: CGFloat) throws -> Data {
        try pixel.pixels(view.frame(width: 380, height: height, alignment: .top),
                         crop: CGRect(x: 0, y: 0, width: 380, height: height))
    }

    private func header(_ s: Scene) throws -> Data {
        // 表頭以下會因為釘選區而不同，只取表頭。
        try pixel.pixels(s.panel.panelBody.frame(width: 380, height: 900, alignment: .top),
                         crop: CGRect(x: 0, y: 0, width: 380, height: 46))
    }

    private func totals(_ s: Scene) throws -> Data {
        try shot(s.panel.sessionList(s.model), height: 26)
    }

    private func simple(_ s: Scene) throws -> Data {
        try shot(s.panel.simpleContent(s.model), height: 330)
    }

    private var waiting: [SessionListItem] {
        [item("w", status: .waiting(.permissionPrompt)), item("r", status: .busy)]
    }
    private var calm: [SessionListItem] { [item("w", status: .busy), item("r", status: .busy)] }
    private var asked: [SessionListItem] { [item("d", decide: true), item("r", status: .busy)] }
    private var plain: [SessionListItem] { [item("d"), item("r", status: .busy)] }

    @Test("表頭：釘選的在等你，NEEDS YOU 含它")
    func headerCountsPinned() throws {
        let pinned = try header(scene(waiting, pin: ["w"]))
        #expect(pixel.same(pinned, try header(scene(waiting))))
        #expect(!pixel.same(pinned, try header(scene(calm))))
    }

    @Test("表頭：先放著的不算在 NEEDS YOU")
    func headerSkipsSetAside() throws {
        let aside = try header(scene(asked, setAside: ["d"]))
        #expect(pixel.same(aside, try header(scene(plain))))
        #expect(!pixel.same(aside, try header(scene(asked))))
    }

    @Test("總計行：釘選的在等你，數字含它")
    func totalsCountPinned() throws {
        let pinned = try totals(scene(waiting, pin: ["w"]))
        #expect(pixel.same(pinned, try totals(scene(waiting))))
        #expect(!pixel.same(pinned, try totals(scene(calm))))
    }

    @Test("總計行：先放著的不算在等你")
    func totalsSkipSetAside() throws {
        let aside = try totals(scene(asked, setAside: ["d"]))
        #expect(pixel.same(aside, try totals(scene(plain))))
        #expect(!pixel.same(aside, try totals(scene(asked))))
    }

    @Test("簡易版面：釘選的在等你，數字含它")
    func simpleCountsPinned() throws {
        // 有釘選時下面多一塊，只比到它上面。
        let unpinned = scene(waiting)
        let height = NSHostingController(
            rootView: unpinned.panel.simpleContent(unpinned.model).frame(width: 380))
            .view.fittingSize.height - 1
        func top(_ s: Scene) throws -> Data {
            try pixel.pixels(s.panel.simpleContent(s.model)
                                .frame(width: 380, height: 600, alignment: .top),
                             crop: CGRect(x: 0, y: 0, width: 380, height: height))
        }
        let pinned = try top(scene(waiting, pin: ["w"]))
        #expect(pixel.same(pinned, try top(unpinned)))
        #expect(!pixel.same(pinned, try top(scene(calm))))
    }

    @Test("簡易版面：先放著的不算在等你")
    func simpleSkipsSetAside() throws {
        let aside = try simple(scene(asked, setAside: ["d"]))
        #expect(pixel.same(aside, try simple(scene(plain))))
        #expect(!pixel.same(aside, try simple(scene(asked))))
    }

    /// 偏橘的像素有幾個。
    private func orange(_ data: Data) -> Int {
        let bytes = [UInt8](data)
        return stride(from: 0, to: bytes.count, by: 4).count {
            bytes[$0] > 200 && (100...190).contains(bytes[$0 + 1]) && bytes[$0 + 2] < 90
        }
    }

    @Test("簡易版面：「等你」那一段是橘色，沒人在等就沒有橘色")
    func simpleWaitingIsOrange() throws {
        #expect(orange(try simple(scene(waiting))) > 20)
        #expect(orange(try simple(scene(calm))) == 0)
    }

    @Test("簡易版面：第一行三個都是 0 就整行不畫")
    func simpleDropsAnEmptyLine() {
        func height(_ items: [SessionListItem]) -> CGFloat {
            let s = scene(items)
            return NSHostingController(rootView: s.panel.simpleContent(s.model).frame(width: 380))
                .view.fittingSize.height
        }
        // 少的是那一行的字高再加它下面的行距；只少字高 ＝ 空行還佔著行距。
        let line = NSHostingController(
            rootView: Text("1 執行").font(.system(size: 13, weight: .semibold)))
            .view.fittingSize.height
        #expect(height([item("a", status: .busy)]) - height([item("a")]) == line + 3)
    }

    @Test("簡易版面：agent 數跟表頭同一個來源，推定的要講")
    func simpleShowsTheModelsAgents() throws {
        let with = scene([item("r", status: .busy, agents: 3)])
        let without = scene([item("r", status: .busy)])
        #expect(with.model.runningAgents == 3)
        #expect(!pixel.same(try simple(with), try simple(without)))
    }

    @Test("簡易版面：推定的 agent 寫在第二行")
    func simpleSaysWhichAreGuesses() throws {
        func running(likely: Bool) -> [SessionListItem] {
            var one = item("r", status: .busy, agents: 2)
            if likely {
                one = SessionListItem(
                    session: one.session, title: one.title,
                    tree: AgentTree(sessionId: "r", agents: one.tree!.agents.map {
                        AgentNode(meta: $0.meta, runState: .likelyRunning)
                    }, workflows: []),
                    context: nil, finish: nil, idleSeconds: nil)
            }
            return [one]
        }
        let guessed = scene(running(likely: true))
        #expect(guessed.model.runningAgents == 2)
        #expect(guessed.model.likelyRunningAgents == 2)
        #expect(!pixel.same(try simple(guessed), try simple(scene(running(likely: false)))))
    }
}
