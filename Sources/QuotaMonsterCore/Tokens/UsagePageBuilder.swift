import Foundation

extension UsageBook {

    /// 用量頁。`scope` 不在帳裡就退回全部；`selectedDay` 是 nil、在未來、或在開始記之前，
    /// 就選這個範圍最近有用量的那一天；`heatPage` 超出範圍會夾回來。今天之後的紀錄不算。
    /// 頁面裡的數量字串全部照 `unit` 寫。
    public func page(scope: UsageScope = .all, selectedDay: Date? = nil, heatPage: Int = 0,
                     now: Date, unit: TokenUnit) -> UsagePage {
        let dates = Days(self, now: now)
        func text(_ n: Int?) -> String { TokenFormat.count(n, unit: unit) }

        let allRow = row(.all, "全部專案", days, dates, unit: unit)
        let rows = projects
            .filter { $0.value.days.keys.contains { $0 <= dates.today } }
            .map {
                row(.project($0.key), $0.value.name, place: $0.value.place, $0.value.days, dates,
                    unit: unit)
            }
            .sorted(by: Self.precedes)

        // 範圍：帳裡沒有的專案退回全部。
        var chosen = UsageScope.all
        var title = allRow.name
        var place: String?
        var series = days
        if case .project(let key) = scope, rows.contains(where: { $0.scope == scope }),
           let project = projects[key] {
            chosen = scope
            title = project.name
            place = project.place
            series = project.days
        }

        // 四格。
        let total = dates.first == nil ? nil : Self.total(series, through: dates.today)
        let month = dates.sum(series, -29...0)
        let monthNote: String
        if chosen == .all {
            // 開始記未滿 30 天就用實際天數。
            let average = month.flatMap { month in dates.recorded.map { month / min(30, $0) } }
            monthNote = "平均每天 " + text(average)
        } else {
            monthNote = "全部的 " + TokenFormat.percent(month ?? 0, of: allRow.month)
        }
        let week = dates.sum(series, -6...0)
        let today = dates.value(series, dates.today)

        // 近 30 天。
        var counts = TokenCounts()
        var subagent = 0
        var hours = [Int](repeating: 0, count: 24)
        for date in dates.window(-29...0) {
            guard dates.value(series, date) != nil, let summary = series[date] else { continue }
            counts += summary.counts
            subagent += summary.subagent.total
            for hour in hours.indices { hours[hour] += summary.hours[hour] }
        }
        let unknown = dates.first == nil

        return UsagePage(
            scope: chosen,
            total: UsageTile(
                title: title, place: place,
                value: total.map { text($0) + " token" } ?? "—", amount: total,
                note: dates.first.map { "從 \(dates.short($0)) 有紀錄以來" } ?? "還沒有紀錄"),
            month: UsageTile(title: "近 30 天", value: text(month), amount: month,
                             note: monthNote),
            week: UsageTile(title: "這 7 天", value: text(week), amount: week,
                            note: "前 7 天 " + text(dates.sum(series, -13 ... -7))),
            today: UsageTile(title: "今天到現在", value: text(today), amount: today,
                             note: "昨天 " + text(dates.value(series, dates.shift(dates.today, -1)))),
            allRow: allRow,
            projects: rows,
            heatmap: heatmap(series, dates, page: heatPage),
            dayCard: dayCard(series, dates, scope: chosen, selected: selectedDay, unit: unit),
            daily: daily(series, dates, unit: unit),
            hours: Self.hours(hours, unit: unit),
            kinds: Self.shares([(.cacheRead, "重讀快取", counts.cacheRead),
                                (.cacheWriteAndInput, "寫入快取＋新輸入", counts.cacheCreation + counts.input),
                                (.output, "模型輸出", counts.output)], unknown: unknown, unit: unit),
            who: Self.who(subagent: subagent, of: counts.total, unknown: unknown, unit: unit))
    }

