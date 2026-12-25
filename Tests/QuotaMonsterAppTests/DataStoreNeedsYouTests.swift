import Foundation
import Testing
@testable import QuotaMonsterApp
@testable import QuotaMonsterCore

/// 「需要你」的兩份證據接到面板的那一段：transcript（`ReplyHeadline`）與 Rex pane。
/// 假家目錄、合成內容；pid 用測試行程自己的，掃描器換成替身 —— **不執行 rex**。
@Suite("DataStore —— 回合停了沒有，看 transcript 與 Rex pane")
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

    /// 註冊表黏著：回合已經 end_turn，仍報 busy。
    private func home() throws -> URL {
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
        "status":"busy","entrypoint":"claude-desktop"}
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

    private func scan(_ state: RexState) -> RexScanOutcome {
        .scanned(RexScan(hostId: "local", sessions: 1, blocks: [
            RexBlock(sessionId: "session:1", windowId: "window:1", blockId: "block:1",
                     hostId: "local",
                     records: [RexRecord(state: state, id: nil, updatedAt: nil,
                                         ownerPid: getpid(), app: "claude-code")])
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

    @Test("pane working → 那一行拿掉、歸執行中；pane done／idle → 回「需要你」")
    func paneEvidenceReachesThePanel() throws {
        let h = try home()
        defer { try? FileManager.default.removeItem(at: h) }
        let made = Made()
        let store = DataStore(home: h)
        store.makeRexMonitor = { _ in
            let m = FakeMonitor()
            made.monitors.append(m)
            return m
        }
        store.start()
        defer { store.stop() }
        let monitor = try #require(made.monitors.first)

        monitor.onOutcome?(scan(.working))
        #expect(needLine(store) == nil)
        #expect(sections(store).running.map(\.id) == [Self.id])
        #expect(sections(store).needsYou.isEmpty)

        for state in [RexState.done, .idle, .blocked(.question)] {
            monitor.onOutcome?(scan(state))
            #expect(sections(store).needsYou.map(\.id) == [Self.id])
            #expect(needLine(store) == "需要你決定：示範選項")
        }
    }
}
