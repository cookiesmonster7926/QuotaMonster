import Testing
import Foundation
@testable import QuotaMonsterCore

@Suite("BoardSummary")
struct BoardSummaryTests {

    typealias F = BoardFixture

    let session = F.session(tickets: [
        F.ticket("done", ["calls": 60]),
        F.ticket("over", ["calls": 61]),
        F.ticket("run1", ["status": "running", "calls": NSNull()]),
        F.ticket("run2", ["status": "running", "calls": 99]),
        F.ticket("fail", ["status": "failed"]),
        F.ticket("lost", ["status": "unknown"]),
    ])

    @Test("新鮮的檔：完成、總數、進行中、超標")
    func fresh() {
        let s = BoardSummary(session, now: F.now)
        #expect(s.completed == 2)
        #expect(s.total == 6)
        #expect(s.running == 2)
        // 剛好 60 不算；不知道的不算
        #expect(s.overLimit == 2)
        #expect(s.freshness == .fresh)
    }

    @Test("超標看那份檔自己的上限")
    func ownLimit() {
        var s = session
        s.callLimit = 5
        #expect(BoardSummary(s, now: F.now).overLimit == 5)
    }

    @Test("剛好 2 分鐘還算新，超過就過期、進行中不知道")
    func stale() {
        let edge = BoardSummary(session, now: F.now.addingTimeInterval(120))
        #expect(edge.freshness == .fresh)
        #expect(edge.running == 2)
        let late = BoardSummary(session, now: F.now.addingTimeInterval(121))
        #expect(late.freshness == .stale)
        #expect(late.running == nil)
        #expect(late.completed == 2)
        #expect(late.total == 6)
    }

    @Test("超過 24 小時是 expired；未來超過 2 分鐘的時間不可信")
    func expiredAndSkewed() {
        #expect(BoardSummary(session, now: F.now.addingTimeInterval(86_400)).freshness == .stale)
        let old = BoardSummary(session, now: F.now.addingTimeInterval(86_401))
        #expect(old.freshness == .expired)
        #expect(old.running == nil)
        let ahead = BoardSummary(session, now: F.now.addingTimeInterval(-121))
        #expect(ahead.freshness == .stale)
        #expect(ahead.running == nil)
    }
}