    /// 面板的今天、這 7 天、近 14 天長條。
    public func panelSummary(now: Date, unit: TokenUnit) -> UsagePanelSummary {
        let dates = Days(self, now: now)
        let today = dates.value(days, dates.today)
        let week = dates.sum(days, -6...0)
        return UsagePanelSummary(
            today: today, todayText: TokenFormat.count(today, unit: unit),
            week: week, weekText: TokenFormat.count(week, unit: unit),
            bars: TokenBars.heights(dates.window(-13...0).map { dates.value(days, $0) }))
    }

    private static func total(_ series: [Date: TokenDaySummary], through today: Date) -> Int {
        series.reduce(0) { $1.key <= today ? $0 + $1.value.counts.total : $0 }
    }

    // MARK: 左欄

    private func row(_ scope: UsageScope, _ name: String, place: String? = nil,
                     _ series: [Date: TokenDaySummary], _ dates: Days,
                     unit: TokenUnit) -> UsageProjectRow {
        let month = dates.sum(series, -29...0)
        return UsageProjectRow(
            scope: scope, name: name, place: place, month: month ?? 0,
            monthText: TokenFormat.count(month, unit: unit),
            total: Self.total(series, through: dates.today),
            bars: TokenBars.heights(dates.window(-29...0).map { dates.value(series, $0) }))
    }

    /// 近 30 天多的在前；一樣（包含都是 0 的那些）看歷來總量，再看名字、識別。
    private static func precedes(_ a: UsageProjectRow, _ b: UsageProjectRow) -> Bool {
        if a.month != b.month { return a.month > b.month }
        if a.total != b.total { return a.total > b.total }
        if a.name != b.name { return a.name < b.name }
        guard case .project(let x?) = a.scope else { return false }
        guard case .project(let y?) = b.scope else { return true }
        return x < y
    }

    // MARK: 熱圖

    private func heatmap(_ series: [Date: TokenDaySummary], _ dates: Days, page: Int) -> UsageHeatmap {
        let weeks = UsageHeatmap.weekCount
        let thisSunday = dates.sunday(dates.today)
        let oldest = dates.first.map { dates.distance(dates.sunday($0), thisSunday) / 7 / weeks } ?? 0
        let page = min(max(page, 0), oldest)
        let start = dates.shift(thisSunday, -(page * weeks + weeks - 1) * 7)
        let grid = (0..<weeks).map { week in (0..<7).map { dates.shift(start, week * 7 + $0) } }

        // 分級的切點：見 `UsageHeatmap`。
        let used = series.filter { $0.key <= dates.today && $0.value.counts.total > 0 }
            .map { $0.value.counts.total }.sorted()
        let cuts = used.isEmpty ? [] : [used[used.count / 4], used[used.count / 2], used[used.count * 3 / 4]]

        let columns = grid.map { week in
            week.map { date in
                let total = dates.value(series, date)
                let state: UsageHeatState
                if date > dates.today {
                    state = .future
                } else if let total {
                    state = total == 0 ? .unused : .used(1 + cuts.filter { $0 <= total }.count)
                } else {
                    state = .beforeRecords
                }
                return UsageHeatCell(date: date, day: dates.calendar.component(.day, from: date),
                                     total: total, state: state)
            }
        }

        // 月份寫在「週日進到新月份」的那一欄；第一欄只有月初才寫，不然會跟下一個疊在一起。
        var months: [UsageMonthLabel] = []
        var previous: Int?
        for (column, week) in columns.enumerated() {
            let month = dates.calendar.component(.month, from: week[0].date)
            if month != previous, column > 0 || week[0].day <= 14 {
                months.append(UsageMonthLabel(column: column, text: "\(month)月"))
            }
            previous = month
        }

        let end = min(grid[weeks - 1][6], dates.today)
        return UsageHeatmap(columns: columns, months: months, title: dates.monthRange(start, end),
                            page: page, canGoOlder: page < oldest, canGoNewer: page > 0)
    }

    // MARK: 單日卡

