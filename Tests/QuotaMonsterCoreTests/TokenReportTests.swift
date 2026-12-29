import Testing
import Foundation
@testable import QuotaMonsterCore

/// 帳本 → 每日彙總。所有資料都是編的。
@Suite("TokenReport")
struct TokenReportTests {

    static func calendar(_ zone: String) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: zone)!
        return c
    }
    static let taipei = calendar("Asia/Taipei")
    static let newYork = calendar("America/New_York")

    static func at(_ iso: String) -> Date { try! ResetTimestamp.parse(.iso8601(iso)) }

    static func record(_ message: String, _ iso: String, cwd: String? = "/tmp/demo/alpha",
                       model: String? = "claude-opus-demo", subagent: Bool = false,
                       input: Int = 0, cacheCreation: Int = 0, cacheRead: Int = 0,
                       output: Int = 0) -> TokenRecord {
        TokenRecord(messageID: message, requestID: "req", timestampMillis:
                        Int64((at(iso).timeIntervalSince1970 * 1000).rounded()),
                    cwd: cwd, model: model, isSubagent: subagent,
                    counts: TokenCounts(input: input, cacheCreation: cacheCreation,
                                        cacheRead: cacheRead, output: output))
    }

    static func report(_ records: [TokenRecord], _ from: String, _ through: String,
                       _ calendar: Calendar) -> TokenReport {
        var l = TokenLedger()
        for r in records { l.add(r) }
        return l.report(from: at(from), through: at(through), calendar: calendar)
    }

    @Test("用本機時區切日與小時")
    func splitsDaysInTheGivenZone() throws {
        // 台北 3/4 23:30 與 3/5 00:30；在 UTC 兩筆都是 3/4。
        let records = [Self.record("a", "2025-03-04T15:30:00.000Z", output: 2),
                       Self.record("b", "2025-03-04T16:30:00.000Z", output: 3)]
        let r = Self.report(records, "2025-03-01T00:00:00Z", "2025-03-10T00:00:00Z", Self.taipei)
        #expect(r.days.count == 2)
        let first = try #require(r.day(containing: Self.at("2025-03-04T04:00:00Z"), calendar: Self.taipei))
        let second = try #require(r.day(containing: Self.at("2025-03-05T04:00:00Z"), calendar: Self.taipei))
        #expect(first.counts.total == 2)
        #expect(second.counts.total == 3)
        #expect(first.hours[23] == 2)
        #expect(first.hours.reduce(0, +) == 2)
        #expect(second.hours[0] == 3)
        #expect(first.dayStart == Self.at("2025-03-03T16:00:00Z"))
    }

    @Test("四種 token、模型家族、subagent、專案各自加總")
    func addsUpEveryBreakdown() throws {
        let records = [
            Self.record("a", "2025-03-04T01:00:00Z", model: "claude-opus-demo", input: 1, cacheCreation: 2,
                        cacheRead: 3, output: 4),
            Self.record("b", "2025-03-04T01:10:00Z", cwd: "/tmp/demo/beta", model: "claude-sonnet-demo",
                        subagent: true, input: 10, cacheCreation: 20, cacheRead: 30, output: 40),
            Self.record("c", "2025-03-04T02:00:00Z", cwd: nil, model: "claude-haiku-demo", output: 100),
            Self.record("d", "2025-03-04T02:00:00Z", model: "claude-fable-demo", output: 1000),
            Self.record("e", "2025-03-04T02:00:00Z", model: "demo-other", subagent: true, output: 10_000),
            Self.record("f", "2025-03-04T02:00:00Z", model: nil, output: 100_000),
        ]
        let r = Self.report(records, "2025-03-04T01:00:00Z", "2025-03-04T01:00:00Z", Self.taipei)
        let day = try #require(r.day(containing: Self.at("2025-03-04T01:00:00Z"), calendar: Self.taipei))
        #expect(day.counts == TokenCounts(input: 11, cacheCreation: 22, cacheRead: 33, output: 111_144))
        #expect(day.subagent == TokenCounts(input: 10, cacheCreation: 20, cacheRead: 30, output: 10_040))
        #expect(day.families[.opus]?.total == 10)
        #expect(day.families[.sonnet]?.total == 100)
        #expect(day.families[.haiku]?.total == 100)
        #expect(day.families[.fable]?.total == 1000)
        #expect(day.families[.other]?.total == 110_000)
        #expect(day.projects["/tmp/demo/alpha"]?.total == 111_010)
        #expect(day.projects["/tmp/demo/beta"]?.total == 100)
        #expect(day.projects[String?.none]?.total == 100)
        #expect(day.projects.count == 3)
        #expect(day.hours[9] == 110)
        #expect(day.hours[10] == 111_100)
    }

    @Test("專案名的對照由外面給；對到同一個名字的併在一起")
    func projectNamesAreMappedByTheCaller() throws {
        var l = TokenLedger()
        l.add(Self.record("a", "2025-03-04T01:00:00Z", cwd: "/tmp/demo/alpha", output: 1))
        l.add(Self.record("b", "2025-03-04T01:00:00Z", cwd: "/tmp/demo/alpha/sub", output: 2))
        l.add(Self.record("c", "2025-03-04T01:00:00Z", cwd: nil, output: 4))
        var asked: [String] = []
        let r = l.report(from: Self.at("2025-03-04T01:00:00Z"), through: Self.at("2025-03-04T01:00:00Z"),
                         calendar: Self.taipei) { cwd in
            asked.append(cwd)
            return "alpha"
        }
        let day = try #require(r.days.values.first)
        #expect(day.projects["alpha"]?.total == 3)
        #expect(day.projects[String?.none]?.total == 4)
        #expect(day.projects.count == 2)
        #expect(asked.sorted() == ["/tmp/demo/alpha", "/tmp/demo/alpha/sub"])
    }

    @Test("沒有紀錄的日子與家族回「沒有」，不回 0")
    func absentMeansAbsent() throws {
        let records = [Self.record("a", "2025-03-04T01:00:00Z", output: 1),
                       Self.record("b", "2025-03-06T01:00:00Z", output: 1)]
        let r = Self.report(records, "2025-03-01T00:00:00Z", "2025-03-09T00:00:00Z", Self.taipei)
        #expect(r.days.count == 2)
        #expect(r.day(containing: Self.at("2025-03-05T01:00:00Z"), calendar: Self.taipei) == nil)
        let day = try #require(r.day(containing: Self.at("2025-03-04T01:00:00Z"), calendar: Self.taipei))
        #expect(day.families[.sonnet] == nil)
    }

    @Test("哪一天起算有紀錄由資料決定，不受查詢區間影響")
    func firstDayComesFromTheData() {
        let records = [Self.record("a", "2025-02-10T17:00:00Z", output: 1),
                       Self.record("b", "2025-03-04T01:00:00Z", output: 1)]
        let r = Self.report(records, "2025-03-01T00:00:00Z", "2025-03-09T00:00:00Z", Self.taipei)
        #expect(r.firstDay == Self.at("2025-02-10T16:00:00Z"))
        #expect(Self.report([], "2025-03-01T00:00:00Z", "2025-03-09T00:00:00Z", Self.taipei).firstDay == nil)
    }

    @Test("區間兩端的那兩天整天都算，外面一毫秒都不算")
    func rangeIsWholeDaysInclusive() {
        let records = [
            Self.record("a", "2025-03-01T15:59:59.999Z", output: 1),    // 台北 3/1
            Self.record("b", "2025-03-01T16:00:00.000Z", output: 2),    // 3/2 00:00
            Self.record("c", "2025-03-03T15:59:59.999Z", output: 4),    // 3/3 23:59
            Self.record("d", "2025-03-03T16:00:00.000Z", output: 8),    // 3/4
        ]
        // 傳進去的是 3/2 中午與 3/3 凌晨。
        let r = Self.report(records, "2025-03-02T04:00:00Z", "2025-03-02T16:30:00Z", Self.taipei)
        #expect(r.days.values.map(\.counts.total).reduce(0, +) == 6)
        #expect(r.days.count == 2)
    }

    @Test("起點比終點晚：空的")
    func reversedRangeIsEmpty() {
        let records = [Self.record("a", "2025-03-04T01:00:00Z", output: 1)]
        let r = Self.report(records, "2025-03-05T01:00:00Z", "2025-03-03T01:00:00Z", Self.taipei)
        #expect(r.days.isEmpty)
        #expect(r.firstDay != nil)
    }

    @Test("日光節約開始那天：跳過的小時是 0，跳過之後的落在對的桶")
    func springForward() throws {
        let records = [
            Self.record("a", "2025-03-09T06:59:00Z", output: 1),   // 01:59 EST
            Self.record("b", "2025-03-09T07:00:00Z", output: 2),   // 03:00 EDT
            Self.record("c", "2025-03-10T03:59:00Z", output: 4),   // 3/9 23:59 EDT
            Self.record("d", "2025-03-10T04:00:00Z", output: 8),   // 3/10 00:00
        ]
        let r = Self.report(records, "2025-03-09T12:00:00Z", "2025-03-09T12:00:00Z", Self.newYork)
        let day = try #require(r.days.values.first)
        #expect(r.days.count == 1)
        #expect(day.hours.count == 24)
        #expect(day.hours[1] == 1)
        #expect(day.hours[2] == 0)
        #expect(day.hours[3] == 2)
        #expect(day.hours[23] == 4)
        #expect(day.counts.total == 7)
    }

    @Test("日光節約結束那天：重複的那個小時併進同一桶，25 小時都在同一天")
    func fallBack() throws {
        let records = [
            Self.record("a", "2025-11-02T05:30:00Z", output: 1),   // 01:30 EDT
            Self.record("b", "2025-11-02T06:30:00Z", output: 2),   // 01:30 EST
            Self.record("c", "2025-11-03T04:59:00Z", output: 4),   // 11/2 23:59 EST
        ]
        let r = Self.report(records, "2025-11-02T12:00:00Z", "2025-11-02T12:00:00Z", Self.newYork)
        let day = try #require(r.days.values.first)
        #expect(r.days.count == 1)
        #expect(day.hours.count == 24)
        #expect(day.hours[1] == 3)
        #expect(day.hours[23] == 4)
    }

    @Test("午夜被日光節約跳掉的時區也切得對")
    func midnightThatDoesNotExist() throws {
        let havana = Self.calendar("America/Havana")
        let records = [Self.record("a", "2025-03-09T04:59:00Z", output: 1),   // 3/8 23:59
                       Self.record("b", "2025-03-09T05:00:00Z", output: 2),   // 3/9 01:00
                       Self.record("c", "2025-03-10T03:59:00Z", output: 4),   // 3/9 23:59
                       Self.record("d", "2025-03-10T04:00:00Z", output: 8)]   // 3/10 00:00
        let r = Self.report(records, "2025-03-09T12:00:00Z", "2025-03-09T12:00:00Z", havana)
        let day = try #require(r.day(containing: Self.at("2025-03-09T12:00:00Z"), calendar: havana))
        #expect(r.days.count == 1)
        #expect(day.counts.total == 6)
        #expect(day.hours[1] == 2)
    }

    @Test("偏移 45 分鐘的時區")
    func quarterHourOffsets() throws {
        let kathmandu = Self.calendar("Asia/Kathmandu")   // +05:45
        let records = [Self.record("a", "2025-03-04T18:14:59Z", output: 1),   // 3/4 23:59
                       Self.record("b", "2025-03-04T18:15:00Z", output: 2)]   // 3/5 00:00
        let r = Self.report(records, "2025-03-04T01:00:00Z", "2025-03-05T01:00:00Z", kathmandu)
        #expect(r.day(containing: Self.at("2025-03-04T01:00:00Z"), calendar: kathmandu)?.hours[23] == 1)
        #expect(r.day(containing: Self.at("2025-03-05T01:00:00Z"), calendar: kathmandu)?.hours[0] == 2)
    }

    @Test("同一批紀錄換順序、重複餵，彙總完全相同")
    func summaryDoesNotDependOnOrder() {
        let batch = [
            Self.record("a", "2025-03-04T15:59:00Z", output: 3),
            Self.record("a", "2025-03-04T16:01:00Z", cwd: "/tmp/demo/beta", subagent: true, output: 9),
            Self.record("b", "2025-03-05T01:00:00Z", input: 5),
        ]
        let once = Self.report(batch, "2025-03-01T00:00:00Z", "2025-03-09T00:00:00Z", Self.taipei)
        #expect(once == Self.report(batch.reversed() + batch + batch, "2025-03-01T00:00:00Z",
                                    "2025-03-09T00:00:00Z", Self.taipei))
        #expect(once.days.values.map(\.counts.total).reduce(0, +) == 14)
    }
}

