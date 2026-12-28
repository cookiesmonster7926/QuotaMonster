import SwiftUI
import QuotaMonsterCore

/// 左欄：全部專案、各專案（近 30 天多的在前）、「其他 N 個」。
struct UsageSidebar: View {
    let model: UsagePageModel
    let all: UsageProjectRow
    let projects: [UsageProjectRow]
    let selected: UsageScope

    var body: some View {
        let rows = UsageSidebarRows(projects, selected: selected, expanded: model.showsIdle)
        VStack(spacing: 6) {
            HStack {
                Text("專案")
                Spacer()
                Text("近 30 天")
            }
            .font(.system(size: 10.5))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 18)
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    LazyVStack(spacing: 1) {
                        UsageSidebarRow(model: model, row: all, on: selected == all.scope,
                                        id: "usage.project.all")
                            .id(all.scope)
                        ForEach(rows.active, id: \.scope) { projectRow($0) }
                        if model.showsIdle ? rows.idle > 0 : rows.hidden > 0 {
                            idleToggle(model.showsIdle ? rows.idle : rows.hidden)
                        }
                        ForEach(rows.quiet, id: \.scope) { projectRow($0) }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 12)
                }
                .onChange(of: selected) { _, scope in proxy.scrollTo(scope) }
            }
        }
        .padding(.top, 16)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color.black.opacity(0.16))
    }

    private func projectRow(_ row: UsageProjectRow) -> some View {
        UsageSidebarRow(model: model, row: row, on: selected == row.scope,
                        id: "usage.project.\(row.name)")
    }

    private func idleToggle(_ count: Int) -> some View {
        Button {
            model.toggleIdle()
        } label: {
            HStack(spacing: 5) {
                Text("其他 \(count) 個")
                Image(systemName: model.showsIdle ? "chevron.up" : "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                Spacer()
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("近 30 天沒有用量的專案")
        .accessibilityLabel("其他 \(count) 個近 30 天沒有用量的專案")
        .accessibilityValue(model.showsIdle ? "已展開" : "已收起")
        .accessibilityIdentifier("usage.project.others")
    }
}

private struct UsageSidebarRow: View {
    let model: UsagePageModel
    let row: UsageProjectRow
    let on: Bool
    let id: String

    var body: some View {
        Button {
            model.pick(row.scope)
        } label: {
            HStack(spacing: 8) {
                Text(verbatim: row.name)
                    .font(.system(size: 12, weight: on ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                UsageSparkline(bars: row.bars)
                    .fill(UsageTheme.blue.opacity(on ? 1 : 0.6))
                    .frame(width: 59, height: 17)
                Text(verbatim: row.monthText)
                    .font(.system(size: 10.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(width: 52, alignment: .trailing)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background {
                if on {
                    RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.11))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(row.name)
        .accessibilityLabel("\(row.name)，近 30 天 \(row.monthText) token")
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier(id)
    }
}

/// 一列裡的 30 根小長條。用一個 `Shape` 畫，不是 30 個 view。
struct UsageSparkline: Shape {
    /// 0…1；nil ＝ 還沒開始記，那一格空著。0 畫一條細線。
    let bars: [Double?]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let step = rect.width / CGFloat(max(1, bars.count))
        for (index, value) in bars.enumerated() {
            guard let value else { continue }
            let height = max(0.6, rect.height * value)
            path.addRect(CGRect(x: rect.minX + CGFloat(index) * step, y: rect.maxY - height,
                                width: step * 0.72, height: height))
        }
        return path
    }
}