    private func dayCard(_ series: [Date: TokenDaySummary], _ dates: Days, scope: UsageScope,
                         selected: Date?, unit: TokenUnit) -> UsageDayCard? {
        guard let first = dates.first else { return nil }
        let asked = selected.map { dates.calendar.startOfDay(for: $0) }
            .flatMap { $0 >= first && $0 <= dates.today ? $0 : nil }
        let latest = series.filter { $0.key <= dates.today && $0.value.counts.total > 0 }.keys.max()
        guard let date = asked ?? latest else { return nil }

        let summary = series[date]
        let total = summary?.counts.total ?? 0
        let parts = dates.calendar.dateComponents([.month, .day, .weekday], from: date)
        let weekday = ["日", "一", "二", "三", "四", "五", "六"][(parts.weekday ?? 1) - 1]

        var top: [UsageTopProject] = []
        var families: [UsageShare] = []
        var who: [UsageShare] = []
        if scope == .all {
            let ranked = (summary?.projects ?? [:])
                .map { (key: $0.key, name: projects[$0.key]?.name ?? "",
                        place: projects[$0.key]?.place, total: $0.value.total) }
                .filter { $0.total > 0 }
                // 名字會重複：再看上層路徑，順序才不會跟著字典的順序跑。
                .sorted {
                    $0.total != $1.total ? $0.total > $1.total
                        : ($0.name, $0.place ?? "", $0.key ?? "") < ($1.name, $1.place ?? "", $1.key ?? "")
                }
            top = ranked.prefix(5).map {
                UsageTopProject(scope: .project($0.key), name: $0.name, place: $0.place,
                                total: $0.total,
                                totalText: TokenFormat.count($0.total, unit: unit),
                                fraction: Double($0.total) / Double(ranked[0].total))
            }
        } else {
            families = Self.shares(UsageFamilies.order.compactMap { family in
                let amount = summary?.families[family]?.total ?? 0
                return amount > 0 ? (.family(family), UsageFamilies.label(family), amount) : nil
            }, unknown: false, unit: unit)
            who = Self.who(subagent: summary?.subagent.total ?? 0, of: total, unknown: false,
                           unit: unit)
        }

        return UsageDayCard(
            date: date, title: "\(parts.month ?? 0) 月 \(parts.day ?? 0) 日 週\(weekday)",
            total: total, totalText: TokenFormat.count(total, unit: unit), projects: top,
            families: families,
            who: who, hours: Self.hours(summary?.hours ?? [Int](repeating: 0, count: 24), unit: unit))
    }

    // MARK: 近 30 天

    private func daily(_ series: [Date: TokenDaySummary], _ dates: Days,
                       unit: TokenUnit) -> UsageDaily {
        let window = dates.window(-29...0)
        let totals = window.map { dates.value(series, $0) }
        let peak = totals.compactMap { $0 }.max() ?? 0
        var present: Set<TokenModelFamily> = []
        let bars = zip(window, totals).map { date, total in
            let segments = UsageFamilies.order.compactMap { family -> UsageDailySegment? in
                guard total != nil, let amount = series[date]?.families[family]?.total, amount > 0
                else { return nil }
                present.insert(family)
                return UsageDailySegment(family: family, amount: amount,
                                         fraction: Double(amount) / Double(peak))
            }
            return UsageDailyBar(date: date, total: total, segments: segments)
        }
        return UsageDaily(
            days: bars,
            legend: UsageFamilies.order.filter(present.contains)
                .map { UsageLegendItem(family: $0, label: UsageFamilies.label($0)) },
            peakIndex: peak > 0 ? totals.lastIndex(of: peak) : nil,
            peakText: peak > 0 ? "最高 " + TokenFormat.count(peak, unit: unit) : nil,
            axisLabels: [dates.monthDay(window[0]), dates.monthDay(window[15]), "今天"])
    }

    private static func hours(_ totals: [Int], unit: TokenUnit) -> UsageHours {
        let peak = totals.max() ?? 0
        return UsageHours(totals: totals,
                          heights: totals.map { peak > 0 ? Double($0) / Double(peak) : 0 },
                          amountTexts: totals.map { TokenFormat.count($0, unit: unit) })
    }

    private static func who(subagent: Int, of total: Int, unknown: Bool,
                            unit: TokenUnit) -> [UsageShare] {
        shares([(.subagent, "subagent", subagent), (.mainThread, "主線", total - subagent)],
               unknown: unknown, unit: unit)
    }

