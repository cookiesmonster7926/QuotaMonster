import SwiftUI
import QuotaMonsterCore

struct TicketsSidebar: View {
    let rows: [BoardSessionRow]
    let current: String?
    let boardMissing: Bool
    let saveFailed: Bool
    let pick: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Session")
                Spacer()
                Text("完成 / 全部")
            }
            .font(.system(size: 10.5))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 18)
            .padding(.top, 16)
            .padding(.bottom, 7)

            ScrollView(.vertical) {
                LazyVStack(spacing: 1) {
                    ForEach(rows) { row in
                        TicketsSidebarRow(row: row, isSelected: row.id == current) { pick(row.id) }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }

            if boardMissing {
                note("這次讀不到看板，列的是之前記下的紀錄。", id: "tickets.boardMissing")
            }
            if saveFailed {
                note("紀錄存不進去：看板清掉後就看不到了。", id: "tickets.saveFailed")
            }
        }
        .frame(width: SettingsTheme.sidebarWidth)
        .background(Color.black.opacity(0.16))
    }

    private func note(_ text: String, id: String) -> some View {
        Text(text)
            .font(.system(size: 10.5))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
            .accessibilityIdentifier(id)
    }
}

/// 指標進出左欄。用 AppKit 的追蹤區：app 不在前景也要收得到。
struct TicketsHover: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> TicketsHoverView {
        let view = TicketsHoverView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ view: TicketsHoverView, context: Context) {
        view.onChange = onChange
    }
}

final class TicketsHoverView: NSView {
    var onChange: ((Bool) -> Void)?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self))
    }

    override func mouseEntered(with event: NSEvent) { onChange?(true) }
    override func mouseExited(with event: NSEvent) { onChange?(false) }
}

private struct TicketsSidebarRow: View {
    let row: BoardSessionRow
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(row.project)
                        .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Text(row.countText)
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                HStack(spacing: 8) {
                    Text(row.branch).lineLimit(1)
                    Spacer(minLength: 0)
                    if let over = row.overText {
                        HStack(spacing: 4) {
                            Circle().fill(TicketsTheme.overLimit).frame(width: 6, height: 6)
                            Text(over)
                        }
                        .fixedSize()
                    }
                }
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                // 時間自己一行：不跟專案名與分支搶寬度。
                HStack(spacing: 4) {
                    if row.isRunning {
                        Circle().fill(TicketsTheme.running).frame(width: 6, height: 6)
                        Text("還在跑・\(row.timeText)").foregroundStyle(.primary)
                    } else {
                        Text(row.timeText).foregroundStyle(TicketsTheme.quiet)
                    }
                }
                .font(.system(size: 10))
                .monospacedDigit()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.11))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(row.project)\n\(row.branch)")
        .accessibilityLabel(spoken)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("tickets.session.\(row.id)")
    }

    private var spoken: String {
        var parts = [row.project, row.branch, "完成 \(row.completed)，全部 \(row.total)"]
        if row.overLimit > 0 { parts.append("呼叫超標 \(row.overLimit) 張") }
        if row.isRunning { parts.append("還在跑") }
        parts.append(row.timeText)
        return parts.joined(separator: "，")
    }
}