/// 「只看某個專案」與小長條的高度。
@Suite("TokenReport 篩選與長條")
struct TokenReportFilterTests {

    typealias Base = TokenReportTests

    static let records = [
        Base.record("a", "2025-03-04T01:00:00Z", cwd: "/tmp/demo/alpha", model: "claude-opus-demo",
                    input: 1, cacheCreation: 2, cacheRead: 3, output: 4),
        Base.record("b", "2025-03-04T02:00:00Z", cwd: "/tmp/demo/alpha/sub", model: "claude-sonnet-demo",
                    subagent: true, output: 100),
        Base.record("c", "2025-03-04T03:00:00Z", cwd: "/tmp/demo/beta", model: "claude-haiku-demo",
                    subagent: true, input: 1000, cacheCreation: 1000, cacheRead: 1000, output: 1000),
        Base.record("d", "2025-03-04T03:00:00Z", cwd: nil, output: 7),
        Base.record("e", "2025-03-05T01:00:00Z", cwd: "/tmp/demo/beta", output: 9),
        Base.record("f", "2025-02-01T01:00:00Z", cwd: "/tmp/demo/beta", output: 9),
        Base.record("g", "2025-03-06T01:00:00Z", cwd: "/tmp/demo/alpha", output: 5),
    ]

    static func report(only: String?, asked: inout [String]) -> TokenReport {
        var l = TokenLedger()
        for r in records { l.add(r) }
        return l.report(from: Base.at("2025-03-01T00:00:00Z"), through: Base.at("2025-03-09T00:00:00Z"),
                        calendar: Base.taipei, only: only) { cwd in
            asked.append(cwd)
            return cwd == "/tmp/demo/alpha/sub" ? "/tmp/demo/alpha" : cwd
        }
    }