    /// `unknown` ＝ 一筆紀錄都沒有：數量寫「—」而不是 0。
    private static func shares(_ parts: [(UsageShareKind, String, Int)], unknown: Bool,
                               unit: TokenUnit) -> [UsageShare] {
        let total = parts.reduce(0) { $0 + $1.2 }
        return parts.map { kind, label, amount in
            UsageShare(kind: kind, label: label, amount: amount,
                       amountText: unknown ? "—" : TokenFormat.count(amount, unit: unit),
                       percentText: TokenFormat.percent(amount, of: total),
                       fraction: total > 0 ? Double(amount) / Double(total) : 0)
        }
    }
}

/// 這一次算頁面用的日期：今天、開始記的那一天，與在本機時區裡前後移動。
private struct Days {
    let calendar: Calendar
    let today: Date
    /// 開始記的那一天；一筆都沒有、或全部在今天之後，是 nil。
    let first: Date?

    /// 近 30 天（由舊到新，最後一個是今天）。左欄每一列都要用，只算一次。
    private var recent: [Date] = []

    init(_ book: UsageBook, now: Date) {
        calendar = book.calendar
        let today = calendar.startOfDay(for: now)
        self.today = today
        first = book.firstDay.flatMap { $0 <= today ? $0 : nil }
        recent = (-29...0).map { shift(today, $0) }
    }

    // 移動後一定再取一次 `startOfDay`：日光節約在午夜切換的時區，那天沒有 0 點。

    func shift(_ day: Date, _ offset: Int) -> Date {
        let moved = calendar.date(byAdding: .day, value: offset, to: day)
            ?? day.addingTimeInterval(Double(offset) * 86400)
        return calendar.startOfDay(for: moved)
    }

    func distance(_ from: Date, _ to: Date) -> Int {
        let a = calendar.ordinality(of: .day, in: .era, for: from) ?? 0
        let b = calendar.ordinality(of: .day, in: .era, for: to) ?? 0
        return b - a
    }

    /// 那一週的週日。不看 `calendar.firstWeekday`：版面固定週日在最上面。
    func sunday(_ day: Date) -> Date {
        shift(day, 1 - calendar.component(.weekday, from: day))
    }

    /// `offsets` 是相對今天的天數，只能落在 -29...0。
    func window(_ offsets: ClosedRange<Int>) -> [Date] { offsets.map { recent[$0 + 29] } }

    /// nil ＝ 不知道（還沒開始記、或在未來）；那天沒紀錄是 0。
    func value(_ series: [Date: TokenDaySummary], _ day: Date) -> Int? {
        guard let first, day >= first, day <= today else { return nil }
        return series[day]?.counts.total ?? 0
    }

    /// 整段都不知道才是 nil。
    func sum(_ series: [Date: TokenDaySummary], _ offsets: ClosedRange<Int>) -> Int? {
        let values = window(offsets).compactMap { value(series, $0) }
        return values.isEmpty ? nil : values.reduce(0, +)
    }

    /// 開始記到今天共幾天（含兩頭）。
    var recorded: Int? { first.map { distance($0, today) + 1 } }

    func monthDay(_ day: Date) -> String {
        let c = calendar.dateComponents([.month, .day], from: day)
        return "\(c.month ?? 0)/\(c.day ?? 0)"
    }

    /// 不是今年的帶年份。
    func short(_ day: Date) -> String {
        let year = calendar.component(.year, from: day)
        return year == calendar.component(.year, from: today) ? monthDay(day) : "\(year)/\(monthDay(day))"
    }

    func monthRange(_ from: Date, _ to: Date) -> String {
        let a = calendar.dateComponents([.year, .month], from: from)
        let b = calendar.dateComponents([.year, .month], from: to)
        let (y1, m1, y2, m2) = (a.year ?? 0, a.month ?? 0, b.year ?? 0, b.month ?? 0)
        if y1 != y2 { return "\(y1) 年 \(m1) 月–\(y2) 年 \(m2) 月" }
        let months = m1 == m2 ? "\(m1) 月" : "\(m1) 月–\(m2) 月"
        return y1 == calendar.component(.year, from: today) ? months : "\(y1) 年 \(months)"
    }
}
