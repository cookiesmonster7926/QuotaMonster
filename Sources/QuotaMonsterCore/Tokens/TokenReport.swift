import Foundation

/// 某一天的彙總。只有那天**有紀錄**才會有一份。
public struct TokenDaySummary: Equatable, Sendable {
    /// 那一天在本機時區的開始。
    public var dayStart: Date
    public var counts: TokenCounts
    /// `counts` 裡 subagent 用掉的部分；主線 ＝ `counts` 減它。
    public var subagent: TokenCounts
    /// 那天沒出現的家族不在字典裡。
    public var families: [TokenModelFamily: TokenCounts]
    /// 鍵是專案識別（由呼叫端的對照決定）；nil ＝ 那些訊息沒寫 `cwd`。
    public var projects: [String?: TokenCounts]
    /// 本機時間 0–23 時各用了多少（四種合計），固定 24 格。
    /// 日光節約跳過的那個小時是 0；重複的那個小時併在同一格。
    public var hours: [Int]
}

public struct TokenReport: Equatable, Sendable {
    /// 整本帳最早有紀錄的那一天（**不受查詢區間影響**）；空帳本是 nil。
    /// 早於它的日子是「還沒開始記」，不是「沒有用」。
    public let firstDay: Date?
    /// 鍵是那天的開始。區間內沒有紀錄的日子不在裡面。
    public let days: [Date: TokenDaySummary]

    /// nil ＝ 那天沒有紀錄（或不在查詢區間內）。`calendar` 要跟算報表時同一個。
    public func day(containing date: Date, calendar: Calendar) -> TokenDaySummary? {
        days[calendar.startOfDay(for: date)]
    }
}

extension TokenLedger {

    /// 一天正在累加中。用整數索引，跑完才換成字串。`report` 與 `UsageBook` 共用。
    struct Accumulator {
        var counts = TokenCounts()
        var subagent = TokenCounts()
        var families = [TokenCounts?](repeating: nil, count: TokenModelFamily.allCases.count)
        var cwds: [Int32: TokenCounts] = [:]
        var hours = [Int](repeating: 0, count: 24)

        mutating func add(_ entry: Entry, family: TokenModelFamily, hour: Int) {
            counts += entry.counts
            if entry.isSubagent { subagent += entry.counts }
            var ofFamily = families[family.rawValue] ?? TokenCounts()
            ofFamily += entry.counts
            families[family.rawValue] = ofFamily
            cwds[entry.cwd, default: TokenCounts()] += entry.counts
            hours[hour] += entry.counts.total
        }

        mutating func merge(_ other: Accumulator) {
            counts += other.counts
            subagent += other.subagent
            for (i, more) in other.families.enumerated() {
                guard let more else { continue }
                var ofFamily = families[i] ?? TokenCounts()
                ofFamily += more
                families[i] = ofFamily
            }
            for (cwd, more) in other.cwds { cwds[cwd, default: TokenCounts()] += more }
            for hour in hours.indices { hours[hour] += other.hours[hour] }
        }

        /// 專案那一欄的鍵由呼叫端決定（`cwds` 是還沒對照過的索引）。
        func summary(dayStart: Date, projects: [String?: TokenCounts]) -> TokenDaySummary {
            var byFamily: [TokenModelFamily: TokenCounts] = [:]
            for family in TokenModelFamily.allCases {
                byFamily[family] = families[family.rawValue]
            }
            return TokenDaySummary(dayStart: dayStart, counts: counts, subagent: subagent,
                                   families: byFamily, projects: projects, hours: hours)
        }
    }

    /// 時間戳 → 那個時區的哪一天、幾點。
    struct DayPlacer {
        // 每筆都問 Calendar 太慢。現行時區的偏移與日光節約切換點都是 15 分鐘的倍數，
        // 所以同一個 15 分鐘格裡的紀錄一定同一天、同一個小時 —— 一格只問一次。
        private static let slotMillis: Int64 = 15 * 60 * 1000
        private let calendar: Calendar
        private var slots: [Int64: (day: Date, hour: Int)] = [:]

