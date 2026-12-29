import SwiftUI
import QuotaMonsterCore

/// 24 小時的長條。整張圖對 VoiceOver 是一句話。
struct UsageHoursChart: View {
    let hours: UsageHours
    let title: String

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { proxy in
                let bar = min(14, proxy.size.width / 24 * 0.6)
                HStack(alignment: .bottom, spacing: 0) {
                    ForEach(0..<24, id: \.self) { hour in
                        UnevenRoundedRectangle(topLeadingRadius: 2.5, topTrailingRadius: 2.5)
                            .fill(UsageTheme.blue)
                            .frame(width: bar,
                                   height: hours.heights[hour] > 0
                                       ? max(1.5, proxy.size.height * hours.heights[hour]) : 0)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                            .contentShape(Rectangle())
                            .help(UsageText.hour(hour, amountText: hours.amountTexts[hour]))
                    }
                }
            }
            // 整張空白跟「都沒用」長得一樣，不知道要寫出來。
            .overlay(alignment: .topTrailing) {
                if hours.amountTexts.allSatisfy({ $0 == "—" }) {
                    Text(verbatim: "近 30 天沒有資料")
                        .font(.system(size: 9.5))
                        .foregroundStyle(UsageTheme.quiet)
                }
            }
            Rectangle().fill(Color.white.opacity(0.12)).frame(height: 0.7)
            HStack {
                Text("0 時")
                Spacer()
                Text("6")
                Spacer()
                Text("12")
                Spacer()
                Text("18")
                Spacer()
                Text("24")
            }
            .font(.system(size: 9.5))
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(UsageText.hoursSummary(hours, of: title))
    }
}

/// 近 30 天每天一根，依模型家族堆疊（實際比例）。
struct UsageDailyChart: View {
    let daily: UsageDaily
    let calendar: Calendar
    let unit: TokenUnit

    var body: some View {
        VStack(spacing: 5) {
            ViewThatFits(in: .horizontal) {
                legend(daily.legend[...])
                VStack(alignment: .leading, spacing: 4) {
                    legend(daily.legend.prefix(3))
                    legend(daily.legend.dropFirst(3))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 0).frame(height: 4)
            Text(verbatim: daily.peakText ?? "近 30 天沒有用量")
                .font(.system(size: 9.5))
                .foregroundStyle(UsageTheme.quiet)
                .frame(maxWidth: .infinity, alignment: .trailing)
            bars
            Rectangle().fill(Color.white.opacity(0.12)).frame(height: 0.7)
            HStack {
                ForEach(daily.axisLabels.indices, id: \.self) { index in
                    if index > 0 {
                        Spacer()
                    }
                    Text(verbatim: daily.axisLabels[index])
                }
            }
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(UsageText.dailySummary(daily, calendar, unit))
    }

    private func legend(_ items: ArraySlice<UsageLegendItem>) -> some View {
        HStack(spacing: 10) {
            ForEach(items, id: \.family) { item in
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(UsageTheme.family(item.family))
                        .frame(width: 9, height: 9)
                    Text(verbatim: item.label)
                }
                .fixedSize()
            }
        }
        .font(.system(size: 10.5))
        .foregroundStyle(.secondary)
    }

    private var bars: some View {
        GeometryReader { proxy in
            let width = min(14, proxy.size.width / 30 * 0.76)
            let height = proxy.size.height
            HStack(alignment: .bottom, spacing: 0) {
                ForEach(daily.days, id: \.date) { day in
                    VStack(spacing: 1.5) {
                        ForEach(day.segments, id: \.family) { segment in
                            let top = segment.family == day.segments.first?.family
                            UnevenRoundedRectangle(topLeadingRadius: top ? 3 : 0,
                                                   topTrailingRadius: top ? 3 : 0)
                                .fill(UsageTheme.family(segment.family))
                                // 扣掉段與段之間的縫，最高那天才不會頂出去。
                                .frame(width: width,
                                       height: max(1.5, (height - 6) * segment.fraction))
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    // 沒看過的日子不留白：留白跟「用了 0」長得一樣。
                    // 用畫的不用文字「—」：窄卡片一天只有 7pt，字比格子寬，整排會連成一條線。
                    .overlay(alignment: .bottom) {
                        if day.isUnseen {
                            Rectangle()
                                .fill(UsageTheme.quiet)
                                .frame(width: min(7, width * 0.7), height: 1)
                                .padding(.bottom, 5)
                        }
                    }
                    .contentShape(Rectangle())
                    .help(UsageText.bar(day, calendar, unit))
                }
            }
        }
    }
}

/// 一條分段橫條加圖例。
struct UsageSplit: View {
    let parts: [UsageShare]
    var spacing: CGFloat = 9

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            GeometryReader { proxy in
                let drawn = parts.filter { $0.fraction > 0 }
                let room = max(0, proxy.size.width - 2 * CGFloat(max(0, drawn.count - 1)))
                HStack(spacing: 2) {
                    ForEach(drawn, id: \.kind) { part in
                        Rectangle()
                            .fill(UsageTheme.share(part.kind))
                            .frame(width: max(2, room * part.fraction))
                    }
                }
                .frame(width: proxy.size.width, alignment: .leading)
                .background(UsageTheme.emptyCell)
                .clipShape(Capsule())
            }
            .frame(height: 8)
            .accessibilityHidden(true)
            ForEach(parts, id: \.kind) { part in
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(UsageTheme.share(part.kind))
                        .frame(width: 9, height: 9)
                    Text(verbatim: part.label)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(verbatim: part.amountText)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .fixedSize()
                    Text(verbatim: part.percentText)
                        .monospacedDigit()
                        .frame(width: 38, alignment: .trailing)
                }
                .font(.system(size: 11))
                .accessibilityElement(children: .combine)
            }
        }
    }
}
