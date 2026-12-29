import AppKit
import SwiftUI
import Testing
@testable import QuotaMonsterApp
@testable import QuotaMonsterCore

/// 面板開關的接線。`StatusItemController` 不建（會在選單列放一個真的圖示），
/// popover 只建物件、**不展開**。
@Suite("面板開關 —— 展開前凍結、關掉解凍、展開閒置後重算高度")
@MainActor
struct PanelOpenCloseTests {

    static let sid = "00000000-0000-0000-0000-00000000d001"

    private func tempHome() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-openclose-\(UUID().uuidString)")
    }

    /// 假家目錄的註冊表；pid 用測試行程自己的。
    private func register(_ home: URL, status: String) throws {
        let sessions = home.appendingPathComponent(".claude/sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let pid = getpid()
        let started = try #require(ProcessLiveness.processStartTime(pid))
        let entry = """
        {"pid":\(pid),"sessionId":"\(Self.sid)","cwd":"/tmp/fake",\
        "startedAt":\(Int(started.timeIntervalSince1970 * 1000)),\
        "status":"\(status)","entrypoint":"claude-desktop"}
        """
        try Data(entry.utf8).write(to: sessions.appendingPathComponent("0.json"))
    }

    @Test("展開前先重讀、再凍住：之後有人開始等你，列不搬區")
    func prepareToShowFreezes() throws {
        let home = tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try register(home, status: "busy")
        let store = DataStore(home: home)                   // 還沒讀過任何東西
        let state = PanelListState()
        let panel = NSHostingController(rootView: PanelView(store: store, listState: state))

        let size = StatusItemController.prepareToShow(store: store, listState: state,
                                                      panel: panel, visibleHeight: 900)
        #expect(store.sessionListItems.map(\.id) == [Self.sid])
        #expect(size.height > 0 && size.height <= 900)

        try register(home, status: "waiting")
        store.refresh()
        let items = store.sessionListItems
        // 對照組：照實分的話它已經在「需要你」了。
        #expect(PanelSections(items.map(\.summary)).needsYou.map(\.id) == [Self.sid])
        #expect(state.sections(for: items).running.map(\.id) == [Self.sid])
        #expect(state.sections(for: items).needsYou.isEmpty)
    }

    @Test("popover 關掉的通知：解凍、閒置收合回去")
    func closingUnfreezes() {
        let now = Date(timeIntervalSince1970: 2_000_000)
        let popover = NSPopover()
        let state = PanelListState()
        let token = StatusItemController.unfreezeOnClose(of: popover, listState: state)
        defer { NotificationCenter.default.removeObserver(token) }

        state.open(with: DemoSections.items("mixed", now: now)!)
        state.expanded = .idle
        let calm = DemoSections.items("calm", now: now)!     // demo-1 這次是執行中
        #expect(state.sections(for: calm).needsYou.count == 1)

        NotificationCenter.default.post(name: NSPopover.didCloseNotification, object: popover)
        #expect(state.expanded == .nothing)
        #expect(state.sections(for: calm).needsYou.isEmpty)
        #expect(state.sections(for: calm).running.count == 1)
    }

    @Test("展開／收合閒置區會叫注入端重算高度")
    func toggleIdleNotifies() {
        final class Seen { var expanded: [PanelListLayout.Expansion] = [] }
        let seen = Seen()
        let state = PanelListState()
        var view = PanelView(store: DataStore(home: tempHome()), listState: state)
        view.onPanelStyleChange = { seen.expanded.append(state.expanded) }
        view.toggle(.idle)
        view.toggle(.idle)
        // 通知的當下看到的已經是新的狀態。
        #expect(seen.expanded == [.idle, .nothing])
    }
}
