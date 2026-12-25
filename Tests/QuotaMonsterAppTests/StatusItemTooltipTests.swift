import Foundation
import Testing
@testable import QuotaMonsterApp
@testable import QuotaMonsterCore

/// tooltip 的那一段接到 store 上。假家目錄、合成內容；不建 `StatusItemController`
/// （那會在選單列放一個圖示）。pid 用測試行程自己的。
@Suite("圖示的 tooltip —— 接到 store")
@MainActor
struct StatusItemTooltipTests {

    static let id = "00000000-0000-0000-0000-00000000d101"

    private func home(reply: String) throws -> URL {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("qm-tip-\(UUID().uuidString)")
        let sessions = root.appendingPathComponent(".claude/sessions")
        let slug = root.appendingPathComponent(".claude/projects/-tmp-fake")
        try fm.createDirectory(at: sessions, withIntermediateDirectories: true)
        try fm.createDirectory(at: slug, withIntermediateDirectories: true)

        let pid = getpid()
        let started = try #require(ProcessLiveness.processStartTime(pid))
        let ms = Int(started.timeIntervalSince1970 * 1000)
        let entry = """
        {"pid":\(pid),"sessionId":"\(Self.id)","cwd":"/tmp/fake","startedAt":\(ms),\
        "status":"idle","entrypoint":"claude-desktop"}
        """
        try Data(entry.utf8).write(to: sessions.appendingPathComponent("0.json"))
        let line = """
        {"type":"assistant","message":{"id":"m","stop_reason":"end_turn",\
        "content":[{"type":"text","text":"\(reply)"}]}}

        """
        try Data(line.utf8).write(to: slug.appendingPathComponent("\(Self.id).jsonl"))
        return root
    }

    private func tooltip(reply: String) throws -> (text: String, alerting: Bool) {
        let h = try home(reply: reply)
        defer { try? FileManager.default.removeItem(at: h) }
        let store = DataStore(home: h)
        store.refresh()
        #expect(store.sessions.count == 1)
        return (StatusItemController.tooltip(store.glyph, store: store),
                store.glyph.isAlerting)
    }

    @Test("閒置列的回覆要你看：tooltip 多一段，圖示的警示不亮")
    func aReplyToReadShowsInTheTooltip() throws {
        let r = try tooltip(reply: "需要你看：示範內容")
        #expect(r.text == "0 隻 agent 在跑 · 1 個回覆在等你看 · （讀數已過期）")
        #expect(!r.alerting)
    }

    @Test("回覆說不需要你：沒有那一段")
    func aReplyThatNeedsNothingAddsNothing() throws {
        let r = try tooltip(reply: "不需要你：示範內容")
        #expect(r.text == "0 隻 agent 在跑 · （讀數已過期）")
    }
}