        init(_ calendar: Calendar) { self.calendar = calendar }

        mutating func place(_ millis: Int64) -> (day: Date, hour: Int) {
            // 向下取整（1970 以前的負數也一樣）。
            let slot = millis / Self.slotMillis - (millis % Self.slotMillis < 0 ? 1 : 0)
            if let known = slots[slot] { return known }
            let start = Date(timeIntervalSince1970: Double(slot * Self.slotMillis) / 1000)
            let place = (calendar.startOfDay(for: start), calendar.component(.hour, from: start))
            slots[slot] = place
            return place
        }
    }

    /// 整本帳最早那一筆是哪一天；空帳本是 nil。
    func firstDay(_ calendar: Calendar) -> Date? {
        earliestMillis.map { calendar.startOfDay(for: Date(timeIntervalSince1970: Double($0) / 1000)) }
    }

    /// `from` 那天到 `through` 那天（**兩天都整天算**）的每日彙總。
    ///
    /// 切日與小時照 `calendar` 的時區。`projectID` 把原始 `cwd` 換成專案識別
    /// （`ProjectResolver` 給的 `id`，不是顯示名），每個不同的 `cwd` 只問一次；
    /// 換成同一個識別的併在一起。
    ///
    /// `only` 不是 nil 時只算那個識別的訊息（沒寫 `cwd` 的不屬於任何專案）；
    /// `firstDay` 照舊看整本帳。
    public func report(from: Date, through: Date, calendar: Calendar, only: String? = nil,
                       projectID: (String) -> String = { $0 }) -> TokenReport {
        let firstDay = firstDay(calendar)
        guard let first = calendar.dateInterval(of: .day, for: from),
              let last = calendar.dateInterval(of: .day, for: through),
              first.start < last.end
        else { return TokenReport(firstDay: firstDay, days: [:]) }
        let lower = Int64(first.start.timeIntervalSince1970 * 1000)
        let upper = Int64(last.end.timeIntervalSince1970 * 1000)

        var placer = DayPlacer(calendar)
        let families = models.strings.map { TokenModelFamily(model: $0) }
        var accumulators: [Date: Accumulator] = [:]
        var ids: [Int32: String] = [:]
        func id(of cwd: Int32) -> String? {
            if let known = ids[cwd] { return known }
            guard let raw = cwds[cwd] else { return nil }
            let mapped = projectID(raw)
            ids[cwd] = mapped
            return mapped
        }

        for entry in entries where entry.millis >= lower && entry.millis < upper {
            if let only, id(of: entry.cwd) != only { continue }
            let place = placer.place(entry.millis)
            let family = entry.model < 0 ? TokenModelFamily.other : families[Int(entry.model)]
            accumulators[place.day, default: Accumulator()].add(entry, family: family, hour: place.hour)
        }

        var days: [Date: TokenDaySummary] = [:]
        for (dayStart, sum) in accumulators {
            var projects: [String?: TokenCounts] = [:]
            // 照索引排序，讓 `projectID` 被呼叫的順序固定。
            for (cwd, counts) in sum.cwds.sorted(by: { $0.key < $1.key }) {
                projects[id(of: cwd), default: TokenCounts()] += counts
            }
            days[dayStart] = sum.summary(dayStart: dayStart, projects: projects)
        }
        return TokenReport(firstDay: firstDay, days: days)
    }
}

/// 小長條的高度（0…1）。
public enum TokenBars {
    /// 最高的那一天是 1，其他取平方根比例，避免一天爆量把其他天壓扁。
    /// nil（沒有紀錄）保持 nil。非 0 值的最小可見高度由畫面決定，不在這裡。
    public static func heights(_ totals: [Int?]) -> [Double?] {
        let peak = totals.compactMap { $0 }.max() ?? 0
        return totals.map { total in
            total.map { peak > 0 && $0 > 0 ? (Double($0) / Double(peak)).squareRoot() : 0 }
        }
    }
}
