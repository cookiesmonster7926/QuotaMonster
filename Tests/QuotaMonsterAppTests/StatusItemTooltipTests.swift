import AppKit
import Foundation
import Testing
@testable import QuotaMonsterApp
@testable import QuotaMonsterCore

/// tooltip 的那一段接到 store 上。假家目錄、合成內容；pid 用測試行程自己的。
/// `StatusItemController` 只用假的按鈕主人建 —— **不建 `NSStatusItem`**（那會在選單列放一個
/// 圖示）；它的 popover 只建物件、不展開。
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

    /// 一顆不在任何視窗裡的按鈕，代替選單列上那一顆。
    private final class FakeHost: StatusButtonHost {
        let statusButton: NSButton? = NSButton()
    }

    @Test("畫圖示時把那一串字設到按鈕的 toolTip 上")
    func renderPutsTheTooltipOnTheButton() throws {
        let h = try home(reply: "需要你看：示範內容")
        defer { try? FileManager.default.removeItem(at: h) }
        let store = DataStore(home: h)
        store.refresh()
        let host = FakeHost()
        let controller = StatusItemController(store: store, host: host)   // init 會 render 一次
        #expect(host.statusButton?.toolTip == "0 隻 agent 在跑 · 1 個回覆在等你看 · （讀數已過期）")

        // 圖示沒變、回覆標記變了的那一拍也要換字。
        let glyph = store.glyph
        let line = """
        {"type":"user","message":{"role":"user","content":"好"}}

        """
        let transcript = h.appendingPathComponent(".claude/projects/-tmp-fake/\(Self.id).jsonl")
        let handle = try FileHandle(forWritingTo: transcript)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(line.utf8))
        try handle.close()
        store.refresh()
        #expect(store.glyph == glyph)
        controller.render()
        #expect(host.statusButton?.toolTip == "0 隻 agent 在跑 · （讀數已過期）")
    }

    @Test("回覆說不需要你：沒有那一段")
    func aReplyThatNeedsNothingAddsNothing() throws {
        let r = try tooltip(reply: "不需要你：示範內容")
        #expect(r.text == "0 隻 agent 在跑 · （讀數已過期）")
    }
}