    @Test("篩選後家族、subagent、小時、四種 token 都只算那個專案")
    func filtersEveryBreakdown() throws {
        var asked: [String] = []
        let r = Self.report(only: "/tmp/demo/alpha", asked: &asked)
        #expect(r.days.count == 2)   // 3/5 只有別的專案，整天不在
        let day = try #require(r.day(containing: Base.at("2025-03-04T01:00:00Z"), calendar: Base.taipei))
        #expect(day.counts == TokenCounts(input: 1, cacheCreation: 2, cacheRead: 3, output: 104))
        #expect(day.subagent == TokenCounts(output: 100))
        #expect(day.families == [.opus: TokenCounts(input: 1, cacheCreation: 2, cacheRead: 3, output: 4),
                                 .sonnet: TokenCounts(output: 100)])
        #expect(day.projects == ["/tmp/demo/alpha": day.counts])
        var hours = [Int](repeating: 0, count: 24)
        hours[9] = 10
        hours[10] = 100
        #expect(day.hours == hours)
        // 每個 cwd 只問一次，跨天也一樣。
        #expect(asked.sorted() == ["/tmp/demo/alpha", "/tmp/demo/alpha/sub", "/tmp/demo/beta"])
    }

    @Test("篩選不影響 firstDay")
    func filterKeepsFirstDay() {
        var asked: [String] = []
        #expect(Self.report(only: "/tmp/demo/alpha", asked: &asked).firstDay
                == Base.at("2025-01-31T16:00:00Z"))
        let none = Self.report(only: "/tmp/demo/nothing", asked: &asked)
        #expect(none.days.isEmpty)
        #expect(none.firstDay == Base.at("2025-01-31T16:00:00Z"))
    }

    @Test("不給篩選就跟原本一樣")
    func noFilterIsUnchanged() {
        var asked: [String] = []
        let r = Self.report(only: nil, asked: &asked)
        #expect(r.days.values.map(\.counts.total).reduce(0, +) == 4131)
        #expect(r.days.count == 3)
        #expect(asked.sorted() == ["/tmp/demo/alpha", "/tmp/demo/alpha/sub", "/tmp/demo/beta"])
    }

    @Test("長條：最高的是 1，其他是平方根比例")
    func barHeightsAreSquareRoots() {
        #expect(TokenBars.heights([100, 25, 1, 0, 400]) == [0.5, 0.25, 0.05, 0, 1])
    }

    @Test("長條：nil 保持 nil")
    func barHeightsKeepUnknown() {
        #expect(TokenBars.heights([nil, 4, nil, 1]) == [nil, 1, nil, 0.5])
    }

    @Test("長條：全部是 0 或 nil 不會除以零；空的回空的")
    func barHeightsWithNothing() {
        #expect(TokenBars.heights([0, nil, 0]) == [0, nil, 0])
        #expect(TokenBars.heights([nil, nil]) == [nil, nil])
        #expect(TokenBars.heights([]) == [])
    }
}
