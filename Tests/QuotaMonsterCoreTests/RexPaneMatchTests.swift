import Foundation
import Testing
@testable import QuotaMonsterCore

@Suite("RexPaneMatch —— 註冊表的 pid 對回 Rex 的 pane")
struct RexPaneMatchTests {

    private func record(_ state: RexState, id: String? = nil, pid: Int32?) -> RexRecord {
        RexRecord(state: state, id: id, updatedAt: nil, ownerPid: pid, app: "claude-code")
    }

    private func block(_ name: String, host: String? = "local", _ records: [RexRecord]) -> RexBlock {
        RexBlock(sessionId: "session:\(name)", windowId: "window:\(name)",
                 blockId: "block:\(name)", hostId: host, records: records)
    }

    private func scan(host: String? = "local", _ blocks: [RexBlock]) -> RexScan {
        RexScan(hostId: host, sessions: nil, blocks: blocks, failedCalls: nil, skippedBlocks: 0)
    }

    @Test("root 紀錄的 owner.pid 相等才對得上，帶回 pane 的三個 id 與彙總狀態；來源是 Rex")
    func matches() throws {
        let m = RexPaneMatch.match(
            pids: [90001, 90002],
            scan: scan([block("a", [record(.idle, pid: 90001),
                                    record(.blocked(.question), id: "c", pid: 90001)])]))
        #expect(m.panes[90001] == RexPane(blockId: "block:a", sessionId: "session:a",
                                           windowId: "window:a", state: .blocked(.question)))
        #expect(m.panes[90002] == nil)
        #expect(m.unmatched == [90002: .noRecord])
        #expect(m.origin(of: 90001) == .rex)
        #expect(m.origin(of: 90002) == nil)
    }

    @Test("註冊表裡沒有的 pid 不會憑空多出來")
    func onlyAskedPids() {
        let m = RexPaneMatch.match(pids: [], scan: scan([block("a", [record(.idle, pid: 90001)])]))
        #expect(m.panes.isEmpty)
        #expect(m.unmatched.isEmpty)
    }

    @Test("一個 pid 對到兩個 block → 不對，另外計數")
    func ambiguous() {
        let m = RexPaneMatch.match(
            pids: [90001, 90002],
            scan: scan([block("a", [record(.working, pid: 90001)]),
                        block("b", [record(.done, pid: 90001)]),
                        block("c", [record(.done, pid: 90002)])]))
        #expect(m.panes[90001] == nil)
        #expect(m.origin(of: 90001) == nil)
        #expect(m.panes[90002]?.blockId == "block:c")
        #expect(m.unmatched == [90001: .ambiguous])
    }

    @Test("只有 child 紀錄帶這個 pid → 不對")
    func childRecordOnly() {
        let m = RexPaneMatch.match(
            pids: [90001],
            scan: scan([block("a", [record(.working, id: "c", pid: 90001)])]))
        #expect(m.panes.isEmpty)
        #expect(m.unmatched == [90001: .childOnly])
    }

    @Test("別台主機的 block 不拿 pid 對本機行程，只計數")
    func foreignHost() {
        let m = RexPaneMatch.match(
            pids: [90001, 90002],
            scan: scan([block("far", host: "elsewhere", [record(.working, pid: 90001)]),
                        block("far2", host: "elsewhere", [record(.working, pid: 90002)]),
                        block("near", [record(.done, pid: 90002)])]))
        #expect(m.panes[90001] == nil)
        // 別台的同號 pid 也不可以讓本機那一個變成「對到兩個」
        #expect(m.panes[90002]?.blockId == "block:near")
        #expect(m.foreignBlocks == 2)
        #expect(m.unmatched == [90001: .noRecord])
    }

    @Test("不知道本機 host_id、或 block 沒帶 host_id → 當成別台")
    func unknownHostIsNotLocal() {
        let records = [record(.working, pid: 90001)]
        let noServer = RexPaneMatch.match(pids: [90001], scan: scan(host: nil, [block("a", host: nil, records)]))
        #expect(noServer.panes.isEmpty)
        #expect(noServer.foreignBlocks == 1)
        let noBlock = RexPaneMatch.match(pids: [90001], scan: scan([block("a", host: nil, records)]))
        #expect(noBlock.panes.isEmpty)
        #expect(noBlock.foreignBlocks == 1)
    }

    @Test("沒對上的 session 跑在哪裡：最近的那一層祖先說了算")
    func ancestry() {
        let herdr = "/Users/someone/.local/bin/herdr"
        let rex = "/Users/someone/Library/Application Support/com.superlogical.rex/x/Rex Server.app/Contents/MacOS/rex"
        #expect(RexHosting.classify(ancestorPaths: ["/bin/zsh", herdr, rex]) == .herdr)
        #expect(RexHosting.classify(ancestorPaths: ["/bin/zsh", "/usr/bin/login", rex]) == .rex)
        #expect(RexHosting.classify(ancestorPaths: ["/Applications/Claude.app/Contents/MacOS/Claude"]) == .desktopApp)
        #expect(RexHosting.classify(ancestorPaths: ["/bin/zsh", "/Applications/Example.app/Contents/MacOS/Example"]) == .other)
        #expect(RexHosting.classify(ancestorPaths: []) == .other)
    }
}
