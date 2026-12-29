import Foundation
import Testing
import QuotaMonsterCore

@Suite("UsageReportTracker —— 什麼時候問哪一個帳號")
struct UsageReportTrackerTests {

    private func at(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: 1_000_000 + seconds) }
    private let good = UsageReport(rows: [UsageReportRow(kind: .sevenDay, percent: 9,
                                                        resetsAt: nil, isActive: false)])

    @Test("同時最多一個；照清單順序輪到每一個帳號")
    func oneAtATime() {
        var t = UsageReportTracker()
        #expect(t.next(accounts: ["a", "b"], now: at(0)) == "a")
        #expect(t.next(accounts: ["a", "b"], now: at(1)) == nil)
        t.finished("a", .success(good), now: at(5))
        #expect(t.next(accounts: ["a", "b"], now: at(6)) == "b")
    }

    @Test("成功後 5 分鐘再問，早一秒不問")
    func successInterval() {
        var t = UsageReportTracker()
        _ = t.next(accounts: ["a"], now: at(0))
        t.finished("a", .success(good), now: at(10))
        #expect(t.next(accounts: ["a"], now: at(309)) == nil)
        #expect(t.next(accounts: ["a"], now: at(310)) == "a")
    }

    @Test("失敗退避 1、5、10、20、30、30 分鐘；成功之後歸零")
    func backoff() {
        var t = UsageReportTracker()
        var now: TimeInterval = 0
        #expect(t.next(accounts: ["a"], now: at(now)) == "a")
        for minutes in [1.0, 5, 10, 20, 30, 30] {
            t.finished("a", .failure(.timedOut), now: at(now))
            now += minutes * 60
            #expect(t.next(accounts: ["a"], now: at(now - 1)) == nil)
            #expect(t.next(accounts: ["a"], now: at(now)) == "a")
        }
        t.finished("a", .success(good), now: at(now))
        #expect(t.next(accounts: ["a"], now: at(now + 299)) == nil)
        now += 300
        #expect(t.next(accounts: ["a"], now: at(now)) == "a")
        t.finished("a", .failure(.timedOut), now: at(now))
        #expect(t.next(accounts: ["a"], now: at(now + 59)) == nil)
        #expect(t.next(accounts: ["a"], now: at(now + 60)) == "a")
    }

    @Test("連續失敗上千次也不超過 30 分鐘")
    func backoffStaysCapped() {
        var t = UsageReportTracker()
        var now: TimeInterval = 0
        for _ in 0..<2000 {
            #expect(t.next(accounts: ["a"], now: at(now)) == "a")
            t.finished("a", .failure(.timedOut), now: at(now))
            now += 1800
        }
    }

    @Test("失敗保留上一次的數字與時間，只多一個失敗原因；時間取送出那一刻")
    func failureKeepsOldNumbers() {
        var t = UsageReportTracker()
        _ = t.next(accounts: ["a"], now: at(0))
        t.finished("a", .success(good), now: at(5))
        #expect(t.state("a")?.readAt == at(0))
        _ = t.next(accounts: ["a"], now: at(400))
        t.finished("a", .failure(.noLimits), now: at(401))
        #expect(t.state("a")?.report == good)
        #expect(t.state("a")?.readAt == at(0))
        #expect(t.state("a")?.failure == .noLimits)
        _ = t.next(accounts: ["a"], now: at(2000))
        t.finished("a", .success(UsageReport(rows: [])), now: at(2001))
        #expect(t.state("a")?.report == UsageReport(rows: []))
        #expect(t.state("a")?.readAt == at(2000))
        #expect(t.state("a")?.failure == nil)
    }

    @Test("從沒成功過：沒有數字、沒有時間")
    func neverSucceeded() {
        var t = UsageReportTracker()
        _ = t.next(accounts: ["a"], now: at(0))
        t.finished("a", .failure(.notInstalled), now: at(0))
        #expect(t.state("a")?.report == nil)
        #expect(t.state("a")?.readAt == nil)
    }

    @Test("每個帳號獨立：一個失敗不拖到另一個，也不跨帳號放數字")
    func independent() {
        var t = UsageReportTracker()
        _ = t.next(accounts: ["a", "b"], now: at(0))
        t.finished("a", .failure(.timedOut), now: at(0))
        _ = t.next(accounts: ["a", "b"], now: at(1))
        t.finished("b", .success(good), now: at(1))
        #expect(t.state("a")?.report == nil)
        // 失敗的那個自己提早重試，成功的那個照原本的時間。
        #expect(t.next(accounts: ["a", "b"], now: at(60)) == "a")
        t.finished("a", .failure(.timedOut), now: at(60))
        #expect(t.next(accounts: ["a", "b"], now: at(300)) == nil)
        #expect(t.next(accounts: ["a", "b"], now: at(301)) == "b")
    }

    @Test("都到期時先問等最久的")
    func longestOverdueFirst() {
        var t = UsageReportTracker()
        _ = t.next(accounts: ["a", "b"], now: at(0))
        t.finished("a", .success(good), now: at(100))
        _ = t.next(accounts: ["a", "b"], now: at(101))
        t.finished("b", .success(good), now: at(102))
        _ = t.next(accounts: ["a", "b"], now: at(1000))
        t.finished("a", .success(good), now: at(1000))
        #expect(t.next(accounts: ["a", "b"], now: at(5000)) == "b")
    }

    @Test("帳號不見了：狀態丟掉；它在途的結果不寫回去，也不卡住別人")
    func removedAccount() {
        var t = UsageReportTracker()
        _ = t.next(accounts: ["a"], now: at(0))
        #expect(t.next(accounts: ["b"], now: at(1)) == nil)     // a 還在跑
        #expect(t.state("a") == nil)
        t.finished("a", .success(good), now: at(2))
        #expect(t.state("a") == nil)
        #expect(t.next(accounts: ["b"], now: at(3)) == "b")
    }

    @Test("不是在途那一個的 finished 不理")
    func strayFinish() {
        var t = UsageReportTracker()
        _ = t.next(accounts: ["a", "b"], now: at(0))
        t.finished("b", .success(good), now: at(1))
        #expect(t.state("b")?.report == nil)
        #expect(t.next(accounts: ["a", "b"], now: at(2)) == nil)
    }
}
