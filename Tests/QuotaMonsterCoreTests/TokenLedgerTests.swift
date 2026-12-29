import Testing
import Foundation
@testable import QuotaMonsterCore

/// 全域去重的帳本。所有資料都是編的。
@Suite("TokenLedger")
struct TokenLedgerTests {

    static func record(_ message: String = "msg_a", _ request: String = "req_a",
                       at millis: Int64 = 1_000, cwd: String? = "/tmp/demo/alpha",
                       model: String? = "claude-opus-demo", subagent: Bool = false,
                       input: Int = 1, cacheCreation: Int = 1, cacheRead: Int = 1, output: Int = 1,
                       account: String? = nil) -> TokenRecord {
        TokenRecord(messageID: message, requestID: request, timestampMillis: millis, cwd: cwd,
                    model: model, isSubagent: subagent,
                    counts: TokenCounts(input: input, cacheCreation: cacheCreation,
                                        cacheRead: cacheRead, output: output),
                    account: account)
    }

    static func ledger(_ records: [TokenRecord]) -> TokenLedger {
        var l = TokenLedger()
        for r in records { l.add(r) }
        return l
    }

    static func sorted(_ l: TokenLedger) -> [TokenRecord] {
        l.records().sorted { ($0.messageID, $0.requestID) < ($1.messageID, $1.requestID) }
    }

    @Test("record(at:) 與 records() 同順序、同內容；position(of:) 指到合併後的同一筆")
    func oneRecordAtATime() {
        let l = Self.ledger([
            Self.record("msg_b", "req_b", output: 2),
            Self.record("msg_a", "req_a", cwd: nil, model: nil, subagent: true),
            Self.record("msg_b", "req_b", output: 9),
            Self.record("msg_c", "req_c", account: "acct-demo"),
        ])
        #expect((0..<l.count).map(l.record(at:)) == l.records())
        for (i, record) in l.records().enumerated() {
            let key = TokenLedger.Key(messageID: record.messageID, requestID: record.requestID)
            #expect(l.position(of: key) == i)
        }
        #expect(l.record(at: 0).counts.output == 9)
        #expect(l.position(of: .init(messageID: "msg_a", requestID: "req_b")) == nil)
    }

    @Test("幾萬筆（索引與鍵的儲存長大好幾次）：每一筆都找得回來，重複的照樣併")
    func manyKeys() {
        let n = 20_000
        var l = Self.ledger((0..<n).map { Self.record("msg_\($0)", "req_\($0 % 7)", at: Int64($0)) })
        #expect(l.count == n)
        for i in 0..<n { l.add(Self.record("msg_\(i)", "req_\(i % 7)", at: Int64(i), output: i)) }
        #expect(l.count == n)
        let wrong = (0..<n).filter { i in
            let record = l.record(at: i)
            return record.messageID != "msg_\(i)" || record.requestID != "req_\(i % 7)"
                || record.counts.output != max(i, 1)
                || l.position(of: .init(messageID: "msg_\(i)", requestID: "req_\(i % 7)")) != i
        }
        #expect(wrong == [])
        #expect(l.position(of: .init(messageID: "msg_\(n)", requestID: "req_0")) == nil)
    }

    @Test("複製出來的帳本再加東西，原本那一本不變")
    func copiesAreIndependent() {
        let original = Self.ledger([Self.record("msg_a", "req_a"), Self.record("msg_b", "req_b")])
        let before = original.records()
        var grown = original
        grown.add(Self.record("msg_a", "req_a", output: 50))
        var appended = original
        appended.add(Self.record("msg_c", "req_c"))
        #expect(original.records() == before)
        #expect(original.position(of: .init(messageID: "msg_c", requestID: "req_c")) == nil)
        #expect(grown.records().map(\.counts.output) == [50, 1])
        #expect(appended.records().map(\.messageID) == ["msg_a", "msg_b", "msg_c"])
    }

    /// 內容幾乎一樣的兩萬個鍵：索引裡一定有撞在一起的，長度與兩段內容都要比到。
    @Test("只差長度、或只差 request 的鍵不會併在一起")
    func nearlyIdenticalKeys() {
        func a(_ n: Int) -> String { String(repeating: "a", count: n) }
        var records: [TokenRecord] = []
        for message in 1...100 { for request in 1...100 { records.append(Self.record(a(message), a(request))) } }
        for i in 0..<10_000 { records.append(Self.record("msg", "req_\(10_000 + i)")) }
        let l = Self.ledger(records)
        #expect(l.count == 20_000)
    }

    @Test("非 ASCII 與空字串的鍵存得回來；長度切在不同地方就是不同的鍵")
    func oddKeys() {
        let l = Self.ledger([Self.record("訊息甲", ""), Self.record("", "訊息甲"),
                             Self.record("訊息", "甲"), Self.record("訊息甲", "")])
        #expect(l.count == 3)
        #expect(l.records().map(\.messageID) == ["訊息甲", "", "訊息"])
        #expect(l.records().map(\.requestID) == ["", "訊息甲", "甲"])
    }

