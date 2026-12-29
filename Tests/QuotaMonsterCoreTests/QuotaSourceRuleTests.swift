import Testing
import Foundation
@testable import QuotaMonsterCore

/// 「年紀有沒有根據」、第一份報表要等多久、預設帳號不在時的歷史帳號。
@Suite("額度來源的規則")
struct QuotaSourceRuleTests {

    private let now = Date(timeIntervalSince1970: 1_000_000_000)
    private var reset: Date { now.addingTimeInterval(3600) }

    private let a = ClaudeAccount(configDir: nil, accountUUID: "uuid-a", planName: "Plan A")
    private let b = ClaudeAccount(configDir: URL(fileURLWithPath: "/tmp/qm-home/.claude-acct-b"),
                                  accountUUID: "uuid-b", planName: "Plan B")

    private func payload(_ id: String, anchorAge: TimeInterval?, five: Int) -> StatusLinePayload {
        StatusLinePayload(sessionId: id, capturedAt: now.addingTimeInterval(-10),
                          numbersAnchoredAt: anchorAge.map { now.addingTimeInterval(-$0) },
                          fiveHourDropped: false,
                          fiveHour: UsageWindow(percent: five, resetsAt: reset), sevenDay: nil)
    }

    private func reports(_ account: ClaudeAccount, five: Int, age: TimeInterval) -> UsageReportTracker {
        var tracker = UsageReportTracker()
        let asked = now.addingTimeInterval(-age)
        _ = tracker.next(accounts: [account.id], now: asked)
        tracker.finished(account.id, .success(UsageReport(rows: [
            UsageReportRow(kind: .fiveHour, percent: five, resetsAt: reset, isActive: false),
        ])), now: asked)
        return tracker
    }

    @Test("選中的讀數帶著「年紀有沒有根據」：錨點、見證、~/.claude.json 有，只有檔案時間沒有")
    func groundedFlag() throws {
        func pick(_ p: StatusLinePayload, witnessed: [String: Date] = [:]) throws -> Bool {
            try #require(UsageSourceSelector.pick(claudeJSON: nil, statusLine: [p],
                                                  witnessed: witnessed, now: now)).grounded
        }
        #expect(try pick(payload("s", anchorAge: 100, five: 1)))
        #expect(try pick(payload("s", anchorAge: nil, five: 1),
                         witnessed: ["s": now.addingTimeInterval(-20)]))
        #expect(try !pick(payload("s", anchorAge: nil, five: 1)))
        let cached = UsageSnapshot(fiveHour: UsageWindow(percent: 5, resetsAt: reset), sevenDay: nil,
                                   perModel: [:], freshness: .live, fetchedAt: now,
                                   hasNoFiveHourWindow: false)
        #expect(try #require(UsageSourceSelector.pick(claudeJSON: cached, statusLine: [],
                                                      witnessed: [:], now: now)).grounded)
    }

    @Test("沒有根據的狀態列：贏不過沒過期的報表；報表過期就照舊")
    func ungroundedOnlyLosesToLiveReport() {
        func five(reportAge: TimeInterval) -> Int? {
            AccountBoard(accounts: [a], sessionDirs: [:],
                         statusLine: [payload("s", anchorAge: nil, five: 40)], witnessed: [:],
                         claudeJSON: nil, reports: reports(a, five: 70, age: reportAge),
                         nicknames: [:], now: now).accounts[0].snapshot?.fiveHour?.percent
        }
        #expect(five(reportAge: 600) == 70)
        #expect(five(reportAge: 7200) == 40)
    }

    @Test("看過第二個帳號之後，剩一個也不再全部歸它")
    func soleAccountAfterSeeingTwo() {
        let cached = UsageSnapshot(fiveHour: UsageWindow(percent: 55, resetsAt: reset), sevenDay: nil,
                                   perModel: [:], freshness: .live, fetchedAt: now,
                                   hasNoFiveHourWindow: false)
        func five(_ had: Bool, statusLine: [StatusLinePayload], claudeJSON: UsageSnapshot?) -> Int? {
            AccountBoard(accounts: [b], sessionDirs: [:], statusLine: statusLine, witnessed: [:],
                         claudeJSON: claudeJSON, reports: UsageReportTracker(), nicknames: [:],
                         hadMultipleAccounts: had, now: now).accounts[0].snapshot?.fiveHour?.percent
        }
        let orphan = [payload("ended", anchorAge: 10, five: 90)]
        #expect(five(false, statusLine: orphan, claudeJSON: nil) == 90)
        #expect(five(true, statusLine: orphan, claudeJSON: nil) == nil)
        #expect(five(false, statusLine: [], claudeJSON: cached) == 55)
        #expect(five(true, statusLine: [], claudeJSON: cached) == nil)
    }

    @Test("快取是不是詢問自己造成的：詢問期間到問完後幾秒內是，更晚的不是")
    func ownWriteBack() {
        func at(_ s: TimeInterval) -> Date { now.addingTimeInterval(s) }
        var tracker = UsageReportTracker()
        #expect(tracker.state(a.id)?.wroteCache(at: now) != true)
        _ = tracker.next(accounts: [a.id], now: now)
        #expect(tracker.state(a.id)?.wroteCache(at: at(1)) == true)     // 還在問
        #expect(tracker.state(a.id)?.wroteCache(at: at(-1)) == false)
        tracker.finished(a.id, .success(UsageReport(rows: [])), now: at(5))
        #expect(tracker.state(a.id)?.wroteCache(at: at(1)) == true)
        #expect(tracker.state(a.id)?.wroteCache(at: at(9)) == true)
        #expect(tracker.state(a.id)?.wroteCache(at: at(-60)) == true)   // 比報表舊，本來就輸
        #expect(tracker.state(a.id)?.wroteCache(at: at(60)) == false)
        // 下一次詢問失敗：不可以把中間那筆算成自己的。
        _ = tracker.next(accounts: [a.id], now: at(305))
        tracker.finished(a.id, .failure(.timedOut), now: at(335))
        #expect(tracker.state(a.id)?.wroteCache(at: at(200)) == false)
    }

    @Test("第一份報表：拿到或沒裝 claude 就不等；失敗一次等重試、兩次不等；最多 180 秒；沒在問就不等")
    func firstReportWait() {
        func waits(_ state: UsageReportTracker.State?, since: Date?, after seconds: TimeInterval) -> Bool {
            AccountUsage.awaitsFirstReport(state, since: since, now: now.addingTimeInterval(seconds))
        }
        var tracker = UsageReportTracker()
        _ = tracker.next(accounts: [a.id], now: now)
        #expect(waits(nil, since: now, after: 0))
        #expect(waits(tracker.state(a.id), since: now, after: 179))
        #expect(!waits(tracker.state(a.id), since: now, after: 180))
        #expect(!waits(nil, since: nil, after: 0))
        var failed = tracker
        failed.finished(a.id, .failure(.timedOut), now: now)
        #expect(waits(failed.state(a.id), since: now, after: 95))      // 60 秒後會重試
        _ = failed.next(accounts: [a.id], now: now.addingTimeInterval(60))
        #expect(waits(failed.state(a.id), since: now, after: 95))      // 重試還在跑
        failed.finished(a.id, .failure(.timedOut), now: now.addingTimeInterval(90))
        #expect(!waits(failed.state(a.id), since: now, after: 95))
        var missing = tracker
        missing.finished(a.id, .failure(.notInstalled), now: now)
        #expect(!waits(missing.state(a.id), since: now, after: 1))
        tracker.finished(a.id, .success(UsageReport(rows: [])), now: now)
        #expect(!waits(tracker.state(a.id), since: now, after: 1))
    }
}
