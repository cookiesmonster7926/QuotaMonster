import Foundation
import Testing
@testable import QuotaMonsterApp
@testable import QuotaMonsterCore

/// 「需要你」的證據接到面板的那一段：只看 transcript（`ReplyHeadline`）。
/// Rex pane 報 working 不算反證 —— session 在等背景指令、monitor、MCP task 時它也是 working。
/// 假家目錄、合成內容；pid 用測試行程自己的，掃描器換成替身 —— **不執行 rex**。
@Suite("DataStore —— 回合停了沒有，只看 transcript")
@MainActor
struct DataStoreNeedsYouTests {

    static let id = "00000000-0000-0000-0000-00000000d001"

    private final class FakeMonitor: RexPolling {
        var onOutcome: ((RexScanOutcome) -> Void)?
        func start() {}
        func stop() {}
    }

    private final class Made {
        var monitors: [FakeMonitor] = []
    }

    /// 回合已經 end_turn，註冊表仍報 `status`（黏著的 busy，或背景指令在跑的 shell）。
    private func home(status: String = "busy") throws -> URL {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("qm-needs-\(UUID().uuidString)")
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
        "content":[{"type":"text","text":"需要你決定：示範選項"}]}}

        """
        try Data(line.utf8).write(to: slug.appendingPathComponent("\(Self.id).jsonl"))

        var p = Preferences.empty
        p.checksForUpdates = false          // `start()` 不可以在測試裡連網
        #expect(Preferences.save(p, to: Preferences.defaultURL(home: root)))
        return root
    }

    /// root 與一筆 child（背景工作）同一個狀態。
    private func scan(_ state: RexState) -> RexScanOutcome {
        let records = [nil, "task:fake"].map {
            RexRecord(state: state, id: $0, updatedAt: nil, ownerPid: getpid(), app: "claude-code")
        }
        return .scanned(RexScan(hostId: "local", sessions: 1, blocks: [
            RexBlock(sessionId: "session:1", windowId: "window:1", blockId: "block:1",
                     hostId: "local", records: records)
        ], failedCalls: 0, skippedBlocks: 0))
    }

    private func needLine(_ store: DataStore) -> String? {
        store.sessionListItems.first.flatMap {
            PanelCaption.needLine(session: $0.session, finish: $0.finish,
                                  headline: $0.headline, stalledAgents: 0)
        }
    }

    private func sections(_ store: DataStore) -> PanelSections {
        PanelSections(store.sessionListItems.map(\.summary))
    }

    @Test("註冊表還報 busy、沒有完成標記：end_turn 的那句仍在「需要你」")
    func endedTurnSurvivesStickyRegistry() throws {
        let h = try home()
        defer { try? FileManager.default.removeItem(at: h) }
        let store = DataStore(home: h)
        store.refresh()
        #expect(sections(store).needsYou.map(\.id) == [Self.id])
        #expect(needLine(store) == "需要你決定：示範選項")
    }

    @Test("註冊表 shell、pane 的 root 與 child 都 working、沒有完成標記：仍在「需要你」、那一行仍在")
    func workingPaneDoesNotHide() throws {
        let h = try home(status: "shell")
        defer { try? FileManager.default.removeItem(at: h) }
        let made = Made()
        let store = DataStore(home: h)
        store.makeUsageReportMonitor = { _ in DataStoreAccountsTests.FakeReports() }   // 不執行 claude
        store.makeRexMonitor = { _ in
            let m = FakeMonitor()
            made.monitors.append(m)
            return m
        }
        store.makeRexHostsMonitor = { RexHostsMonitor(home: $0, find: { _ in nil }) }   // 不執行 rex
        store.start()
        defer { store.stop() }
        let monitor = try #require(made.monitors.first)

        monitor.onOutcome?(scan(.working))
        // 前提：pane 真的對上了、是新鮮的 working；完成標記不在。
        #expect(store.placements[Self.id]?.rexPane?.state == .working)
        #expect(store.placements[Self.id]?.rexStale == false)
        #expect(store.sessionListItems.first?.finish == nil)

        #expect(sections(store).needsYou.map(\.id) == [Self.id])
        #expect(sections(store).running.isEmpty)
        #expect(needLine(store) == "需要你決定：示範選項")
        #expect(StatusItemController.tooltip(store.glyph, store: store)
            .contains("1 個回覆在等你決定"))
    }
}
