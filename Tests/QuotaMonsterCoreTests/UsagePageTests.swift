import Testing
import Foundation
@testable import QuotaMonsterCore

/// 帳本 → 用量頁。所有資料都是編的；「現在」沒另外說就是台北 2025-03-20（週四）下午。
@Suite("UsagePage")
struct UsagePageTests {
    private typealias F = UsageFixture
    private static let now = F.date("2025-03-20", 15)

    private static func page(_ records: [TokenRecord], scope: UsageScope = .all, selected: String? = nil,
                             heatPage: Int = 0, now: Date = now) -> UsagePage {
        F.book(records).page(scope: scope, selectedDay: selected.map { F.date($0) },
                             heatPage: heatPage, now: now)
    }

    private static func day(_ date: Date, _ calendar: Calendar = F.taipei) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private static func cell(_ page: UsagePage, _ day: String) -> UsageHeatCell? {
        page.heatmap.columns.flatMap { $0 }.first { Self.day($0.date) == day }
    }

    // MARK: 四格

    private static let spread: [TokenRecord] = [
        F.record("2025-01-01", 1000),
        F.record("2025-02-18", 7),                  // 第 31 天
        F.record("2025-02-19", 600),                // 第 30 天
        F.record("2025-03-06", 9, cwd: F.beta),     // 前 14 天
        F.record("2025-03-07", 50, cwd: F.beta),    // 前 13 天
        F.record("2025-03-13", 40),                 // 前 7 天
        F.record("2025-03-14", 100),                // 前 6 天
        F.record("2025-03-19", 30, cwd: F.beta),
        F.record("2025-03-20", 200),
    ]

