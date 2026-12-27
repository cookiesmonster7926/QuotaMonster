import SwiftUI
import QuotaMonsterCore

/// 額度區用到的幾個 view。字與數字由呼叫端算好傳進來。

/// 3pt 的細條。`percent` 是 nil ＝ 只畫底。
struct QuotaBar: View {
    let percent: Int?
    let accent: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary).frame(height: 3)
                if let percent {
                    Capsule().fill(accent)
                        .frame(width: geo.size.width * CGFloat(min(percent, 100)) / 100, height: 3)
                }
            }
        }
        .frame(height: 3)
    }
}

/// 完整版面的一格量表。
struct QuotaGauge: View {
    let title: String
    let percent: Int?
    let accent: Color
    let caption: String
    var dimmed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 9.5, weight: .medium)).foregroundStyle(.secondary)
                .lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: 1) {
                // 沒有讀數時顯示 — 而不是 0%。空的量表與「不知道」必須看得出來不同。
                Text(percent.map { "\($0)" } ?? "—")
                    .font(.system(size: 22, weight: .medium, design: .rounded))
                    .monospacedDigit()
                if percent != nil {
                    Text("%").font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
                }
            }
            QuotaBar(percent: percent, accent: accent)
            // 高度固定：字縮小時那一格會矮一點，三格置中排列就對不齊標題與百分比。
            Text(caption).font(.system(size: 9)).foregroundStyle(.tertiary)
                .lineLimit(1).minimumScaleFactor(0.75)
                .frame(height: 11)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 9)
        .opacity(dimmed ? 0.5 : 1)
    }
}

/// 小字量表的百分比顏色（其他帳號的小行、簡易版的分模型行）。
private func smallGaugeColour(_ percent: Int?, _ thresholds: QuotaThresholds,
                              onDark: Bool) -> Color {
    guard let percent else { return .secondary }
    return QuotaPalette.color(.forUsed(percent: percent, thresholds: thresholds), onDark: onDark)
}

/// 簡易版面大讀數底下的分模型一行。字級與顏色跟 `AccountLine` 同一套。
struct ScopedReadingLine: View {
    let reading: AccountQuota.ScopedReading
    let thresholds: QuotaThresholds
    let onDark: Bool

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 3) {
                Text("\(reading.title) · 已用")
                    .font(.system(size: 9.5)).foregroundStyle(.tertiary).lineLimit(1)
                Text(reading.percent.map { "\($0)%" } ?? "—")
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(smallGaugeColour(reading.percent, thresholds, onDark: onDark))
                    .fixedSize()
            }
            .opacity(reading.dimmed ? 0.5 : 1)
            if let age = reading.age {
                Text(age).font(.system(size: 9)).foregroundStyle(.tertiary).fixedSize()
            }
        }
    }
}

/// 大欄是哪一個帳號。
struct AccountHeading: View {
    let name: String
    var badge: String? = nil

    var body: some View {
        HStack(spacing: 6) {
            Text(name).font(.system(size: 13, weight: .semibold))
                .lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 6)
            if let badge {
                Text(badge).font(.system(size: 9.5)).foregroundStyle(.tertiary).fixedSize()
            }
        }
    }
}

/// 其他帳號：一個一行，整行可點，點了換到大欄。
struct AccountLines: View {
    let accounts: [AccountUsage]
    let now: Date
    let thresholds: QuotaThresholds
    let onDark: Bool
    let select: (String) -> Void

    var body: some View {
        ForEach(accounts, id: \.id) { account in
            Rectangle().fill(.quaternary).frame(height: 0.5)
            AccountLine(account: account, age: AccountQuota.lineAge(account, now: now),
                        thresholds: thresholds, onDark: onDark) { select(account.id) }
        }
    }
}

struct AccountLine: View {
    let account: AccountUsage
    let age: String?
    let thresholds: QuotaThresholds
    let onDark: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack(spacing: 6) {
                Text(account.name).font(.system(size: 11, weight: .semibold))
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if let age {
                    Text(age).font(.system(size: 9)).foregroundStyle(.tertiary).fixedSize()
                }
                if account.drawnRows.isEmpty {
                    Text("沒有量表").font(.system(size: 9.5)).foregroundStyle(.tertiary).fixedSize()
                }
                ForEach(Array(account.drawnRows.enumerated()), id: \.offset) { _, row in
                    HStack(spacing: 3) {
                        Text(AccountQuota.shortTitle(row.kind))
                            .font(.system(size: 9.5)).foregroundStyle(.tertiary)
                        Text(row.percent.map { "\($0)%" } ?? "—")
                            .font(.system(size: 12, weight: .medium, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(smallGaugeColour(row.percent, thresholds, onDark: onDark))
                    }
                    .opacity(row.freshness == .expired ? 0.5 : 1)
                    .fixedSize()
                }
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 9)).foregroundStyle(.tertiary)
            }
            .frame(height: 16)
            // 名稱與數字之間的空白也要點得到。
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(account.failure.map { "沒拿到額度報表：\(AccountUsageCaption.text(for: $0))" }
              ?? "換到上面看")
    }
}

/// 最近一次問報表失敗的原因。
struct AccountFailureNote: View {
    let failure: UsageReportFailure

    var body: some View {
        Text("沒拿到額度報表：\(AccountUsageCaption.text(for: failure))")
            .font(.system(size: 9.5)).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
