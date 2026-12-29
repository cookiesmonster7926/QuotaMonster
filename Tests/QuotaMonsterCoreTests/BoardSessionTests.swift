import Testing
import Foundation
@testable import QuotaMonsterCore

@Suite("BoardSession 解析")
struct BoardSessionTests {

    typealias F = BoardFixture

    func parse(_ tickets: [Any], overrides: [String: Any] = [:]) -> BoardSession? {
        BoardSession.parse(F.file(tickets: tickets, overrides: overrides), fileSessionId: F.id)
    }

    @Test("完整的檔：每個欄位都讀得出來")
    func wellFormed() throws {
        let s = try #require(parse([F.ticket("t1", ["endTime": F.nowMs - 1000, "wroteFiles": true])]))
        #expect(s.sessionId == F.id)
        #expect(s.atMs == F.nowMs)
        #expect(s.project == "alpha")
        #expect(s.branch == "feat/demo")
        #expect(s.callLimit == 60)
        #expect(s.tokenLimit == 200_000)
        let t = try #require(s.tickets.first)
        #expect(t == BoardTicket(id: "t1", description: "工單 t1", isUnnamed: false,
                                 type: "general-purpose", model: "sonnet", status: .completed,
                                 calls: 10, tokens: 1000, wroteFiles: true,
                                 startMs: F.nowMs - 60_000, endMs: F.nowMs - 1000))
    }

    @Test("null、缺、型別不對、負數的數值都是「不知道」")
    func unknownValues() throws {
        let s = try #require(parse([
            F.ticket("t1", ["calls": NSNull(), "tokens": NSNull(), "model": NSNull()]),
            F.ticket("t2", ["calls": "5", "tokens": -1, "model": ""]),
            F.ticket("t3", ["calls": true, "tokens": 2e12]),
        ]))
        #expect(s.tickets.count == 3)
        for t in s.tickets {
            #expect(t.calls == nil)
            #expect(t.tokens == nil)
            #expect(t.endMs == nil)
        }
        #expect(s.tickets[0].model == nil)
        #expect(s.tickets[1].model == nil)
    }

    @Test("結束時間早於開始 → 不知道，工單照留；等於開始算數")
    func endTime() throws {
        let start = F.nowMs - 60_000
        let s = try #require(parse([
            F.ticket("t1", ["endTime": start - 1]),
            F.ticket("t2", ["endTime": start]),
            F.ticket("t3", ["endTime": "x"]),
        ]))
        #expect(s.tickets.map(\.endMs) == [nil, start, nil])
    }

    @Test("v 不是數字 1 → 整份不收", arguments: ["2", "true", "\"1\"", "null"])
    func wrongVersion(_ v: String) {
        let text = #"{"v":\#(v),"sessionId":"\#(F.id)","at":1,"tickets":[]}"#
        #expect(BoardSession.parse(Data(text.utf8), fileSessionId: F.id) == nil)
    }

    @Test("整份不可用的情況")
    func unusableFiles() {
        #expect(BoardSession.parse(Data("not json".utf8), fileSessionId: F.id) == nil)
        #expect(BoardSession.parse(Data("[]".utf8), fileSessionId: F.id) == nil)
        #expect(BoardSession.parse(Data(), fileSessionId: F.id) == nil)
        #expect(BoardSession.parse(F.file(F.other, tickets: []), fileSessionId: F.id) == nil)
        #expect(BoardSession.parse(F.file("../evil", tickets: []), fileSessionId: "../evil") == nil)
        #expect(parse([], overrides: ["at": 0]) == nil)
        #expect(parse([], overrides: ["at": "1"]) == nil)
        #expect(parse([], overrides: ["tickets": "none"]) == nil)
    }

    @Test("壞的那一張丟掉，不影響整份；id 重複留第一張")
    func badTicketsDropped() throws {
        let s = try #require(parse([
            F.ticket("ok1"),
            F.ticket("bad1", ["status": "exploded"]),
            F.ticket("bad2", ["wroteFiles": 1]),
            F.ticket("bad3", ["startTime": "soon"]),
            F.ticket("bad4", without: ["description"]),
            F.ticket("bad5", ["id": "\u{1}"]),
            "not an object",
            F.ticket("ok1", ["description": "第二張同 id"]),
            F.ticket("ok2"),
        ]))
        #expect(s.tickets.map(\.id) == ["ok1", "ok2"])
        #expect(s.tickets[0].description == "工單 ok1")
    }

    @Test("控制字元去掉、描述壓成一行、長度有上限")
    func sanitised() throws {
        let long = String(repeating: "字", count: 900)
        let s = try #require(BoardSession.parse(F.file(tickets: [
            F.ticket("a\u{7}b", ["description": "  一\n\n二\u{200B}三\u{1B}[31m  ",
                                 "type": long, "model": "m\u{9B}x"]),
            F.ticket("t2", ["description": long]),
        ], overrides: ["origin": ["project": "al\u{1B}pha", "branch": "   "]]),
        fileSessionId: F.id))
        #expect(s.tickets[0].id == "ab")
        #expect(s.tickets[0].description == "一 二三 [31m")
        #expect(s.tickets[0].type.count == 200)
        #expect(s.tickets[0].model == "mx")
        #expect(s.tickets[1].description.count == 500)
        #expect(s.project == "alpha")
        #expect(s.branch == nil)
    }

    @Test("超過 200 張只留開始時間最新的，順序不變")
    func capped() throws {
        let tickets = (0..<205).map { F.ticket("t\($0)", ["startTime": Double($0)]) }
        let s = try #require(parse(tickets))
        #expect(s.tickets.count == 200)
        #expect(s.tickets.first?.id == "t5")
        #expect(s.tickets.last?.id == "t204")
    }

    @Test("上限不合法退回預設；合法的照那份檔自己的")
    func limits() throws {
        let bad = try #require(parse([], overrides: ["limits": ["calls": 0.5, "tokens": 3]]))
        #expect(bad.callLimit == 60)
        #expect(bad.tokenLimit == 200_000)
        let missing = try #require(parse([], overrides: ["limits": NSNull()]))
        #expect(missing.callLimit == 60)
        let own = try #require(parse([], overrides: ["limits": ["calls": "12.9", "tokens": 50]]))
        #expect(own.callLimit == 12)
        #expect(own.tokenLimit == 50)
    }

    @Test("讀目錄：只看檔名像 session id 的一般檔，壞的跳過")
    func readDirectory() throws {
        let dir = try F.temporaryHome()
        try F.write(F.file(tickets: [F.ticket("t1")]), "\(F.id).json", in: dir)
        try F.write(Data("{".utf8), "\(F.other).json", in: dir)
        try F.write(F.file("tmp1", tickets: []), "tmp1.json.tmp", in: dir)
        try F.write(F.file("a.b", tickets: []), "a.b.json", in: dir)
        let got = try #require(BoardShareReader().read(directory: dir))
        #expect(got.map(\.sessionId) == [F.id])
    }

    @Test("目錄讀不到回 nil，空目錄回空陣列")
    func unreadableVersusEmpty() throws {
        let dir = try F.temporaryHome()
        #expect(BoardShareReader().read(directory: dir) == [])
        #expect(BoardShareReader().read(directory: dir.appendingPathComponent("none")) == nil)
    }
}
