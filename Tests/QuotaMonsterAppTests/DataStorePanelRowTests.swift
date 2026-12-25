import Foundation
import Testing
@testable import QuotaMonsterApp
@testable import QuotaMonsterCore

/// 真資料接到面板的那一段：`DataStore.refresh()` → `sessionListItems` 帶著回覆標記與來源。
/// 假家目錄、合成內容；pid 用測試行程自己的。
@Suite("DataStore —— 面板列的回覆標記與來源")
@MainActor
struct DataStorePanelRowTests {

    static let idle = "00000000-0000-0000-0000-00000000c001"
    static let busy = "00000000-0000-0000-0000-00000000c002"
    static let waiting = "00000000-0000-0000-0000-00000000c003"

    /// 三份 transcript 都**沒有** `<sessionId>/` 兄弟目錄 —— 建樹那一段讀不到它們。
    private func home() throws -> URL {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("qm-row-\(UUID().uuidString)")
        let sessions = root.appendingPathComponent(".claude/sessions")
        let slug = root.appendingPathComponent(".claude/projects/-tmp-fake")
        try fm.createDirectory(at: sessions, withIntermediateDirectories: true)
        try fm.createDirectory(at: slug, withIntermediateDirectories: true)

        let pid = getpid()
        let started = try #require(ProcessLiveness.processStartTime(pid))
        let ms = Int(started.timeIntervalSince1970 * 1000)
        for (n, (id, status)) in [(Self.idle, "idle"), (Self.busy, "busy"),
                                  (Self.waiting, "waiting")].enumerated() {
            // `claude-desktop` 讓來源判定不看測試是在哪個終端機裡跑的。
            let entry = """
            {"pid":\(pid),"sessionId":"\(id)","cwd":"/tmp/fake","startedAt":\(ms),\
            "status":"\(status)","entrypoint":"claude-desktop"}
            """
            try Data(entry.utf8).write(to: sessions.appendingPathComponent("\(n).json"))
            let line = """
            {"type":"assistant","message":{"id":"m","content":[{"type":"text",\
            "text":"需要你決定：示範選項"}]}}

            """
            try Data(line.utf8).write(to: slug.appendingPathComponent("\(id).jsonl"))
        }
        return root
    }

    @Test("閒置與等待帶得到標記、忙碌的不顯示；來源照資料層的判定")
    func rowsCarryHeadlineAndOrigin() throws {
        let h = try home()
        defer { try? FileManager.default.removeItem(at: h) }
        let store = DataStore(home: h)
        store.refresh()                                     // 沒開完成偵測（診斷走的路）
        let items = Dictionary(uniqueKeysWithValues: store.sessionListItems.map { ($0.id, $0) })
        #expect(items.count == 3)
        #expect(items.values.allSatisfy { $0.origin == .desktopApp })

        let expected = "需要你決定：示範選項"
        func needLine(_ id: String) -> String? {
            items[id].flatMap {
                PanelCaption.needLine(session: $0.session, finish: $0.finish,
                                      headline: $0.headline, stalledAgents: 0)
            }
        }
        #expect(needLine(Self.idle) == expected)
        #expect(needLine(Self.waiting) == expected)
        #expect(needLine(Self.busy) == nil)

        let sections = PanelSections(store.sessionListItems.map(\.summary))
        #expect(Set(sections.needsYou.map(\.id)) == [Self.idle, Self.waiting])
        #expect(sections.running.map(\.id) == [Self.busy])
    }
}
