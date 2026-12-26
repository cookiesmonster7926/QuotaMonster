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

    @Test("閒置帶得到標記、等待寫它在等什麼、忙碌的不顯示；來源照資料層的判定")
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
        // 列帶得到標記，但那一行寫的是它現在在等什麼。
        #expect(items[Self.waiting]?.headline != nil)
        #expect(needLine(Self.waiting) == "INPUT · 它在問你問題")
        #expect(needLine(Self.busy) == nil)

        let sections = PanelSections(store.sessionListItems.map(\.summary))
        #expect(Set(sections.needsYou.map(\.id)) == [Self.idle, Self.waiting])
        #expect(sections.running.map(\.id) == [Self.busy])
    }

    @Test("完成標記與 ctx 帶得到面板列：剛完成的進「需要你」，ctx 那一行畫得出來")
    func rowsCarryFinishAndContext() throws {
        let h = try home()
        defer { try? FileManager.default.removeItem(at: h) }
        // 用沒有回覆標記的一份：它進不進「需要你」只看完成標記。
        let transcript = h.appendingPathComponent(".claude/projects/-tmp-fake/\(Self.idle).jsonl")
        try Data("""
        {"type":"assistant","message":{"id":"m","content":[{"type":"text","text":"示範內容"}]}}

        """.utf8).write(to: transcript)
        let cache = StatusLineCacheReader.defaultDirectory(home: h)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try Data("""
        {"session_id":"\(Self.idle)","context_window":{"used_percentage":42,\
        "context_window_size":200000,"total_input_tokens":84000}}
        """.utf8).write(to: cache.appendingPathComponent("\(Self.idle).json"))

        let store = DataStore(home: h)
        store.refresh()
        func row() throws -> SessionListItem {
            try #require(store.sessionListItems.first { $0.id == Self.idle })
        }
        func section() -> [String] {
            PanelSections(store.sessionListItems.map(\.summary)).idle.map(\.id)
        }
        // 對照組：還沒有完成標記時它在閒置區。
        #expect(try row().finish == nil)
        #expect(section() == [Self.idle])

        let finish = SessionFinish(sessionId: Self.idle,
                                   finishedAt: store.lastRefresh.addingTimeInterval(-90),
                                   ranFor: 60)
        store.seedSyntheticFinish(finish)
        let item = try row()
        #expect(item.finish == finish)
        #expect(item.context?.contextUsedPercent == 42)
        #expect(item.shape.hasContextLine)
        #expect(section().isEmpty)
        let needsYou = PanelSections(store.sessionListItems.map(\.summary)).needsYou
        #expect(needsYou.map(\.id).contains(Self.idle))
    }
}