    @Test("同鍵再出現：四個數字各自取最大")
    func takesTheMaximumOfEachNumber() {
        let a = Self.record(input: 9, cacheCreation: 1, cacheRead: 7, output: 2)
        let b = Self.record(input: 3, cacheCreation: 8, cacheRead: 4, output: 6)
        for order in [[a, b], [b, a]] {
            let l = Self.ledger(order)
            #expect(l.count == 1)
            #expect(l.records()[0].counts == TokenCounts(input: 9, cacheCreation: 8, cacheRead: 7, output: 6))
        }
    }

    @Test("鍵是兩個欄位：任一個不同就是另一筆")
    func theKeyIsBothFields() {
        let l = Self.ledger([Self.record("msg_a", "req_a"), Self.record("msg_a", "req_b"),
                             Self.record("msg_b", "req_a")])
        #expect(l.count == 3)
    }

    @Test("兩段字串接起來相同的兩個鍵不會撞在一起")
    func keysDoNotConcatenate() {
        #expect(Self.ledger([Self.record("ab", "c"), Self.record("a", "bc")]).count == 2)
    }

    @Test("歸屬用時間戳最早的那一筆，與順序無關")
    func earliestTimestampOwnsTheAttribution() {
        let early = Self.record(at: 1_000, cwd: "/tmp/demo/zeta", model: "claude-sonnet-demo",
                                subagent: true, output: 1)
        let late = Self.record(at: 2_000, cwd: "/tmp/demo/alpha", model: "claude-opus-demo",
                               subagent: false, output: 5)
        for order in [[early, late], [late, early]] {
            let r = Self.ledger(order).records()[0]
            #expect(r.timestampMillis == 1_000)
            #expect(r.cwd == "/tmp/demo/zeta")
            #expect(r.model == "claude-sonnet-demo")
            #expect(r.isSubagent)
            #expect(r.counts.output == 5)
        }
    }

    @Test("時間戳相同：主線先於 subagent，再比 cwd，再比 model；不知道的排最後", arguments: [
        (TokenLedgerTests.record(cwd: "/tmp/demo/zeta", subagent: false),
         TokenLedgerTests.record(cwd: "/tmp/demo/alpha", subagent: true)),
        (TokenLedgerTests.record(cwd: "/tmp/demo/alpha", model: "claude-z"),
         TokenLedgerTests.record(cwd: "/tmp/demo/zeta", model: "claude-a")),
        (TokenLedgerTests.record(cwd: "/tmp/demo/zeta"), TokenLedgerTests.record(cwd: nil)),
        (TokenLedgerTests.record(model: "claude-a"), TokenLedgerTests.record(model: "claude-z")),
        (TokenLedgerTests.record(model: "claude-z"), TokenLedgerTests.record(model: nil)),
    ])
    func tieBreak(_ winner: TokenRecord, _ loser: TokenRecord) {
        for order in [[winner, loser], [loser, winner]] {
            #expect(Self.ledger(order).records() == [winner])
        }
    }

    @Test("帳號：知道的勝過不知道的；兩個都知道時取字典序小的")
    func accountMerge() {
        let none = Self.record(at: 1_000), x = Self.record(at: 2_000, account: "demo-x")
        let y = Self.record(at: 3_000, account: "demo-y")
        for order in [[none, x], [x, none], [none, y, x], [x, y, none]] {
            #expect(Self.ledger(order).records()[0].account == "demo-x")
        }
        #expect(Self.ledger([none]).records()[0].account == nil)
    }

    @Test("餵一次、餵三次、換順序，結果都一樣；把吐出來的再餵回去也一樣")
    func idempotentAndOrderIndependent() {
        let batch = [
            Self.record("msg_a", "req_a", at: 5, output: 2),
            Self.record("msg_b", "req_b", at: 6, cwd: nil, output: 3),
            Self.record("msg_a", "req_a", at: 4, cwd: "/tmp/demo/beta", subagent: true, output: 9),
            Self.record("msg_c", "req_c", at: 1, input: 4),
            Self.record("msg_b", "req_b", at: 6, output: 1, account: "demo-x"),
        ]
        let once = Self.sorted(Self.ledger(batch))
        #expect(once.count == 3)
        #expect(Self.sorted(Self.ledger(batch + batch + batch)) == once)
        #expect(Self.sorted(Self.ledger(batch.reversed())) == once)
        #expect(Self.sorted(Self.ledger([batch[2], batch[4], batch[0], batch[3], batch[1]])) == once)
        #expect(Self.sorted(Self.ledger(once + batch)) == once)
    }

    @Test("最早的時間由資料決定；空帳本不知道")
    func earliest() {
        #expect(TokenLedger().earliestMillis == nil)
        #expect(Self.ledger([Self.record("msg_a", at: 9), Self.record("msg_b", at: 3),
                             Self.record("msg_c", at: 7)]).earliestMillis == 3)
        #expect(Self.ledger([Self.record(at: 9), Self.record(at: 2)]).earliestMillis == 2)
    }
}
