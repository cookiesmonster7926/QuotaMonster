import Foundation
import Testing
@testable import QuotaMonsterCore

/// ⚠️ 值全部是編的；`client ls --json` 的**形狀**取自真的輸出〔實測，Rex 1.0.1〕。
@Suite("RexJump —— 要不要切分頁、切哪一個")
struct RexJumpTests {

    private static let session = "session:00000000-0000-4000-8000-00000000a001"
    private static let other = "session:00000000-0000-4000-8000-00000000a002"
    private static let window = "window:00000000-0000-4000-8000-00000000c001"
    private static let app = "client:00000000-0000-4000-8000-00000000d001"
    private static let app2 = "client:00000000-0000-4000-8000-00000000d002"

    private func block(_ pid: Int32, session: String = session, window: String? = window,
                       host: String = "h", child: Bool = false) -> RexBlock {
        RexBlock(sessionId: session, windowId: window, blockId: "block:\(pid)-\(host)", hostId: host,
                 records: [RexRecord(state: .idle, id: child ? "agent" : nil, updatedAt: nil,
                                     ownerPid: pid, app: "claude-code")])
    }

    private func scan(_ blocks: [RexBlock]) -> RexScan {
        RexScan(hostId: "h", sessions: 1, blocks: blocks, failedCalls: 0, skippedBlocks: 0)
    }

    private func client(_ id: String = app, kind: String? = "app",
                        sessions: [String] = [session], local: Bool = true) -> RexClient {
        RexClient(id: id, kind: kind, sessionIds: sessions, isLocal: local)
    }

    private func plan(_ blocks: [RexBlock]? = nil, clients: [RexClient]? = nil,
                      noClients: Bool = false) -> RexJumpPlan {
        RexJump.plan(pid: 41, scan: scan(blocks ?? [block(41)]),
                     clients: noClients ? nil : (clients ?? [client()]))
    }

    @Test("一個 app client 開著那個 session → 切它，帶 session 與 window")
    func selects() throws {
        guard case .select(let target) = plan(clients: [
            client("client:00000000-0000-4000-8000-00000000d009", sessions: [Self.other]),
            client(),
        ]) else { Issue.record("沒有切"); return }
        #expect(target.clientId == Self.app)
        #expect(target.sessionId == Self.session)
        #expect(target.windowId == Self.window)
        #expect(RexJump.selectArguments(target) == [
            "--autostart=false", "--timeout", "3s", "-C", Self.app, "do", "session.select",
            "session_id=\(Self.session)", "window_id=\(Self.window)",
        ])
    }

    @Test("掃不到、讀不到 client 清單 → 不切")
    func missingInputs() {
        #expect(RexJump.plan(pid: 41, scan: nil, clients: [client()]) == .stay(.noScan))
        #expect(plan(noClients: true) == .stay(.noClientList))
    }

    @Test("pid 對不到一個 pane → 不切，原因照 RexPaneMatch")
    func unmatched() {
        #expect(plan([block(42)]) == .stay(.unmatched(.noRecord)))
        #expect(plan([block(41, child: true)]) == .stay(.unmatched(.childOnly)))
        #expect(plan([block(41), block(41, session: Self.other)]) == .stay(.unmatched(.ambiguous)))
        // 別台主機的同一個 pid 不算。
        #expect(plan([block(41, host: "elsewhere")]) == .stay(.unmatched(.noRecord)))
    }

    @Test("block 不在任何分頁裡 → 不切")
    func noWindow() {
        #expect(plan([block(41, window: nil)]) == .stay(.noWindow))
    }

    @Test("兩個以上的 app client 開著它 → 不猜")
    func severalApps() {
        #expect(plan(clients: [client(), client(Self.app2)]) == .stay(.severalApps))
    }

    @Test("沒有 app client 開著它 → 不切；cli 與沒有 info 的不算")
    func noApp() {
        #expect(plan(clients: []) == .stay(.noApp))
        #expect(plan(clients: [client(kind: "cli"), client(Self.app2, kind: nil)]) == .stay(.noApp))
        #expect(plan(clients: [client(sessions: [Self.other])]) == .stay(.noApp))
        // cli 與 app 同時開著 → 只剩 app 一個，可以切。
        guard case .select = plan(clients: [client(Self.app2, kind: "cli"), client()]) else {
            Issue.record("cli 不該讓它變成兩個"); return
        }
    }

    @Test("別台裝置連過來的 app 不算：不切它的畫面，也不讓本機的變成兩個")
    func otherDevices() {
        #expect(plan(clients: [client(local: false)]) == .stay(.noApp))
        guard case .select(let target) = plan(clients: [client(Self.app2, local: false), client()]) else {
            Issue.record("本機那個該切"); return
        }
        #expect(target.clientId == Self.app)
    }

    @Test("識別碼形狀不對的一律不放進參數", arguments: [
        "", "session:", "window:00", "--help", "session:00 11", "session:00=1",
        "session:00g1", "session:00\n", "block:00000000",
    ])
    func malformed(bad: String) {
        #expect(plan([block(41, session: bad)],
                     clients: [client(sessions: [bad])]) == .stay(.malformedId))
    }

    @Test("window 與 client 的識別碼也要驗")
    func malformedOthers() {
        #expect(plan([block(41, window: "window:1;x")]) == .stay(.malformedId))
        #expect(plan([block(41, window: Self.session)]) == .stay(.malformedId))
        #expect(plan(clients: [client("-S")]) == .stay(.malformedId))
        #expect(plan(clients: [client("client:x y")]) == .stay(.malformedId))
    }

    @Test("client ls 的輸出：拿 client_id、info.kind、session_ids")
    func parsesClients() {
        let json = """
        {"clients":[
          {"client_id":"client:aa","info":{"kind":"app","platform":"macos"},
           "principal":{"kind":"peer","transport":"unix"},
           "session_ids":["session:bb","session:cc"],"connection_state":"connected"},
          {"client_id":"client:ee","info":{"kind":"app"},"principal":{"transport":"tailscale"},
           "session_ids":["session:bb"]},
          {"client_id":"client:dd"},
          {"info":{"kind":"app"}}
        ]}
        """
        #expect(RexClient.parseList(Data(json.utf8)) == [
            RexClient(id: "client:aa", kind: "app", sessionIds: ["session:bb", "session:cc"], isLocal: true),
            RexClient(id: "client:ee", kind: "app", sessionIds: ["session:bb"], isLocal: false),
            RexClient(id: "client:dd", kind: nil, sessionIds: [], isLocal: false),
        ])
        #expect(RexClient.parseList(Data(#"{"clients":[]}"#.utf8)) == [])
        #expect(RexClient.parseList(Data("{}".utf8)) == nil)
        #expect(RexClient.parseList(Data("oops".utf8)) == nil)
        #expect(RexClient.parseList(Data()) == nil)
    }

    @Test("列 client 的指令不啟動 server")
    func listArguments() {
        #expect(RexJump.clientListArguments
                == ["--autostart=false", "--timeout", "3s", "client", "ls", "--json"])
    }

    @Test("只有要叫 Rex 到前面的那一種才去切分頁")
    func appliesOnlyToRex() {
        #expect(RexJump.applies(to: .bundle("com.superlogical.rex")))
        #expect(!RexJump.applies(to: .bundle("com.example.other")))
        #expect(!RexJump.applies(to: .ancestorApp))
        #expect(!RexJump.applies(to: .nothing))
    }
}
