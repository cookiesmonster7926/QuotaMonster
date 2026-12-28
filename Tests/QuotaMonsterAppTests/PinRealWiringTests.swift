import Foundation
import Testing
@testable import QuotaMonsterApp
@testable import QuotaMonsterCore

/// 真資料那條路上，拿掉呼叫也不會讓別的測試紅的接線。假家目錄、合成內容；pid 用測試行程自己的。
@Suite("釘選接上真資料 —— 拒絕的原因與釘選列的內容")
@MainActor
struct PinRealWiringTests {

    static let id = "00000000-0000-0000-0000-00000000e201"

    private func home() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-pinreal-\(UUID().uuidString)")
        for dir in [".claude/sessions", ".claude/projects/-tmp-fake"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(dir),
                                                    withIntermediateDirectories: true)
        }
        var p = Preferences.empty
        p.checksForUpdates = false
        p.readsRexStatus = false
        p.readsUsageReport = false
        #expect(Preferences.save(p, to: Preferences.defaultURL(home: root)))
        return root
    }

    @Test("釘滿 5 個再釘：畫面拿得到「滿了」")
    func refusalReachesTheModel() throws {
        let h = try home()
        defer { try? FileManager.default.removeItem(at: h) }
        let store = DataStore(home: h)
        let state = PanelListState()
        let panel = PanelView(store: store, listState: state, offscreen: true)
        func pin(_ n: Int) {
            panel.act(.pin(PinnedSession(
                sessionId: "demo-\(n)",
                process: ProcessIdentity(pid: Int32(70_000 + n),
                                         startedAt: Date(timeIntervalSince1970: 1_000_000)),
                configDir: nil, title: "示範 \(n)", project: "demo")))
        }
        (1...5).forEach(pin)
        #expect(SessionListModel(store: store, state: state).refusal == nil)
        pin(6)
        #expect(state.synthetic == nil)      // 前提：走的是真資料那一條
        #expect(store.pinBoard.pins.count == 5)
        #expect(SessionListModel(store: store, state: state).refusal == .full)
    }

    @Test("釘選列：等批准時寫等批准，手下有 agent 時寫得出幾個")
    func pinnedRowCarriesWaitingAndAgents() throws {
        let h = try home()
        defer { try? FileManager.default.removeItem(at: h) }
        let pid = getpid()
        let started = try #require(ProcessLiveness.processStartTime(pid))
        let entry = """
        {"pid":\(pid),"sessionId":"\(Self.id)","cwd":"/tmp/fake",\
        "startedAt":\(Int(started.timeIntervalSince1970 * 1000)),"status":"waiting",\
        "waitingFor":"permission prompt","entrypoint":"cli"}
        """
        try Data(entry.utf8)
            .write(to: h.appendingPathComponent(".claude/sessions/\(pid).json"))
        let slug = h.appendingPathComponent(".claude/projects/-tmp-fake")
        let subagents = slug.appendingPathComponent("\(Self.id)/subagents")
        try FileManager.default.createDirectory(at: subagents, withIntermediateDirectories: true)
        try Data("{}\n".utf8).write(to: slug.appendingPathComponent("\(Self.id).jsonl"))
        try Data(#"{"agentType":"general-purpose","description":"fake","spawnDepth":1}"#.utf8)
            .write(to: subagents.appendingPathComponent("agent-k1.meta.json"))
        try Data("{}\n".utf8).write(to: subagents.appendingPathComponent("agent-k1.jsonl"))

        let store = DataStore(home: h)
        store.refresh()
        let state = PanelListState()
        let item = try #require(SessionListModel(store: store, state: state).items.first)
        #expect(item.tree?.runningAgentCount == 1)      // 前提
        PanelView(store: store, listState: state, offscreen: true)
            .act(.pin(RowPinning(item: item, act: { _ in }).session))

        let row = try #require(SessionListModel(store: store, state: state).pins.first).row
        #expect(PanelCaption.pinSentence(row.state) == "等你批准工具呼叫")
        #expect(PanelCaption.pinAgents(row.agents) == "agent 1 跑")
    }
}
