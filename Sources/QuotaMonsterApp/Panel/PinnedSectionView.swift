import SwiftUI
import QuotaMonsterCore

/// 釘選區的一列要的東西：Core 組好的列，加上這一拍本機那個 session（認不到就是 nil）。
struct PinEntry: Identifiable {
    let row: PinnedRow
    let item: SessionListItem?

    var id: String { row.id }

    func age(now: Date) -> String? {
        PanelCaption.pinAge(row.state, startedAt: item?.session.session.startedAt,
                            idleSeconds: item?.idleSeconds, now: now)
    }
}

/// 釘選區。不捲動；版面給多高就照 `PinFit` 露幾列，收掉的寫「還有 N 個釘選」。
struct PinnedSection: View {
    let entries: [PinEntry]
    let now: Date
    let contextThresholds: ContextThresholds

    var body: some View {
        // ⚠️ `GeometryReader` 而不是靠 `@State` 回填：離屏渲染只畫一遍。
        GeometryReader { geo in
            let fit = PanelListLayout.PinFit.fitting(entries.count, into: geo.size.height)
            PinnedSectionContent(entries: entries, fit: fit, now: now,
                                 contextThresholds: contextThresholds)
                .frame(height: fit.height, alignment: .top)
        }
    }
}

/// 區標、露出的那幾列、收掉幾個。各段高度照 `PinFit.height` 的算式。
struct PinnedSectionContent: View {
    let entries: [PinEntry]
    let fit: PanelListLayout.PinFit
    let now: Date
    let contextThresholds: ContextThresholds

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                Image(systemName: "pin.fill").font(.system(size: 8.5))
                Text(PanelCaption.pinned).font(.system(size: 10, weight: .semibold))
                Text(PanelCaption.pinCount(entries.count))
                    .font(.system(size: 10, weight: .semibold)).monospacedDigit()
                Spacer(minLength: 4)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .frame(height: PanelListLayout.sectionHeader)
            Color.clear.frame(height: PanelListLayout.pinHeaderSpacing)
            if fit.rows > 0 {
                VStack(spacing: 0) {
                    ForEach(Array(entries.prefix(fit.rows).enumerated()),
                            id: \.element.id) { index, entry in
                        if index > 0 {
                            Rectangle().fill(.quaternary)
                                .frame(height: PanelListLayout.pinSeparator)
                        }
                        PinnedRowView(entry: entry, now: now,
                                      contextThresholds: contextThresholds)
                    }
                }
                .background(.quaternary.opacity(0.35))
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .padding(.horizontal, 12)
            }
            if let more = PanelCaption.morePins(fit.hidden) {
                Text(more).font(.system(size: 9.5)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: PanelListLayout.moreLine)
            }
            Color.clear.frame(height: PanelListLayout.pinBottom)
        }
    }
}

/// 兩行一列。第一行：狀態點、標題、狀態字、多久、圖釘。第二行照重要度，放不下由後面丟。
struct PinnedRowView: View {
    let entry: PinEntry
    let now: Date
    let contextThresholds: ContextThresholds

    @Environment(\.colorScheme) private var scheme

    private var row: PinnedRow { entry.row }

    private var isWaiting: Bool {
        if case .waiting = row.state { true } else { false }
    }

    /// 認不到那個 session：字退一級。
    private var isGone: Bool { row.state == .closed || row.state == .unknown }

    private var tint: Color {
        switch row.state {
        case .running: .accentColor
        case .waiting: .orange
        case .done:
            SignalPalette.color(FinishGlow.at(finishedAt: entry.item?.finish?.finishedAt, now: now),
                                onDark: scheme == .dark)
        case .idle, .closed, .unknown: .secondary
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            title.frame(height: 16)
            detail.frame(height: 14).padding(.leading, 17)
        }
        .padding(.horizontal, 9)
        .frame(height: PanelListLayout.pinRow)
        .background(isWaiting ? Color.orange.opacity(0.16) : .clear)
    }

