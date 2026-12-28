import Foundation
import Testing
@testable import QuotaMonsterApp
@testable import QuotaMonsterCore

/// 拿掉呼叫時，別的測試都不會紅的那幾條接線。假家目錄、合成內容；pid 用測試行程自己的。
@Suite("釘選與可以看 —— 接到 App 的那幾行")
@MainActor
struct PinWiringTests {

    static let id = "00000000-0000-0000-0000-00000000e101"

    private func home(reply: String) throws -> URL {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("qm-pinwire-\(UUID().uuidString)")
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

    /// 帳號一多，tooltip 走另一條路組字；回覆那幾段要照樣帶到。
    @Test("兩個以上帳號：session 那一行也帶「可以看」的數字")
    func multiAccountTooltipKeepsReplies() throws {
        let h = try home(reply: "需要你看：示範內容")
        defer { try? FileManager.default.removeItem(at: h) }
        let store = DataStore(home: h)
        store.refresh()
        #expect(store.sessions.count == 1)
        let accounts = [
            ClaudeAccount(configDir: nil, accountUUID: "uuid-acct-a", planName: "Max"),
            ClaudeAccount(configDir: h.appendingPathComponent(".claude-b"),
                          accountUUID: "uuid-acct-b", planName: "Pro"),
        ]
        store.seedSyntheticAccounts(
            AccountBoard(accounts: accounts, sessionDirs: [:], statusLine: [], witnessed: [:],
                         claudeJSON: nil, reports: UsageReportTracker(), nicknames: [:],
                         now: Date()),
            sessionAccounts: [:])

        let lines = StatusItemController.tooltip(store.glyph, store: store)
            .split(separator: "\n").map(String.init)
        #expect(lines.count == 3)     // 前提：真的走到兩個帳號那一條路
        #expect(lines.last == "0 隻 agent 在跑 · 1 個可以看")
    }
}
