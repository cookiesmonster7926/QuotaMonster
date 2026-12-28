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

    static func cell(_ cell: UsageHeatCell, _ calendar: Calendar, _ unit: TokenUnit) -> String {
        day(cell.date, calendar) + "　" + amount(cell.total, unit)
    }

    static func bar(_ bar: UsageDailyBar, _ calendar: Calendar, _ unit: TokenUnit) -> String {
        shortDay(bar.date, calendar) + "　" + amount(bar.total, unit)
    }

    /// `amountText` 是算頁面時照單位寫好的（`UsageHours.amountTexts`）。
    static func hour(_ hour: Int, amountText: String) -> String {
        "\(hour) 時到 \(hour + 1) 時　\(amountText) token"
    }

    /// VoiceOver 用：整張圖一句話。
    static func dailySummary(_ daily: UsageDaily, _ calendar: Calendar,
                             _ unit: TokenUnit) -> String {
        guard let peak = daily.peakIndex, let total = daily.days[peak].total else {
            return "每日用量，近 30 天，沒有用量"
        }
        let most = amount(total, unit)
        return "每日用量，近 30 天，最高 \(most)，在 \(shortDay(daily.days[peak].date, calendar))"
    }

    static func hoursSummary(_ hours: UsageHours, of title: String) -> String {
        guard let top = hours.totals.max(), top > 0, let hour = hours.totals.firstIndex(of: top) else {
            return "\(title)，沒有用量"
        }
        return "\(title)，用最多的是 \(hour) 時到 \(hour + 1) 時"
    }

    private static func amount(_ total: Int?, _ unit: TokenUnit) -> String {
        total.map { TokenFormat.count($0, unit: unit) + " token" } ?? "還沒開始記"
    }
}
