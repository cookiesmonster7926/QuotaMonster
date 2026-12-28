import SwiftUI
import QuotaMonsterCore

/// 面板用量段要寫什麼。數字與寫法都是 `UsagePanelSummary` 給的，這裡只決定「畫不畫得出來」。
struct PanelUsageContent: Equatable {
    let todayText: String
    let weekText: String
    /// 空的 ＝ 一根都不畫。
    let bars: [Double?]
    /// 標題旁那一行小字：為什麼沒有數字，或數字為什麼是舊的。
    let note: String?

    struct Figure: Equatable {
        let title: String
        let value: String
    }

    /// 由左到右的大數字。
    var figures: [Figure] {
        [Figure(title: "今天", value: todayText), Figure(title: "這 7 天", value: weekText)]
    }

    init(summary: UsagePanelSummary?, status: UsagePageStatus) {
        // 準備中與讀不到：手上就算有東西也不畫。
        let readable: UsagePanelSummary? = switch status {
        case .preparing, .unavailable: nil
        case .ready, .stale, .logsMissing, .incomplete: summary
        }
        // 不看 `week`：資料太舊時那 7 天全沒看過，帳本裡還是有紀錄。
        let hasRecords = readable?.hasRecords ?? false
        todayText = readable?.todayText ?? "—"
        weekText = readable?.weekText ?? "—"
        bars = readable?.bars ?? []
        note = switch status {
        case .preparing: "第一次整理中"
        case .ready: hasRecords ? nil : "還沒有紀錄"
        case .stale(let reason): hasRecords ? "資料是舊的：\(reason)" : "讀不到：\(reason)"
        case .unavailable(let reason): "讀不到：\(reason)"
        case .logsMissing: hasRecords ? "找不到紀錄資料夾，資料是舊的" : "找不到紀錄資料夾"
        case .incomplete(let note): note
        }
    }

    /// VoiceOver 念的整句。
    var spoken: String {
        func amount(_ text: String) -> String { text == "—" ? "沒有資料" : " \(text) token" }
        let parts = ["用量", "今天" + amount(todayText), "這 7 天" + amount(weekText), note]
        return parts.compactMap { $0 }.joined(separator: "，")
    }
}

/// 近 14 天的小長條。高度比例在 `TokenBars`（最高滿格、其他平方根），這裡只排位置。
struct PanelUsageBars: Shape {
    private static let count = 14
    private static let bar: CGFloat = 7
    private static let gap: CGFloat = 3
    static let width = CGFloat(count) * bar + CGFloat(count - 1) * gap
    static let height: CGFloat = 30

    /// 0…1；nil ＝ 還沒開始記，那一格空著。
    let bars: [Double?]

    /// 貼著 `rect` 底邊。0 是一條細線，跟「沒有紀錄」分得出來。
    static func rects(_ bars: [Double?], in rect: CGRect) -> [CGRect] {
        bars.enumerated().compactMap { index, value in
            guard let value else { return nil }
            let height = max(1.5, rect.height * value)
            return CGRect(x: rect.minX + CGFloat(index) * (bar + gap), y: rect.maxY - height,
                          width: bar, height: height)
        }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        for bar in Self.rects(bars, in: rect) {
            let corner = min(2, bar.height / 2)
            path.addPath(UnevenRoundedRectangle(topLeadingRadius: corner, topTrailingRadius: corner)
                .path(in: bar))
        }
        return path
    }
}

/// 面板的「用量 USAGE」段：今天、這 7 天、近 14 天長條。整段是一顆按鈕，按了開用量視窗。
///
/// 高度固定：面板的高度是算好的，這一段隨狀態長高就會跳。
struct PanelUsageSection: View {
    static let height: CGFloat = 78

    /// nil ＝ 還沒有整理出任何結果。
    let summary: UsagePanelSummary?
    let status: UsagePageStatus
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            content
                .frame(height: Self.height, alignment: .top)
                // 空白處與留白也要點得到。
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(PanelUsageContent(summary: summary, status: status).spoken)
        .accessibilityHint("開啟用量視窗")
        .accessibilityIdentifier("panel.usage")
    }

    /// 不是 private：高度測試量它放進固定高度之前有多高。
    var content: some View {
        let shown = PanelUsageContent(summary: summary, status: status)
        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                // 跟其他段的區標同一組字級與字距（`PanelView.swift` 的 `sectionLabel` 是檔案私有的）。
                Text("用量 USAGE")
                    .font(.system(size: 9.5, weight: .semibold))
                    .tracking(0.7)
                    .foregroundStyle(.secondary)
                    .fixedSize()
                if let note = shown.note {
                    Text(verbatim: note)
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 0)
                Text("開啟用量視窗 ↗")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            HStack(alignment: .bottom, spacing: 22) {
                ForEach(shown.figures, id: \.title, content: number)
                Spacer(minLength: 0)
                PanelUsageBars(bars: shown.bars)
                    .fill(UsageTheme.blue)
                    .frame(width: PanelUsageBars.width, height: PanelUsageBars.height)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
    }

    private func number(_ figure: PanelUsageContent.Figure) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: figure.title)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            Text(verbatim: figure.value)
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .fixedSize()
        }
    }
}
