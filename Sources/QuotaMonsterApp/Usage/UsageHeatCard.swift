import SwiftUI
import QuotaMonsterCore

/// 「每天用了多少」：21 週的日期熱圖，可以左右翻。
struct UsageHeatCard: View {
    let model: UsagePageModel
    let heatmap: UsageHeatmap
    let selected: Date?
    let layout: UsageLayout

    var body: some View {
        UsageCard(title: "每天用了多少") {
            pager
        } content: {
            VStack(alignment: .leading, spacing: 4) {
                months
                grid
                legend.padding(.top, 8)
            }
            .frame(width: layout.gridWidth)
            .frame(maxWidth: .infinity)
        }
    }

    private var pager: some View {
        HStack(spacing: 6) {
            arrow("chevron.left", label: "更早的 21 週", id: "usage.heat.older",
                  enabled: heatmap.canGoOlder) { model.turnOlder() }
            Text(verbatim: heatmap.title)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            arrow("chevron.right", label: "往後 21 週", id: "usage.heat.newer",
                  enabled: heatmap.canGoNewer) { model.turnNewer() }
        }
    }

    private func arrow(_ symbol: String, label: String, id: String, enabled: Bool,
                       action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .semibold))
                .frame(width: 18, height: 16)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .opacity(enabled ? 1 : 0.25)
        .disabled(!enabled)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    private var months: some View {
        ZStack(alignment: .topLeading) {
            Color.clear.frame(height: 13)
            ForEach(heatmap.months, id: \.column) { month in
                Text(verbatim: month.text)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .offset(x: UsageLayout.weekdayWidth
                            + CGFloat(month.column) * (layout.cellWidth + UsageLayout.cellGap))
            }
        }
        .accessibilityHidden(true)
    }

    private var grid: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: UsageLayout.cellGap) {
                ForEach(0..<7, id: \.self) { weekday in
                    Text(["", "一", "", "三", "", "五", ""][weekday])
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .frame(width: UsageLayout.weekdayWidth, height: layout.cellHeight,
                               alignment: .leading)
                }
            }
            .accessibilityHidden(true)
            HStack(spacing: UsageLayout.cellGap) {
                ForEach(heatmap.columns, id: \.first?.date) { week in
                    VStack(spacing: UsageLayout.cellGap) {
                        ForEach(week, id: \.date) { cell in
                            UsageHeatSquare(model: model, cell: cell, selected: cell.date == selected,
                                            width: layout.cellWidth, height: layout.cellHeight)
                        }
                    }
                }
            }
        }
    }

    private var legend: some View {
        HStack(spacing: 4) {
            Spacer()
            RoundedRectangle(cornerRadius: 2)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.7)
                .frame(width: 10, height: 10)
            Text("沒有紀錄").padding(.trailing, 10)
            Text("少")
            ForEach(0..<5, id: \.self) { level in
                RoundedRectangle(cornerRadius: 2)
                    .fill(level == 0 ? UsageTheme.emptyCell : UsageTheme.ramp[level - 1])
                    .frame(width: 10, height: 10)
            }
            Text("多")
        }
        .font(.system(size: 10))
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
    }
}

/// 熱圖的一格。有在記的日子才按得下去。
private struct UsageHeatSquare: View {
    let model: UsagePageModel
    let cell: UsageHeatCell
    let selected: Bool
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        switch cell.state {
        case .future:
            Color.clear.frame(width: width, height: height)
        case .beforeRecords, .unseen:
            face
                .help(UsageText.cell(cell, model.calendar, model.unit))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(UsageText.cell(cell, model.calendar, model.unit))
        case .unused, .used:
            Button {
                model.pick(cell)
            } label: {
                face.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(UsageText.cell(cell, model.calendar, model.unit))
            .accessibilityLabel(UsageText.cell(cell, model.calendar, model.unit))
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("usage.day.\(UsageText.shortDay(cell.date, model.calendar))")
        }
    }

    private var face: some View {
        let shape = RoundedRectangle(cornerRadius: max(2, height * 0.2))
        return ZStack {
            switch cell.state {
            case .beforeRecords, .unseen, .future:
                // 沒有紀錄 ≠ 沒有用：只畫外框，不填色。
                shape.strokeBorder(Color.white.opacity(0.09), lineWidth: 0.7)
            case .unused:
                shape.fill(UsageTheme.emptyCell)
            case .used(let level):
                shape.fill(UsageTheme.ramp[min(max(level, 1), 4) - 1])
            }
            Text(verbatim: "\(cell.day)")
                .font(.system(size: height >= 32 ? 11 : height >= 20 ? 9.5 : 8.5, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(ink)
            if selected {
                shape.strokeBorder(.white, lineWidth: 1.6)
            }
        }
        .frame(width: width, height: height)
    }

    private var ink: Color {
        switch cell.state {
        case .used(4): .black.opacity(0.75)
        case .used: .white.opacity(0.85)
        case .unused, .beforeRecords, .unseen, .future: .white.opacity(0.35)
        }
    }
}
