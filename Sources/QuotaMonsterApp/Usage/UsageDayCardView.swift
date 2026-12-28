import SwiftUI
import QuotaMonsterCore

/// 右上的單日卡。全部專案時列前 5 個專案（點了跳過去）；單一專案時列模型與誰用的。
struct UsageDayCardView: View {
    let model: UsagePageModel
    let card: UsageDayCard?
    let hoursHeight: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let card {
                filled(card)
            } else {
                Text("這個範圍還沒有用量")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(UsageLayout.cardPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 10).fill(UsageTheme.dayCard))
    }

    @ViewBuilder private func filled(_ card: UsageDayCard) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(verbatim: card.totalText)
                .font(.system(size: 24, weight: .semibold, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Spacer(minLength: 6)
            Text(verbatim: card.title)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        if card.total == 0 {
            Text("那天沒有用量")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        } else if card.projects.isEmpty {
            UsageSplit(parts: card.families, spacing: 6)
            UsageSplit(parts: card.who, spacing: 6)
        } else {
            VStack(spacing: 6) {
                ForEach(card.projects, id: \.scope) { project($0) }
            }
        }
        Spacer(minLength: 0)
        UsageHoursChart(hours: card.hours, title: "\(card.title)的時段")
            .frame(minHeight: 40, idealHeight: 55, maxHeight: hoursHeight)
            // 剩下的高度先給圖，再給上面的留白。
            .layoutPriority(1)
    }

    private func project(_ top: UsageTopProject) -> some View {
        Button {
            model.jump(to: top.scope)
        } label: {
            VStack(spacing: 3) {
                HStack {
                    Text(verbatim: top.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    Text(verbatim: top.totalText)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                .font(.system(size: 11))
                GeometryReader { proxy in
                    UnevenRoundedRectangle(bottomTrailingRadius: 2.5, topTrailingRadius: 2.5)
                        .fill(UsageTheme.blue)
                        .frame(width: max(2, proxy.size.width * top.fraction))
                }
                .frame(height: 5)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(top.name)　\(top.totalText) token（點了看這個專案）")
        .accessibilityLabel("\(top.name)，\(top.totalText) token")
        .accessibilityIdentifier("usage.top.\(top.name)")
    }
}