    private var title: some View {
        HStack(spacing: 7) {
            dot.frame(width: 10, height: 10)
            Text(row.title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(isGone ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                .lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 4)
            Text(PanelCaption.pinState(row.state))
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(tint)
                .fixedSize()
            if let age = entry.age(now: now) {
                Text(age)
                    .font(.system(size: 10, design: .monospaced)).monospacedDigit()
                    .foregroundStyle(.tertiary)
                    .fixedSize()
            }
            // 圖釘的位置。這裡只畫，按的動作還沒接。
            Image(systemName: "pin.fill")
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
                .frame(width: 12)
        }
    }

    @ViewBuilder private var dot: some View {
        switch row.state {
        case .done:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 9.5, weight: .medium)).foregroundStyle(tint)
        case .closed:
            Circle().strokeBorder(Color.secondary, lineWidth: 1.2).frame(width: 7, height: 7)
        case .unknown:
            Image(systemName: "questionmark.circle")
                .font(.system(size: 9.5, weight: .medium)).foregroundStyle(.secondary)
        case .running, .waiting:
            Circle().fill(tint).frame(width: 6, height: 6)
        case .idle:
            Circle().fill(Color.secondary.opacity(0.5)).frame(width: 6, height: 6)
        }
    }

    private var detail: some View {
        let gauge = ContextGauge(entry.item?.context, thresholds: contextThresholds)
        // ctx 百分比排第一個、固定靠右留著；其餘子視圖的先後就是保留的先後，長條排最後。
        return PinDetailLine(hasContext: gauge != nil) {
            if let gauge {
                HStack(spacing: 4) {
                    Text("ctx").foregroundStyle(.tertiary)
                    Text("\(gauge.percent)%")
                        .foregroundStyle(gauge.colouredNumber
                                         ? AnyShapeStyle(gauge.pressure.barColour)
                                         : AnyShapeStyle(.secondary))
                }
                .font(.system(size: 9.5, design: .monospaced)).monospacedDigit()
                .lineLimit(1)
            }
            if let sentence = PanelCaption.pinSentence(row.state) {
                Text(sentence)
                    .font(.system(size: 10, weight: isWaiting ? .semibold : .regular))
                    .foregroundStyle(isWaiting ? AnyShapeStyle(.orange)
                                     : isGone ? AnyShapeStyle(.tertiary)
                                              : AnyShapeStyle(.secondary))
                    .lineLimit(1).truncationMode(.tail)
            }
            if let tickets = row.tickets {
                small(PanelCaption.pinTickets(tickets))
            }
            if let agents = PanelCaption.pinAgents(row.agents) {
                small(agents)
            }
            if let gauge {
                // 長條最先丟。
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule().fill(gauge.pressure.barColour)
                        .frame(width: 36 * CGFloat(min(gauge.percent, 100)) / 100)
                }
                .frame(width: 36, height: 3)
            }
        }
    }

    private func small(_ text: String) -> some View {
        Text(text).font(.system(size: 10)).monospacedDigit()
            .foregroundStyle(.secondary).lineLimit(1)
    }
}

/// 釘選列的第二行。`hasContext`：第一個子視圖是 ctx 百分比（一定留、靠右），最後一個是它的長條。
/// 其他的放得下幾樣問 `PanelListLayout.pinDetailKept`。
struct PinDetailLine: Layout {
    let hasContext: Bool
    private let gap: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews,
                      cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 0,
               height: subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize,
                       subviews: Subviews, cache: inout ()) {
        let widths = subviews.map { $0.sizeThatFits(.unspecified).width }
        let first = hasContext ? 1 : 0
        let reserved = hasContext ? min(widths[0], bounds.width) : 0
        let room = PanelListLayout.pinDetailRoom(reserved: reserved, gap: gap, into: bounds.width)
        let kept = first + PanelListLayout.pinDetailKept(Array(widths.dropFirst(first)),
                                                         gap: gap, into: room)
        var left = bounds.minX
        var right = bounds.maxX
        for (index, view) in subviews.enumerated() {
            var width = min(widths[index], room)
            let x: CGFloat
            if index < first {
                width = reserved
                right -= width
                x = right
                right -= gap
            } else if index >= kept {
                x = -10_000      // `Layout` 沒有「不放」這個選項。
            } else if hasContext, index == subviews.count - 1 {
                right -= width   // 長條靠在百分比左邊。
                x = right
            } else {
                x = left
                left += width + gap
            }
            view.place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading,
                       proposal: ProposedViewSize(width: width, height: bounds.height))
        }
    }
}

extension ContextPressure {
    /// ctx 長條的顏色。規矩 24 的例外，理由見 `ContextThresholds` 的檔頭。
    var barColour: Color {
        switch self {
        case .critical: .red
        case .warning:  .yellow
        case .calm:     .green
        }
    }
}
