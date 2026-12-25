import Foundation
import Testing
@testable import QuotaMonsterCore

@Suite("RexSchedule —— 什麼時候掃 Rex")
struct RexScheduleTests {

    private let exe = URL(fileURLWithPath: "/tmp/rex")
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    @Test("上一拍還沒回來就跳過這一拍")
    func skipsWhileInFlight() {
        var s = RexSchedule()
        #expect(s.next(now: t0) { exe } == .scan(exe))
        #expect(s.next(now: t0 + 3) { exe } == .busy)
        #expect(s.next(now: t0 + 6) { exe } == .busy)
        s.finished()
        #expect(s.next(now: t0 + 9) { exe } == .scan(exe))
    }

    @Test("找不到執行檔就停用，滿 60 秒才再找一次；找到了馬上掃")
    func searchesAgainAfterInterval() {
        var s = RexSchedule()
        var lookups = 0
        var installed = false
        let find: () -> URL? = { lookups += 1; return installed ? exe : nil }
        #expect(s.next(now: t0, find: find) == .disabled)
        installed = true
        #expect(s.next(now: t0 + 3, find: find) == .disabled)
        #expect(s.next(now: t0 + RexSchedule.searchInterval - 1, find: find) == .disabled)
        #expect(lookups == 1)
        #expect(s.next(now: t0 + RexSchedule.searchInterval, find: find) == .scan(exe))
        #expect(lookups == 2)
    }

    @Test("兩個間隔：3 秒一拍、60 秒再找")
    func intervals() {
        #expect(RexSchedule.interval == 3)
        #expect(RexSchedule.searchInterval == 60)
    }
}
