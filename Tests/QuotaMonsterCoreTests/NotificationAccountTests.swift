import Testing
import Foundation
@testable import QuotaMonsterCore

/// 門檻通知：每個帳號各自一份狀態；同一個窗口裡數字往回掉再上來不重喊。
@Suite("NotificationEngine — 多帳號的額度分級")
struct NotificationAccountTests {

    let t0 = Date(timeIntervalSince1970: 1_789_660_000)
    func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }

    /// `reset5`／`reset7` 是相對 t0 的秒數。
    func usage(_ five: Int?, seven: Int? = nil, reset5: TimeInterval = 3600,
               reset7: TimeInterval = 3 * 86400, freshness: Freshness = .live) -> UsageSnapshot {
        UsageSnapshot(fiveHour: five.map { UsageWindow(percent: $0, resetsAt: at(reset5)) },
                      sevenDay: seven.map { UsageWindow(percent: $0, resetsAt: at(reset7)) },
                      perModel: [:], freshness: freshness, fetchedAt: t0,
                      hasNoFiveHourWindow: false)
    }

    func two(_ a: UsageSnapshot?, _ b: UsageSnapshot?) -> NotificationInput {
        NotificationInput(sessions: [], trees: [:], quotas: [
            QuotaReading(key: "a", accountName: "Max", usage: a),
            QuotaReading(key: "b", accountName: "Pro", usage: b),
        ], presence: .atKeyboard)
    }

    func one(_ u: UsageSnapshot?) -> NotificationInput {
        NotificationInput(sessions: [], trees: [:], usage: u, presence: .atKeyboard)
    }

    /// 觀察一拍、過合併視窗後送出。
    func step(_ e: inout NotificationEngine, _ input: NotificationInput,
              _ t: TimeInterval) -> [QuotaTierAlert] {
        _ = e.update(input, now: at(t))
        return e.flush(now: at(t + 4)).compactMap {
            if case .quotaTier(let q) = $0 { return q }
            return nil
        }
    }

    @Test("兩個帳號各自一份狀態：只有變差的那一個發，而且帶它的名字")
    func statesAreSeparate() {
        var e = NotificationEngine()
        #expect(step(&e, two(usage(20), usage(90)), 0).isEmpty)
        #expect(step(&e, two(usage(20), usage(90)), 100).isEmpty)
        let q = step(&e, two(usage(60), usage(90)), 200)
        #expect(q.map(\.account) == ["Max"])
        #expect(q.map(\.from) == [.comfortable])
        #expect(q.map(\.to) == [.tight])
    }

    @Test("同一拍兩個帳號掉到同一級：兩則都發，去重鍵不同")
    func sameTierTwoAccountsBothFire() {
        var e = NotificationEngine()
        #expect(step(&e, two(usage(20), usage(20)), 0).isEmpty)
        _ = e.update(two(usage(60), usage(60)), now: at(100))
        let events = e.flush(now: at(104))
        #expect(events.map(\.dedupKey) == ["-|quota|Max|tight", "-|quota|Pro|tight"])
    }

    @Test("只有一個帳號：事件不帶名字，去重鍵與原本逐位元組相同")
    func singleAccountIsUnchanged() {
        var e = NotificationEngine()
        _ = e.update(one(usage(20)), now: at(0))
        _ = e.update(one(usage(60)), now: at(30))
        let events = e.flush(now: at(34))
        #expect(events == [.quotaTier(QuotaTierAlert(from: .comfortable, to: .tight, account: nil))])
        #expect(events.first?.dedupKey == "-|quota|tight")
    }

    // ── 使用者調門檻 ───────────────────────────────────────────

    @Test("門檻調高讓目前的數字變成更差的一級：不發，那一級就是新的底")
    func raisingThresholdsDoesNotFire() {
        var e = NotificationEngine()
        #expect(step(&e, two(usage(60), usage(20)), 0).isEmpty)
        e.setQuotaThresholds(QuotaThresholds(critical: 0.45, tight: 0.9))
        #expect(step(&e, two(usage(60), usage(20)), 100).isEmpty)
        // 之後照新門檻：b 掉到新的紅色才發，而且是從它重算後的那一級起。
        let q = step(&e, two(usage(60), usage(70)), 200)
        #expect(q == [QuotaTierAlert(from: .tight, to: .critical, account: "Pro")])
    }

    @Test("門檻調低讓目前的數字變好：之後照新門檻再掉下去要發")
    func loweringThresholdsResetsTheBase() {
        var e = NotificationEngine()
        #expect(step(&e, one(usage(60)), 0).isEmpty)
        e.setQuotaThresholds(QuotaThresholds(critical: 0.05, tight: 0.3))
        #expect(step(&e, one(usage(60)), 100).isEmpty)
        #expect(step(&e, one(usage(85)), 200)
            == [QuotaTierAlert(from: .comfortable, to: .tight, account: nil)])
    }

    @Test("改門檻的當下沒有讀數：用最後看到的數字重算")
    func thresholdsUseTheLastSeenNumber() {
        var e = NotificationEngine()
        #expect(step(&e, one(usage(60)), 0).isEmpty)
        #expect(step(&e, one(nil), 100).isEmpty)
        e.setQuotaThresholds(QuotaThresholds(critical: 0.45, tight: 0.9))
        #expect(step(&e, one(usage(60)), 200).isEmpty)
    }

    @Test("某個帳號這一拍沒有讀數：它的狀態留著，回來時不當成第一次")
    func missingReadingKeepsState() {
        var e = NotificationEngine()
        #expect(step(&e, two(usage(20), usage(20)), 0).isEmpty)
        #expect(step(&e, two(usage(20), nil), 100).isEmpty)
        #expect(step(&e, two(usage(20), usage(90, freshness: .expired)), 200).isEmpty)
        #expect(step(&e, two(usage(20), usage(60)), 300).map(\.account) == ["Pro"])
    }

    @Test("同一個窗口裡往回掉再上來：不重喊（重置時間差不到一分鐘算同一個）")
    func rollbackDoesNotRepeat() {
        var e = NotificationEngine()
        #expect(step(&e, one(usage(20)), 0).isEmpty)
        #expect(step(&e, one(usage(85)), 100).map(\.to) == [.critical])
        #expect(step(&e, one(usage(40, reset5: 3600.6)), 200).isEmpty)
        #expect(step(&e, one(usage(85)), 300).isEmpty)
    }

    @Test("緊的那個窗口暫時缺一拍，再回來：不重喊")
    func missingWindowDoesNotRepeat() {
        var e = NotificationEngine()
        #expect(step(&e, one(usage(20, seven: 10)), 0).isEmpty)
        #expect(step(&e, one(usage(85, seven: 10)), 100).map(\.to) == [.critical])
        #expect(step(&e, one(usage(nil, seven: 10)), 200).isEmpty)
        #expect(step(&e, one(usage(85, seven: 10)), 300).isEmpty)
    }

    @Test("窗口真的重置了（重置時間換了）：重新算，下一次變差照發")
    func newWindowStartsOver() {
        var e = NotificationEngine()
        #expect(step(&e, one(usage(20)), 0).isEmpty)
        #expect(step(&e, one(usage(85)), 100).map(\.to) == [.critical])
        #expect(step(&e, one(usage(10, reset5: 7200)), 200).isEmpty)
        #expect(step(&e, one(usage(85, reset5: 7200)), 300).map(\.to) == [.critical])
    }

    @Test("缺的那個窗口已經過了重置時間：不再拿舊的最高值擋著")
    func expiredMarkIsForgotten() {
        var e = NotificationEngine()
        #expect(step(&e, one(usage(85, seven: 10)), 0).isEmpty)
        #expect(step(&e, one(usage(nil, seven: 10)), 4000).isEmpty)
        #expect(step(&e, one(usage(85, seven: 10, reset5: 9000)), 4100).map(\.to) == [.critical])
    }

    // ── WindowHighWater ───────────────────────────────────────

    @Test("歷史要記的那一份：往回掉的窗口拿掉；沒有任何窗口長高、也沒有新窗口就整筆不要")
    func historyRule() {
        var w = WindowHighWater()
        /// `[5 小時, 7 天]`；整筆不記是 nil。
        func kept(_ u: UsageSnapshot) -> [Int?]? {
            w.advanced(u).map { [$0.fiveHour?.percent, $0.sevenDay?.percent] }
        }
        #expect(kept(usage(40, seven: 20)) == [40, 20])      // 第一次看到
        w.record(usage(40, seven: 20))
        #expect(kept(usage(40, seven: 20)) == nil)           // 兩格都沒長
        #expect(kept(usage(41, seven: 21)) == [41, 21])
        #expect(kept(usage(41, seven: 20)) == [41, 20])      // 一格長、一格持平：持平的照記
        #expect(kept(usage(39, seven: 30)) == [nil, 30])
        #expect(kept(usage(50, seven: 19)) == [50, nil])
        #expect(kept(usage(39, seven: 20)) == nil)           // 一格掉、一格持平
        #expect(kept(usage(39, seven: 19)) == nil)
        // 重置時間差不到一分鐘算同一個窗口。
        #expect(kept(usage(39, reset5: 3659)) == nil)
        #expect(kept(usage(1, reset5: 3661)) == [1, nil])
        #expect(kept(usage(nil, seven: 20)) == nil)

        // 缺了一拍不會忘掉最高值。
        w.record(usage(nil, seven: 25))
        #expect(kept(usage(39)) == nil)

        // 沒有重置時間就分不出是不是同一個窗口，當成新的。
        let undated = UsageSnapshot(fiveHour: UsageWindow(percent: 1, resetsAt: nil), sevenDay: nil,
                                    perModel: [:], freshness: .live, fetchedAt: t0,
                                    hasNoFiveHourWindow: false)
        #expect(kept(undated) == [1, nil])
        // 沒有重置時間的讀數不可以把記著的窗口洗掉。
        w.record(undated)
        #expect(kept(usage(39)) == nil)
    }
}
