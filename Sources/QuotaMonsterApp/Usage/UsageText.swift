import Foundation
import QuotaMonsterCore

/// 畫面上的日期、停留說明與 VoiceOver 文字。
enum UsageText {
    static func day(_ date: Date, _ calendar: Calendar) -> String {
        let c = calendar.dateComponents([.month, .day], from: date)
        return "\(c.month ?? 0) 月 \(c.day ?? 0) 日"
    }

    static func shortDay(_ date: Date, _ calendar: Calendar) -> String {
        let c = calendar.dateComponents([.month, .day], from: date)
        return "\(c.month ?? 0)/\(c.day ?? 0)"
    }

    static func cell(_ cell: UsageHeatCell, _ calendar: Calendar) -> String {
        day(cell.date, calendar) + "　" + amount(cell.total)
    }

    static func bar(_ bar: UsageDailyBar, _ calendar: Calendar) -> String {
        shortDay(bar.date, calendar) + "　" + amount(bar.total)
    }

    static func hour(_ hour: Int, total: Int) -> String {
        "\(hour) 時到 \(hour + 1) 時　" + amount(total)
    }

    /// VoiceOver 用：整張圖一句話。
    static func dailySummary(_ daily: UsageDaily, _ calendar: Calendar) -> String {
        guard let peak = daily.peakIndex, let total = daily.days[peak].total else {
            return "每日用量，近 30 天，沒有用量"
        }
        return "每日用量，近 30 天，最高 \(amount(total))，在 \(shortDay(daily.days[peak].date, calendar))"
    }

    static func hoursSummary(_ hours: UsageHours, of title: String) -> String {
        guard let top = hours.totals.max(), top > 0, let hour = hours.totals.firstIndex(of: top) else {
            return "\(title)，沒有用量"
        }
        return "\(title)，用最多的是 \(hour) 時到 \(hour + 1) 時"
    }

    private static func amount(_ total: Int?) -> String {
        total.map { TokenFormat.count($0) + " token" } ?? "還沒開始記"
    }
}
