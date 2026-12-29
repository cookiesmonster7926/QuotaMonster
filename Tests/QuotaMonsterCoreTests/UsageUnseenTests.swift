import Testing
import Foundation
@testable import QuotaMonsterCore

/// 手上的結果沒看過的日子是「不知道」，不是 0。資料全部是編的；「現在」沒另外說就是台北 2025-03-20 下午。
@Suite("UsageUnseen")
struct UsageUnseenTests {
    private typealias F = UsageFixture
    private static let now = F.date("2025-03-20", 15)

    private static let records: [TokenRecord] = [
        F.record("2025-03-10", 100),
        F.record("2025-03-15", 300),
        F.record("2025-03-18", 50, cwd: F.beta),
    ]

    private static func page(_ updated: Date?, now: Date = now, scope: UsageScope = .all,
                             selected: Date? = nil,
                             records: [TokenRecord] = records) -> UsagePage {
        F.book(records).page(scope: scope, selectedDay: selected, now: now, updatedAt: updated,
                             unit: .standard)
    }

    private static func panel(_ updated: Date?, now: Date = now,
                              records: [TokenRecord] = records) -> UsagePanelSummary {
        F.book(records).panelSummary(now: now, updatedAt: updated, unit: .standard)
    }

    private static func cell(_ page: UsagePage, _ day: String) throws -> UsageHeatCell {
        try #require(page.heatmap.columns.flatMap { $0 }
            .first { F.taipei.isDate($0.date, inSameDayAs: F.date(day)) })
    }

    @Test("最後更新在兩天前：今天、昨天是不知道，不是 0；看過的空日照舊是 0")
    func daysAfterTheLastUpdate() throws {
        let p = Self.page(F.date("2025-03-18", 9))
        #expect(p.today.amount == nil && p.today.value == "—")
        #expect(p.today.note == "昨天 —")
        // 看過的照舊：3/19 沒看過、3/17 看過沒用。
        #expect(try Self.cell(p, "2025-03-17").state == .unused)
        #expect(try Self.cell(p, "2025-03-17").total == 0)
        #expect(try Self.cell(p, "2025-03-19").state == .unseen)
        #expect(try Self.cell(p, "2025-03-19").total == nil)
        #expect(try Self.cell(p, "2025-03-20").state == .unseen)
        #expect(try Self.cell(p, "2025-03-21").state == .future)
        #expect(try Self.cell(p, "2025-03-09").state == .beforeRecords)
        // 長條。
        #expect(p.daily.days.suffix(3).map(\.total) == [50, nil, nil])
        #expect(p.daily.days.suffix(3).map(\.isUnseen) == [false, true, true])
        // 開始記之前的不叫「沒看過」。
        #expect(p.daily.days.first?.isUnseen == false)
        #expect(p.allRow.bars.suffix(2).allSatisfy { $0 == nil })
    }

    @Test("這 7 天含沒看過的日子：照寫已知的合計；平均只除看過的天數")
    func sumsKeepWhatIsKnown() {
        let p = Self.page(F.date("2025-03-18", 9))
        #expect(p.week.amount == 350)
        #expect(p.month.amount == 450)
        // 3/10…3/18 是 9 天；算到今天的 11 天是把沒看過的當 0。
        #expect(p.month.note == "平均每天 50")
    }

    @Test("面板：今天是不知道、長條最後兩格空著，這 7 天照寫已知的")
    func panelAfterTheLastUpdate() {
        let s = Self.panel(F.date("2025-03-18", 9))
        #expect(s.today == nil && s.todayText == "—")
        #expect(s.week == 350)
        #expect(s.bars[12] == nil && s.bars[13] == nil)
        #expect(s.bars[11] != nil && s.bars[10] == 0)
        #expect(s.hasRecords)
    }

    @Test("結果是今天更新的：今天還沒用就是 0")
    func updatedTodayIsARealZero() throws {
        let updated = F.date("2025-03-20", 0)
        let p = Self.page(updated)
        #expect(p.today.amount == 0 && p.today.value == "0")
        #expect(p.today.note == "昨天 0")
        #expect(try Self.cell(p, "2025-03-20").state == .unused)
        #expect(p.daily.days.last?.total == 0 && p.daily.days.last?.isUnseen == false)
        #expect(p.month.note == "平均每天 40")
        let s = Self.panel(updated)
        #expect(s.today == 0 && s.todayText == "0" && s.bars[13] == 0)
    }

    @Test("剛過午夜、下一輪還沒回來：今天還沒看過")
    func justAfterMidnight() throws {
        let now = F.date("2025-03-21", 0).addingTimeInterval(30)
        let updated = F.date("2025-03-21", 0).addingTimeInterval(-30)
        let p = Self.page(updated, now: now)
        #expect(p.today.amount == nil)
        #expect(p.today.note == "昨天 0")
        #expect(try Self.cell(p, "2025-03-21").state == .unseen)
        #expect(Self.panel(updated, now: now).today == nil)
    }

    @Test("不知道多舊：以整本帳最後有紀錄那天為界，不是那個專案的")
    func unknownAgeStopsAtTheLastRecord() throws {
        let p = Self.page(nil, scope: .project(F.alpha))
        // alpha 最後在 3/15，整本帳到 3/18：3/16–3/18 是看過沒用。
        #expect(try Self.cell(p, "2025-03-18").state == .unused)
        #expect(try Self.cell(p, "2025-03-19").state == .unseen)
        #expect(p.today.amount == nil && p.today.note == "昨天 —")
        #expect(Self.panel(nil).today == nil)
    }

    @Test("帳本裡有更新時刻之後的紀錄：那幾天看過了")
    func recordsNewerThanTheUpdateAreShown() {
        let records = Self.records + [F.record("2025-03-20", 7)]
        let p = Self.page(F.date("2025-03-19", 23), records: records)
        #expect(p.today.amount == 7)
        #expect(p.today.note == "昨天 0")
    }

    @Test("今天之後的紀錄不拿來當界線")
    func futureRecordsDoNotCount() {
        let records = Self.records + [F.record("2025-03-25", 7)]
        #expect(Self.page(nil, records: records).today.amount == nil)
        #expect(Self.page(F.date("2025-03-18"), records: records).today.amount == nil)
    }

    @Test("30 天全沒看過：每一處都是不知道，但帳本裡還是有紀錄")
    func nothingSeenInTheWholeWindow() throws {
        let p = Self.page(F.date("2025-01-05"), records: [F.record("2025-01-01", 900)])
        #expect(p.total.amount == 900)
        #expect(p.month.value == "—" && p.month.note == "平均每天 —")
        #expect(p.week.value == "—" && p.week.note == "前 7 天 —")
        #expect(p.allRow.month == nil && p.allRow.monthText == "—")
        #expect(p.projects.first?.month == nil)
        #expect(p.daily.peakText == "近 30 天沒有資料")
        #expect(p.hours.amountTexts == [String](repeating: "—", count: 24))
        #expect(p.kinds.allSatisfy { $0.amountText == "—" })
        #expect(p.who.allSatisfy { $0.amountText == "—" })
        let s = Self.panel(F.date("2025-01-05"), records: [F.record("2025-01-01", 900)])
        #expect(s.week == nil && s.hasRecords)
        #expect(!F.book([]).panelSummary(now: Self.now).hasRecords)
    }

    @Test("單一專案在 30 天全沒看過時：第二格不說是 0%")
    func oneProjectWithNothingSeen() {
        let p = Self.page(F.date("2025-01-05"), scope: .project(F.alpha),
                          records: [F.record("2025-01-01", 900)])
        #expect(p.month.note == "全部的 —")
    }

    @Test("指定沒看過的那一天：單日卡退回最近有用量的那天")
    func unseenDaysCannotBeSelected() throws {
        let p = Self.page(F.date("2025-03-18"), selected: F.date("2025-03-19"))
        #expect(try #require(p.dayCard).date == F.taipei.startOfDay(for: F.date("2025-03-18")))
    }
}
