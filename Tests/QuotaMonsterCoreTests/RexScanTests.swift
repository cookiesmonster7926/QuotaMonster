import Foundation
import Testing
@testable import QuotaMonsterCore

/// ⚠️ 值全部是編的；`Fixtures/rex/scan.json` 的**形狀**取自真的掃描輸出〔實測，Rex 1.0.1〕。
@Suite("RexScan —— Rex 掃描結果的解析與一個 pane 的狀態")
struct RexScanTests {

    private func scan(_ json: String) -> RexScan? { RexScan.parse(Data(json.utf8)) }

    /// 一個 block、給定紀錄的最小輸出。
    private func block(records: String) throws -> RexBlock {
        let s = try #require(scan("""
        {"host_id":"h","blocks":[{"session_id":"session:s","block_id":"block:b","host_id":"h",
         "records":\(records)}]}
        """))
        return try #require(s.blocks.first)
    }

    private func state(_ records: String) throws -> RexState { try block(records: records).state }

    @Test("真實形狀的 fixture：欄位、root 與 child、空紀錄是物件不是陣列")
    func fixtureShape() throws {
        let data = try Data(contentsOf: Fixture.url("rex/scan.json"))
        let s = try #require(RexScan.parse(data))
        #expect(s.hostId == "00000000-0000-4000-8000-0000000000aa")
        #expect(s.sessions == 2)
        #expect(s.failedCalls == 0)
        #expect(s.skippedBlocks == 0)
        #expect(s.blocks.count == 3)
        let first = try #require(s.blocks.first)
        #expect(first.sessionId == "session:00000000-0000-4000-8000-00000000a001")
        #expect(first.windowId == "window:00000000-0000-4000-8000-00000000c001")
        #expect(first.blockId == "block:00000000-0000-4000-8000-00000000b001")
        #expect(first.records.count == 2)
        #expect(first.root?.ownerPid == 90001)
        #expect(first.root?.app == "claude-code")
        #expect(first.records.last?.id == "fakechild00000001")
        // 小數秒 5 位與 6 位都要讀得出來
        #expect(first.records.allSatisfy { $0.updatedAt != nil })
        let at = try #require(first.root?.updatedAt)
        #expect(abs(at.timeIntervalSince1970 - 1_577_836_800.123) < 0.01)
        #expect(s.blocks.map(\.state) == [.working, .done, .unknown])
    }

    @Test("認得的狀態各自對到一格；blocked 帶 kind")
    func knownStates() throws {
        #expect(try state(#"[{"state":"working"}]"#) == .working)
        #expect(try state(#"[{"state":"done"}]"#) == .done)
        #expect(try state(#"[{"state":"idle"}]"#) == .idle)
        #expect(try state(#"[{"state":"error"}]"#) == .error)
        #expect(try state(#"[{"state":"blocked","kind":"permission"}]"#) == .blocked(.permission))
        #expect(try state(#"[{"state":"blocked","kind":"question"}]"#) == .blocked(.question))
        #expect(try state(#"[{"state":"blocked"}]"#) == .blocked(.unknown))
        #expect(try state(#"[{"state":"blocked","kind":"auth"}]"#) == .blocked(.unknown))
    }

    @Test("不認得的 state 是 unknown，不照 Rex 文件當 idle")
    func unrecognisedStateIsUnknown() throws {
        #expect(try state(#"[{"state":"sleeping"}]"#) == .unknown)
        #expect(try state(#"[{"state":7}]"#) == .unknown)
        #expect(try state(#"[{"updated_at":"2020-01-01T00:00:00Z"}]"#) == .unknown)
    }

    @Test("彙總：child 的 blocked 蓋過 root")
    func childBlockedWins() throws {
        #expect(try state(#"[{"state":"idle"},{"id":"a","state":"blocked","kind":"permission"}]"#)
                == .blocked(.permission))
        #expect(try state(#"[{"state":"working"},{"id":"a","state":"working"},{"id":"b","state":"blocked","kind":"question"}]"#)
                == .blocked(.question))
    }

    @Test("彙總：沒有人 blocked → root 的狀態，child 的其他狀態不往上蓋")
    func rootOtherwise() throws {
        #expect(try state(#"[{"state":"done"},{"id":"a","state":"working"}]"#) == .done)
        #expect(try state(#"[{"state":"idle"},{"id":"a","state":"error"}]"#) == .idle)
        #expect(try state(#"[{"id":"a","state":"working"},{"state":"done"}]"#) == .done)
    }

    @Test("彙總：root 與 child 都 blocked → 取 root 那一筆的 kind")
    func rootBlockedKindFirst() throws {
        #expect(try state(#"[{"id":"a","state":"blocked","kind":"permission"},{"state":"blocked","kind":"question"}]"#)
                == .blocked(.question))
    }

    @Test("彙總：沒有 root → unknown（child 有人 blocked 仍然是 blocked）")
    func noRoot() throws {
        #expect(try state("[]") == .unknown)
        #expect(try state("{}") == .unknown)
        #expect(try state(#"[{"id":"a","state":"working"}]"#) == .unknown)
        #expect(try state(#"[{"id":"a","state":"blocked"}]"#) == .blocked(.unknown))
    }

    @Test("缺鍵與多餘的鍵：容忍；缺的就是不知道")
    func missingKeys() throws {
        let s = try #require(scan("""
        {"blocks":[{"session_id":"session:s","block_id":"block:b","extra":1}],"novel":true}
        """))
        #expect(s.hostId == nil)
        #expect(s.sessions == nil)
        #expect(s.failedCalls == nil)
        let b = try #require(s.blocks.first)
        #expect(b.windowId == nil)
        #expect(b.hostId == nil)
        #expect(b.records.isEmpty)
        #expect(b.root == nil)
        let r = try block(records: #"[{"state":"working","owner":{}}]"#)
        #expect(r.root?.ownerPid == nil)
        #expect(r.root?.updatedAt == nil)
        #expect(r.root?.app == nil)
    }

    @Test("pid 只收正的整數")
    func ownerPidRange() throws {
        #expect(try block(records: #"[{"state":"idle","owner":{"pid":0}}]"#).root?.ownerPid == nil)
        #expect(try block(records: #"[{"state":"idle","owner":{"pid":-3}}]"#).root?.ownerPid == nil)
        #expect(try block(records: #"[{"state":"idle","owner":{"pid":4294987297}}]"#).root?.ownerPid == nil)
        #expect(try block(records: #"[{"state":"idle","owner":{"pid":"90001"}}]"#).root?.ownerPid == nil)
    }

    @Test("少了 session_id 或 block_id 的 block 丟掉並計數，其他照讀")
    func malformedBlocksAreSkipped() throws {
        let s = try #require(scan("""
        {"host_id":"h","blocks":[{"block_id":"block:x"},{"session_id":"session:s"},3,
         {"session_id":"session:s","block_id":"block:ok"}]}
        """))
        #expect(s.blocks.map(\.blockId) == ["block:ok"])
        #expect(s.skippedBlocks == 3)
    }

    @Test("整份讀不懂 → nil，不是「0 個 block」")
    func unreadable() {
        #expect(scan("") == nil)
        #expect(scan("not json") == nil)
        #expect(scan("[]") == nil)
        #expect(scan("{}") == nil)
        #expect(scan(#"{"blocks":"x"}"#) == nil)
        #expect(scan(#"{"blocks":{"a":1}}"#) == nil)
        #expect(scan(#"{"blocks":[{"session_id""#) == nil)
    }

    @Test("真的沒有任何 pane：空陣列或 Lua 的空表（物件）都是 0 個")
    func emptyIsZero() {
        #expect(scan(#"{"blocks":[]}"#)?.blocks.isEmpty == true)
        #expect(scan(#"{"blocks":{}}"#)?.blocks.isEmpty == true)
    }
}