    @Test("全部專案的四格")
    func tilesForEverything() {
        let p = Self.page(Self.spread)
        #expect(p.scope == .all)
        #expect(p.total == UsageTile(title: "全部專案", value: "2,036 token", amount: 2036,
                                     note: "從 1/1 有紀錄以來"))
        #expect(p.month == UsageTile(title: "近 30 天", value: "1,029", amount: 1029, note: "平均每天 34"))
        #expect(p.week == UsageTile(title: "這 7 天", value: "330", amount: 330, note: "前 7 天 90"))
        #expect(p.today == UsageTile(title: "今天到現在", value: "200", amount: 200, note: "昨天 30"))
    }

    @Test("單一專案的四格：第二格是佔全部的百分比")
    func tilesForOneProject() {
        let p = Self.page(Self.spread, scope: .project(F.alpha))
        #expect(p.scope == .project(F.alpha))
        #expect(p.total == UsageTile(title: "alpha", value: "1,947 token", amount: 1947,
                                     note: "從 1/1 有紀錄以來"))
        #expect(p.month == UsageTile(title: "近 30 天", value: "940", amount: 940, note: "全部的 91%"))
        #expect(p.week.note == "前 7 天 40")
        #expect(p.today.note == "昨天 0")
    }

    @Test("有紀錄未滿 30 天：平均的分母是實際天數")
    func averageUsesTheDaysOnRecord() {
        let p = Self.page([F.record("2025-03-11", 500), F.record("2025-03-20", 500)])
        #expect(p.month.note == "平均每天 100")
        #expect(p.week.note == "前 7 天 500")
    }

    @Test("剛好 30 天與超過 30 天：分母是 30", arguments: ["2025-02-19", "2025-02-18", "2025-01-01"])
    func averageCapsAtThirty(_ first: String) {
        let p = Self.page([F.record(first, 0), F.record("2025-03-20", 3000)])
        #expect(p.month.note == "平均每天 100")
    }

    @Test("還沒開始記的那一段寫 —，不寫 0")
    func unknownBeforeTheFirstRecord() {
        let p = Self.page([F.record("2025-03-15", 500)])
        #expect(p.week.note == "前 7 天 —")
        #expect(p.today.note == "昨天 0")
        #expect(p.today.value == "0")
        let one = Self.page([F.record("2025-03-20", 500)])
        #expect(one.total.note == "從 3/20 有紀錄以來")
        #expect(one.month.note == "平均每天 500")
        #expect(one.week.note == "前 7 天 —")
        #expect(one.today.note == "昨天 —")
    }

    @Test("空帳本、全部是未來日：都是不知道", arguments: [[], ["2025-04-01", "2025-03-21"]])
    func nothingYet(_ days: [String]) {
        let p = Self.page(days.map { F.record($0, 100) })
        #expect(p.total == UsageTile(title: "全部專案", value: "—", amount: nil, note: "還沒有紀錄"))
        #expect(p.month == UsageTile(title: "近 30 天", value: "—", amount: nil, note: "平均每天 —"))
        #expect(p.week == UsageTile(title: "這 7 天", value: "—", amount: nil, note: "前 7 天 —"))
        #expect(p.today == UsageTile(title: "今天到現在", value: "—", amount: nil, note: "昨天 —"))
        #expect(p.projects.isEmpty)
        #expect(p.allRow.monthText == "—")
        #expect(p.allRow.bars == [Double?](repeating: nil, count: 30))
        #expect(p.dayCard == nil)
        #expect(p.daily.days.map(\.total) == [Int?](repeating: nil, count: 30))
        #expect(p.daily.legend.isEmpty)
        #expect(p.daily.peakIndex == nil && p.daily.peakText == nil)
        #expect(p.hours.totals == [Int](repeating: 0, count: 24))
        #expect(p.hours.heights == [Double](repeating: 0, count: 24))
        #expect(p.kinds.map(\.percentText) == ["—", "—", "—"])
        #expect(p.kinds.map(\.amountText) == ["—", "—", "—"])
        #expect(p.kinds.allSatisfy { $0.fraction == 0 })
        #expect(p.who.map(\.percentText) == ["—", "—"])
        let states = p.heatmap.columns.flatMap { $0 }.map(\.state)
        #expect(states.count == 147)
        #expect(states.allSatisfy { $0 == .future || $0 == .beforeRecords })
        #expect(p.heatmap.page == 0 && !p.heatmap.canGoOlder && !p.heatmap.canGoNewer)
    }

    @Test("未來日的紀錄不算進任何數字")
    func ignoresTheFuture() {
        let p = Self.page([F.record("2025-03-20", 5), F.record("2025-03-21", 100, cwd: F.beta)])
        #expect(p.total.amount == 5)
        #expect(p.projects.map(\.name) == ["alpha"])
    }

    @Test("不在帳裡的專案退回全部；沒寫 cwd 的可以單獨看")
    func scopes() {
        let records = [F.record("2025-03-20", 5), F.record("2025-03-20", 2, cwd: nil)]
        #expect(Self.page(records, scope: .project("/demo/gone")).scope == .all)
        let unknown = Self.page(records, scope: .project(nil))
        #expect(unknown.scope == .project(nil))
        #expect(unknown.total.title == "不知道哪個專案")
        #expect(unknown.total.amount == 2)
        #expect(unknown.month.note == "全部的 29%")
    }

    // MARK: 左欄

    @Test("左欄不設上限：近 30 天由多到少，近 30 天是 0 的收最後、照歷來總量")
    func sidebarOrder() {
        var records = (1...20).map { i in
            F.record("2025-03-10", i * 10, cwd: String(format: "/demo/p%02d", i))
        }
        records.append(F.record("2025-01-01", 10, cwd: "/demo/old-small"))
        records.append(F.record("2025-01-01", 5000, cwd: "/demo/old-big"))
        records.append(F.record("2025-01-01", 1, cwd: "/demo/p01"))
        let p = Self.page(records)
        #expect(p.projects.map(\.name)
                == (1...20).reversed().map { String(format: "p%02d", $0) } + ["old-big", "old-small"])
        #expect(p.projects.first?.month == 200)
        #expect(p.projects.first?.monthText == "200")
        #expect(p.projects.last?.month == 0)
        #expect(p.projects.last?.monthText == "0")
        #expect(p.projects.last?.total == 10)
        #expect(p.projects.first { $0.name == "p01" }?.total == 11)
        #expect(p.allRow.scope == .all)
        #expect(p.allRow.name == "全部專案")
        #expect(p.allRow.month == 2100)
        #expect(p.allRow.total == 7111)
    }

    @Test("近 30 天一樣多時看歷來總量，再看名字")
    func sidebarTies() {
        let p = Self.page([F.record("2025-03-10", 5, cwd: "/demo/c"), F.record("2025-03-10", 5, cwd: "/demo/b"),
                           F.record("2025-03-10", 5, cwd: "/demo/a"), F.record("2025-01-01", 1, cwd: "/demo/c")])
        #expect(p.projects.map(\.name) == ["c", "a", "b"])
    }

    @Test("小長條：30 格、平方根、每列自己的最高是滿格")
    func sidebarBars() throws {
        let p = Self.page([F.record("2025-01-01", 1, cwd: F.beta),
                           F.record("2025-02-19", 100), F.record("2025-03-20", 400),
                           F.record("2025-03-19", 9, cwd: F.beta)])
        let alpha = try #require(p.projects.first { $0.scope == .project(F.alpha) })
        try #require(alpha.bars.count == 30)
        #expect(alpha.bars[0] == 0.5)
        #expect(alpha.bars[1] == 0)
        #expect(alpha.bars[29] == 1)
        let beta = try #require(p.projects.first { $0.scope == .project(F.beta) })
        try #require(beta.bars.count == 30)
        #expect(beta.bars[28] == 1)
        #expect(beta.bars[29] == 0)
    }

    @Test("小長條：開始記之前是 nil，之後沒用的是 0（用整本帳的起點）")
    func sidebarBarsBeforeTheFirstRecord() throws {
        let p = Self.page([F.record("2025-03-11", 4), F.record("2025-03-20", 4, cwd: F.beta)])
        let beta = try #require(p.projects.first { $0.scope == .project(F.beta) })
        try #require(beta.bars.count == 30)
        #expect(beta.bars[..<20].allSatisfy { $0 == nil })
        #expect(beta.bars[20] == 0)
        #expect(beta.bars[29] == 1)
    }

    // MARK: 熱圖

    @Test("21 週、週日在最上面、最右欄是這一週")
    func heatmapGrid() throws {
        let p = Self.page(Self.spread)
        try #require(p.heatmap.columns.count == 21)
        #expect(p.heatmap.columns.allSatisfy { $0.count == 7 })
        #expect(p.heatmap.columns.allSatisfy { F.taipei.component(.weekday, from: $0[0].date) == 1 })
        #expect(Self.day(p.heatmap.columns[0][0].date) == "2024-10-27")
        #expect(Self.day(p.heatmap.columns[20][0].date) == "2025-03-16")
        #expect(Self.day(p.heatmap.columns[20][4].date) == "2025-03-20")
        #expect(p.heatmap.columns[20][4].day == 20)
        #expect(p.heatmap.columns[20][4].total == 200)
        #expect(p.heatmap.columns[20][5].state == .future)
        #expect(p.heatmap.columns[20][6].state == .future)
        #expect(p.heatmap.columns[20][5].total == nil)
        #expect(p.heatmap.columns[0][0].state == .beforeRecords)
        #expect(p.heatmap.columns[0][0].total == nil)
        #expect(Self.cell(p, "2025-01-02")?.state == .unused)
        #expect(Self.cell(p, "2025-01-02")?.total == 0)
        #expect(Self.cell(p, "2024-12-31")?.state == .beforeRecords)
    }

    @Test("月份標籤的位置與跨年的標題")
    func heatmapMonths() {
        let p = Self.page(Self.spread)
        #expect(p.heatmap.months == [(1, "11月"), (5, "12月"), (10, "1月"), (14, "2月"), (18, "3月")]
            .map { UsageMonthLabel(column: $0.0, text: $0.1) })
        #expect(p.heatmap.title == "2024 年 10 月–2025 年 3 月")
    }

    @Test("第一欄是月初時也標；同一年的標題不帶年份")
    func heatmapFirstColumnLabel() {
        let p = Self.page(Self.spread, now: F.date("2025-08-01"))
        #expect(p.heatmap.months.first == UsageMonthLabel(column: 0, text: "3月"))
        #expect(p.heatmap.title == "3 月–8 月")
    }

    @Test("往前翻到最早有紀錄的那一段為止，超出的夾回來")
    func heatmapPaging() {
        let records = [F.record("2024-01-01", 1), F.record("2025-03-20", 2)]
        let newest = Self.page(records)
        #expect(newest.heatmap.page == 0)
        #expect(newest.heatmap.canGoOlder && !newest.heatmap.canGoNewer)
        let middle = Self.page(records, heatPage: 2)
        #expect(middle.heatmap.page == 2)
        #expect(middle.heatmap.canGoOlder && middle.heatmap.canGoNewer)
        let oldest = Self.page(records, heatPage: 99)
        #expect(oldest.heatmap.page == 3)
        #expect(!oldest.heatmap.canGoOlder && oldest.heatmap.canGoNewer)
        #expect(Self.cell(oldest, "2024-01-01")?.state == .used(2))
        #expect(oldest.heatmap.title == "2023 年 8 月–2024 年 1 月")
        #expect(Self.page(records, heatPage: -3).heatmap.page == 0)
    }

    @Test("翻頁的邊界：最早那天剛好在這一段的第一週就不能再翻", arguments: [
        ("2024-10-27", false), ("2024-10-26", true), ("2024-10-20", true),
    ])
    func heatmapPagingBoundary(_ first: String, _ older: Bool) {
        let p = Self.page([F.record(first, 1)])
        #expect(p.heatmap.canGoOlder == older)
        if older {
            #expect(Self.cell(Self.page([F.record(first, 1)], heatPage: 1), first) != nil)
        }
    }

    @Test("分級：有用量的日子的四分位；單一專案用自己的")
    func heatmapLevels() {
        var records: [TokenRecord] = []
        for i in 1...4 {
            records.append(F.record("2025-03-0\(i)", i))
            records.append(F.record("2025-03-1\(i)", i * 1000, cwd: F.beta))
        }
        let all = Self.page(records)
        let days = (1...4).map { "2025-03-0\($0)" } + (1...4).map { "2025-03-1\($0)" }
        #expect(days.map { Self.cell(all, $0)?.state } == [1, 1, 2, 2, 3, 3, 4, 4].map { .used($0) })
        let alpha = Self.page(records, scope: .project(F.alpha))
        #expect(days.prefix(4).map { Self.cell(alpha, $0)?.state } == [1, 2, 3, 4].map { .used($0) })
        #expect(Self.cell(alpha, "2025-03-11")?.state == .unused)
    }

    @Test("只有一天有用量：最高一級")
    func heatmapSingleDay() {
        #expect(Self.cell(Self.page([F.record("2025-03-20", 1)]), "2025-03-20")?.state == .used(4))
    }

    @Test("單一專案的「還沒開始記」照整本帳")
    func heatmapUsesTheWholeLedgersStart() {
        let p = Self.page([F.record("2025-03-01", 1), F.record("2025-03-10", 1, cwd: F.beta)],
                          scope: .project(F.beta))
        #expect(Self.cell(p, "2025-03-02")?.state == .unused)
        #expect(Self.cell(p, "2025-02-28")?.state == .beforeRecords)
        #expect(p.total.note == "從 3/1 有紀錄以來")
    }

    // MARK: 單日卡

    private static let cards = [F.record("2025-03-01", 1), F.record("2025-03-10", 8),
                                F.record("2025-03-19", 30, cwd: F.beta)]

    @Test("預設選這個範圍最近有用量的一天")
    func dayCardDefaults() {
        #expect(Self.page(Self.cards).dayCard.map { Self.day($0.date) } == "2025-03-19")
        #expect(Self.page(Self.cards).dayCard?.title == "3 月 19 日 週三")
        #expect(Self.page(Self.cards, scope: .project(F.alpha)).dayCard.map { Self.day($0.date) } == "2025-03-10")
    }

    @Test("選了沒用的那天是 0；選到未來或開始記之前退回預設")
    func dayCardSelection() {
        let unused = Self.page(Self.cards, selected: "2025-03-05").dayCard
        #expect(unused.map { Self.day($0.date) } == "2025-03-05")
        #expect(unused?.total == 0)
        #expect(unused?.totalText == "0")
        #expect(unused?.projects.isEmpty == true)
        for day in ["2025-03-25", "2025-02-01"] {
            #expect(Self.page(Self.cards, selected: day).dayCard.map { Self.day($0.date) } == "2025-03-19")
        }
    }

    @Test("全部：那天前 5 個專案，長條相對第一名")
    func dayCardTopProjects() throws {
        var records = (1...7).map { F.record("2025-03-20", $0 * 100, cwd: "/demo/p\($0)") }
        records.append(F.record("2025-03-20", 0, cwd: "/demo/zero"))
        let card = try #require(Self.page(records).dayCard)
        #expect(card.total == 2800)
        #expect(card.totalText == "2,800")
        #expect(card.projects.map(\.name) == ["p7", "p6", "p5", "p4", "p3"])
        #expect(card.projects.first?.fraction == 1)
        #expect(card.projects.first?.totalText == "700")
        #expect(card.projects.first?.scope == .project("/demo/p7"))
        #expect(card.projects.dropFirst().first?.fraction == 6.0 / 7.0)
        #expect(card.families.isEmpty && card.who.isEmpty)
        let small = try #require(Self.page(Array(records.suffix(2))).dayCard)
        #expect(small.projects.map(\.name) == ["p7"])
    }

    @Test("單一專案：那天的家族、subagent／主線、24 小時")
    func dayCardForOneProject() throws {
        let p = Self.page([F.record("2025-03-20", 30, hour: 9, subagent: false),
                           F.record("2025-03-20", 45, hour: 23, model: "claude-sonnet-demo"),
                           F.record("2025-03-20", 25, hour: 23, model: "claude-sonnet-demo", subagent: true),
                           F.record("2025-03-20", 999, cwd: F.beta, hour: 3)],
                          scope: .project(F.alpha))
        let card = try #require(p.dayCard)
        #expect(card.total == 100)
        #expect(card.projects.isEmpty)
        #expect(card.families.map(\.kind) == [.family(.opus), .family(.sonnet)])
        #expect(card.families.map(\.label) == ["Opus", "Sonnet"])
        #expect(card.families.map(\.percentText) == ["30%", "70%"])
        #expect(card.who.map(\.kind) == [.subagent, .mainThread])
        #expect(card.who.map(\.label) == ["subagent", "主線"])
        #expect(card.who.map(\.amount) == [25, 75])
        try #require(card.hours.totals.count == 24)
        #expect(card.hours.totals[9] == 30)
        #expect(card.hours.totals[23] == 70)
        #expect(card.hours.totals[3] == 0)
        #expect(card.hours.heights[23] == 1)
        #expect(card.hours.heights[9] == 30.0 / 70.0)
    }

    // MARK: 近 30 天

    private static let thirty = [
        F.record("2025-02-18", 5000, hour: 4),
        F.record("2025-02-19", 100, model: "claude-sonnet-demo"),
        F.record("2025-02-19", 50),
        F.record("2025-02-19", 25, model: "claude-fable-demo"),
        F.record("2025-02-19", 5, model: "claude-haiku-demo"),
        F.record("2025-03-20", 360, hour: 9),
    ]

    @Test("每日用量：30 天、家族堆疊順序、實際比例、最高那天")
    func daily() throws {
        let d = Self.page(Self.thirty).daily
        try #require(d.days.count == 30)
        #expect(Self.day(d.days[0].date) == "2025-02-19")
        #expect(d.days[0].total == 180)
        #expect(d.days[0].segments.map(\.family) == [.opus, .sonnet, .fable, .haiku])
        #expect(d.days[0].segments.map(\.amount) == [50, 100, 25, 5])
        #expect(d.days[0].segments.first?.fraction == 50.0 / 360.0)
        #expect(d.days[1].total == 0)
        #expect(d.days[1].segments.isEmpty)
        #expect(d.peakIndex == 29)
        #expect(d.peakText == "最高 360")
        #expect(d.legend.map(\.label) == ["Opus", "Sonnet", "Fable", "Haiku"])
        #expect(d.axisLabels == ["2/19", "3/6", "今天"])
    }

    @Test("最高的兩天一樣高時標最近的那天；圖例不含 30 天外的家族")
    func dailyPeakAndLegend() {
        let d = Self.page([F.record("2025-02-18", 1, model: "claude-fable-demo"),
                           F.record("2025-03-01", 7), F.record("2025-03-02", 7)]).daily
        #expect(d.peakIndex == 11)
        #expect(d.legend.map(\.family) == [.opus])
    }

    @Test("一天裡什麼時候用：只算近 30 天")
    func hours() throws {
        let h = Self.page(Self.thirty).hours
        try #require(h.totals.count == 24)
        #expect(h.totals[4] == 0)
        #expect(h.totals[9] == 360)
        #expect(h.totals[12] == 180)
        #expect(h.heights[9] == 1)
        #expect(h.heights[12] == 0.5)
    }

    @Test("幾種 token、誰用的：近 30 天的三段與兩段")
    func kindsAndWho() {
        let p = Self.page([F.record("2025-02-18", 9999),
                           F.record("2025-03-20", 5, subagent: true, input: 10, cacheCreation: 20,
                                    cacheRead: 565),
                           F.record("2025-03-20", 0, cacheRead: 395)])
        #expect(p.kinds.map(\.kind) == [.cacheRead, .cacheWriteAndInput, .output])
        #expect(p.kinds.map(\.label) == ["重讀快取", "寫入快取＋新輸入", "模型輸出"])
        #expect(p.kinds.map(\.amount) == [960, 30, 5])
        #expect(p.kinds.map(\.percentText) == ["96%", "3%", "<1%"])
        #expect(p.kinds.first?.fraction == 960.0 / 995.0)
        #expect(p.who.map(\.amount) == [600, 395])
        #expect(p.who.map(\.percentText) == ["60%", "40%"])
    }

    @Test("單一專案的近 30 天只算自己的")
    func thirtyDaysForOneProject() {
        let p = Self.page([F.record("2025-03-20", 10), F.record("2025-03-20", 990, cwd: F.beta, subagent: true)],
                          scope: .project(F.alpha))
        #expect(p.daily.days.last?.total == 10)
        #expect(p.hours.totals.reduce(0, +) == 10)
        #expect(p.kinds.map(\.amount) == [0, 0, 10])
        #expect(p.who.map(\.amount) == [0, 10])
    }

    @Test("單一專案頁的每個數字＝只用那個專案的紀錄算出來的（整本帳起點相同時）")
    func projectPageEqualsItsOwnRecords() {
        let mine = [F.record("2025-01-01", 3), F.record("2025-03-05", 40, hour: 2),
                    F.record("2025-03-20", 7, subagent: true, cacheRead: 100)]
        let other = [F.record("2025-03-05", 9000, cwd: F.beta), F.record("2025-03-18", 1, cwd: F.beta)]
        let scoped = Self.page(mine + other, scope: .project(F.alpha))
        let alone = Self.page(mine)
        #expect(scoped.total.amount == alone.total.amount)
        #expect(scoped.week == alone.week)
        #expect(scoped.today == alone.today)
        #expect(scoped.heatmap == alone.heatmap)
        #expect(scoped.daily == alone.daily)
        #expect(scoped.hours == alone.hours)
        #expect(scoped.kinds == alone.kinds)
        #expect(scoped.who == alone.who)
    }

    // MARK: 日期的邊界

    @Test("切日照傳進來的時區")
    func timeZones() {
        let at = F.date("2025-03-04", 23)    // 台北 3/4 23:00 ＝ 紐約 3/4 10:00
        let record = TokenRecord(messageID: "msg_a", requestID: "req",
                                 timestampMillis: Int64(at.timeIntervalSince1970 * 1000), cwd: F.alpha,
                                 model: nil, isSubagent: false, counts: TokenCounts(output: 8))
        let now = F.date("2025-03-05", 1)    // 紐約還在 3/4
        let taipei = F.book([record]).page(now: now)
        #expect(taipei.today.value == "0")
        #expect(taipei.today.note == "昨天 8")
        let newYork = F.book([record], F.calendar("America/New_York")).page(now: now)
        #expect(newYork.today.value == "8")
        #expect(newYork.today.note == "昨天 —")
    }

    @Test("跨年")
    func acrossTheYear() {
        let p = Self.page([F.record("2025-12-31", 3), F.record("2026-01-01", 4)], now: F.date("2026-01-02"))
        #expect(p.total.note == "從 2025/12/31 有紀錄以來")
        #expect(p.week.amount == 7)
        #expect(p.today.note == "昨天 4")
        #expect(p.daily.days.suffix(3).map(\.total) == [3, 4, 0])
        #expect(p.heatmap.months.last?.text == "12月")
    }

    @Test("2 月底：平年與閏年的昨天", arguments: [("2025", "2025-02-28"), ("2024", "2024-02-29")])
    func endOfFebruary(_ year: String, _ last: String) {
        let p = Self.page([F.record("\(year)-02-27", 1), F.record(last, 6)], now: F.date("\(year)-03-01"))
        #expect(p.today.note == "昨天 6")
        #expect(p.week.amount == 7)
    }

    /// 哈瓦那與聖地牙哥的日光節約在午夜切換，那一天沒有 0 點。
    @Test("日光節約前後：一天一格，不漏不重", arguments: [
        ("America/New_York", "2025-02-27", "2025-03-19"),
        ("America/New_York", "2025-10-23", "2025-11-12"),
        ("America/Havana", "2025-02-27", "2025-03-19"),
        ("America/Santiago", "2025-08-28", "2025-09-17"),
        // 今天就是沒有 0 點的那一天：從 1 點往前推，推完不重取一天的開始就全部查不到。
        ("America/Havana", "2025-02-17", "2025-03-09"),
        ("America/Santiago", "2025-08-18", "2025-09-07"),
    ])
    func daylightSaving(_ zone: String, _ first: String, _ last: String) {
        let calendar = F.calendar(zone)
        let start = F.date(first, 12, calendar)
        let records = (0..<21).map { i -> TokenRecord in
            let at = calendar.date(byAdding: .day, value: i, to: start)!
            return TokenRecord(messageID: "msg_\(i)", requestID: "req",
                               timestampMillis: Int64(at.timeIntervalSince1970 * 1000), cwd: F.alpha,
                               model: nil, isSubagent: false, counts: TokenCounts(output: 1))
        }
        let book = F.book(records, calendar)
        let p = book.page(now: F.date(last, 23, calendar))
        #expect(p.total.amount == 21)
        #expect(p.month.amount == 21)
        #expect(p.month.note == "平均每天 1")
        #expect(p.week.amount == 7)
        #expect(p.week.note == "前 7 天 7")
        #expect(p.today.note == "昨天 1")
        #expect(p.daily.days.compactMap(\.total) == [Int](repeating: 1, count: 21))
        let cells = p.heatmap.columns.flatMap { $0 }
        #expect(cells.filter { $0.state == .used(4) }.count == 21)
        #expect(Set(cells.map { Self.day($0.date, calendar) }).count == 147)
        #expect(cells.allSatisfy { calendar.startOfDay(for: $0.date) == $0.date })
        let panel = book.panelSummary(now: F.date(last, 0, calendar))
        #expect(panel.week == 7)
        #expect(panel.bars == [Double?](repeating: 1, count: 14))
    }

    // MARK: 單位

    /// 頁面裡所有的字串（走訪整棵值，之後加的欄位也會被走到）。
    private static func strings(_ value: Any) -> [String] {
        if let text = value as? String { return [text] }
        return Mirror(reflecting: value).children.flatMap { strings($0.value) }
    }

    /// 每一段時間都有上億的量：每一個寫數量的地方兩套單位一定不一樣。
    private static let big: [TokenRecord] = [
        F.record("2025-02-25", 230_000_000),
        F.record("2025-03-08", 120_000_000),
        F.record("2025-03-19", 340_000_000, cwd: F.beta, subagent: true),
        F.record("2025-03-20", 450_000_000, input: 110_000_000, cacheRead: 560_000_000),
        F.record("2025-03-20", 130_000_000, cwd: F.beta),
    ]

    @Test("換單位：頁面裡每一個寫數量的地方都跟著換，其他字一個都不變",
          arguments: [UsageScope.all, .project(F.alpha)])
    func unitReachesEveryString(_ scope: UsageScope) throws {
        let book = F.book(Self.big)
        let wan = Self.strings(book.page(scope: scope, now: Self.now, unit: .wanYi))
        let kmb = Self.strings(book.page(scope: scope, now: Self.now, unit: .kmb))
        try #require(wan.count == kmb.count)
        func isWan(_ s: String) -> Bool { s.contains(/[0-9] [萬億]/) }
        func isShort(_ s: String) -> Bool { s.contains(/[0-9]\.[0-9][KMB]/) }
        var changed = 0
        for (a, b) in zip(wan, kmb) {
            if isWan(a) {
                #expect(isShort(b) && !isWan(b), "\(a) → \(b)")
                changed += 1
            } else {
                #expect(a == b)
            }
        }
        // 四格的大字與小字、左欄、單日卡、每日最高、兩組分段。
        #expect(changed >= 15, "\(changed)")
    }

    @Test("換單位：數字本身與長條高度不變")
    func unitDoesNotTouchNumbers() {
        let book = F.book(Self.big)
        let wan = book.page(now: Self.now, unit: .wanYi)
        let kmb = book.page(now: Self.now, unit: .kmb)
        #expect(kmb.total.amount == wan.total.amount)
        #expect(kmb.heatmap == wan.heatmap)
        #expect(kmb.projects.map(\.bars) == wan.projects.map(\.bars))
        #expect(kmb.total.value == "1.9B token")
        #expect(kmb.today.value == "1.3B")
    }

    @Test("時段圖的停留說明：整頁與單日卡各 24 格，照單位寫")
    func hourAmounts() throws {
        let book = F.book(Self.big)
        for unit in TokenUnit.allCases {
            let page = book.page(now: Self.now, unit: unit)
            for hours in [page.hours, try #require(page.dayCard).hours] {
                #expect(hours.amountTexts == hours.totals.map { TokenFormat.count($0, unit: unit) })
                #expect(hours.totals.contains { $0 > 0 })
            }
        }
    }

    @Test("面板：單位照傳進來的")
    func panelUnit() {
        let book = F.book([F.record("2025-03-20", 64_290_000)])
        let kmb = book.panelSummary(now: Self.now, unit: .kmb)
        #expect(kmb.todayText == "64.3M" && kmb.weekText == "64.3M")
        let wan = book.panelSummary(now: Self.now, unit: .wanYi)
        #expect(wan.todayText == "6,429 萬" && wan.weekText == "6,429 萬")
    }

    // MARK: 面板

    @Test("面板：今天、這 7 天、近 14 天平方根長條")
    func panel() throws {
        let book = F.book([F.record("2025-03-06", 9999), F.record("2025-03-07", 100),
                           F.record("2025-03-14", 25), F.record("2025-03-20", 400)])
        let s = book.panelSummary(now: Self.now)
        #expect(s.today == 400)
        #expect(s.todayText == "400")
        #expect(s.week == 425)
        #expect(s.weekText == "425")
        try #require(s.bars.count == 14)
        #expect(s.bars[0] == 0.5)
        #expect(s.bars[1] == 0)
        #expect(s.bars[7] == 0.25)
        #expect(s.bars[13] == 1)
    }

    @Test("面板：還沒有任何紀錄")
    func emptyPanel() {
        let s = F.book([]).panelSummary(now: Self.now)
        #expect(s.today == nil && s.week == nil)
        #expect(s.todayText == "—" && s.weekText == "—")
        #expect(s.bars == [Double?](repeating: nil, count: 14))
    }

    @Test("面板：開始記之前的格子是 nil")
    func panelBeforeTheFirstRecord() throws {
        let s = F.book([F.record("2025-03-19", 4)]).panelSummary(now: Self.now)
        try #require(s.bars.count == 14)
        #expect(s.bars[..<12].allSatisfy { $0 == nil })
        #expect(s.bars[12] == 1)
        #expect(s.bars[13] == 0)
    }
}
