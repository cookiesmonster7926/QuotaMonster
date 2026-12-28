import SwiftUI
import QuotaMonsterCore

/// 右半邊：四格、熱圖、單日卡、下排三張卡。
struct UsageDetail: View {
    let model: UsagePageModel
    let page: UsagePage
    let layout: UsageLayout
    let notice: String?

    var body: some View {
        VStack(alignment: .leading, spacing: UsageLayout.gap) {
            if let notice {
                Label(notice, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(notice)
                    .frame(height: UsageLayout.noticeHeight)
            }
            UsageTiles(tiles: [page.total, page.month, page.week, page.today], columns: layout.tileColumns)
            if layout.stacked {
                heatCard
                dayCard
                daily.frame(height: UsageLayout.bottomHeight)
                hours.frame(height: UsageLayout.bottomHeight)
                kinds
            } else {
                HStack(alignment: .top, spacing: UsageLayout.gap) {
                    heatCard.frame(width: layout.heatCardWidth)
                    dayCard.frame(width: layout.dayCardWidth)
                }
                .fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .top, spacing: UsageLayout.gap) {
                    daily
                    hours
                    kinds.frame(width: layout.dayCardWidth)
                }
                .frame(minHeight: UsageLayout.bottomHeight, maxHeight: .infinity)
            }
        }
        .padding(UsageLayout.padding)
        .frame(height: layout.stacked ? nil : layout.contentHeight, alignment: .top)
    }

    private var heatCard: some View {
        UsageHeatCard(model: model, heatmap: page.heatmap, selected: page.dayCard?.date,
                      layout: layout)
    }

    private var dayCard: some View {
        UsageDayCardView(model: model, card: page.dayCard, hoursHeight: layout.dayHoursHeight)
    }

    private var daily: some View {
        UsageCard(title: "每日用量") {
            UsageCardNote("近 30 天")
        } content: {
            UsageDailyChart(daily: page.daily, calendar: model.calendar, unit: model.unit)
        }
    }

    private var hours: some View {
        UsageCard(title: "一天裡什麼時候用") {
            UsageCardNote("近 30 天")
        } content: {
            UsageHoursChart(hours: page.hours, title: "一天裡什麼時候用，近 30 天")
        }
    }

    private var kinds: some View {
        UsageCard(title: "幾種 token") {
            UsageCardNote("近 30 天")
        } content: {
            UsageSplit(parts: page.kinds, spacing: layout.shareSpacing)
            Divider().opacity(0.4).padding(.vertical, 2)
            Text("誰用的").font(.system(size: 12, weight: .semibold))
            UsageSplit(parts: page.who, spacing: layout.shareSpacing)
        }
    }
}

private struct UsageTiles: View {
    let tiles: [UsageTile]
    let columns: Int

    var body: some View {
        if columns == 4 {
            row(tiles[...])
        } else {
            VStack(spacing: UsageLayout.gap) {
                row(tiles.prefix(2))
                row(tiles.suffix(2))
            }
        }
    }

    private func row(_ tiles: ArraySlice<UsageTile>) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(tiles.indices, id: \.self) { index in
                let tile = tiles[index]
                VStack(alignment: .leading, spacing: 3) {
                    UsageNameLine(name: tile.title, place: tile.place)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(UsageBook.fullName(tile.title, in: tile.place))
                    Text(verbatim: tile.value)
                        .font(.system(size: 24, weight: .semibold, design: .rounded))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    Text(verbatim: tile.note)
                        .font(.system(size: 10.5))
                        .foregroundStyle(UsageTheme.quiet)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .help("\(UsageBook.fullName(tile.title, in: tile.place))　\(tile.value)")
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 6)
                .accessibilityElement(children: .combine)
            }
        }
        .frame(height: UsageLayout.tilesHeight, alignment: .top)
    }
}

/// 有標題的卡片。
struct UsageCard<Trailing: View, Content: View>: View {
    let title: String
    @ViewBuilder let trailing: Trailing
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 8)
                trailing
            }
            content
        }
        .padding(UsageLayout.cardPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.035)))
        .overlay(RoundedRectangle(cornerRadius: 10)
            .strokeBorder(Color.white.opacity(0.07), lineWidth: 0.7))
    }
}

struct UsageCardNote: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 10.5))
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }
}
