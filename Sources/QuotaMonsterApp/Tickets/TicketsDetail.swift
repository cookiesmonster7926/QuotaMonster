import SwiftUI
import QuotaMonsterCore

/// 右邊：量到自己多寬，再決定四格怎麼排、時間軸的欄寬與刻度。
struct TicketsDetailPane: View {
    let page: BoardPage
    let sessionId: String
    let unit: TokenUnit

    private static let padding: CGFloat = 18
    /// 四格排一列至少要這麼寬，不夠就兩列。
    private static let fourAcross: CGFloat = 760

    /// 內容區實際的寬度；0 ＝ 還沒量到。系統設成一直顯示捲軸時會比外框窄。
    @State private var width: CGFloat = 0

    var body: some View {
        ScrollView(.vertical) {
            VStack(spacing: 0) {
                Color.clear
                    .frame(maxWidth: .infinity)
                    .frame(height: 0)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                if width > 0 {
                    content
                }
            }
            .padding(Self.padding)
        }
        // 換 session 才換一張新的捲動區（從頭看起）；資料更新不動捲動位置。
        // 放在這裡而不是整個右欄：量到的寬度留著，換的時候不會閃一格空白。
        .id(sessionId)
    }

    @ViewBuilder private var content: some View {
        if let layout = TicketsAxis.layout(page, sessionId: sessionId, width: width) {
            VStack(spacing: 14) {
                TicketsTiles(detail: layout.detail, twoRows: width < Self.fourAcross, unit: unit)
                TicketsTimelineCard(detail: layout.detail, columns: layout.columns, unit: unit)
            }
        }
    }
}

private struct TicketsTiles: View {
    let detail: BoardDetail
    let twoRows: Bool
    let unit: TokenUnit

    var body: some View {
        Group {
            if twoRows {
                VStack(spacing: 12) {
                    HStack(alignment: .top, spacing: 8) { first; second }
                    HStack(alignment: .top, spacing: 8) { third; fourth }
                }
            } else {
                HStack(alignment: .top, spacing: 0) { first; second; third; fourth }
            }
        }
        .padding(.horizontal, 6)
    }

    private var first: some View {
        TicketsTile(id: "completed", label: detail.project, value: detail.completedText,
                    note: detail.branch)
    }
    private var second: some View {
        TicketsTile(id: "span", label: "從頭到尾", value: detail.spanText, note: detail.spanNote)
    }
    private var third: some View {
        TicketsTile(id: "over", label: "呼叫超標", value: detail.overText, note: detail.overNote)
    }
    private var fourth: some View {
        TicketsTile(id: "tokens", label: "工單 token",
                    value: TicketsText.tokens(detail.tokens, partial: detail.tokensIsPartial,
                                              unit: unit),
                    note: "看板記到的量")
    }
}

private struct TicketsTile: View {
    let id: String
    let label: String
    let value: String
    let note: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .help(label)
            Text(value)
                .font(.system(size: 24, weight: .semibold, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .accessibilityLabel("\(label)，\(value)")
                .accessibilityIdentifier("tickets.tile.\(id)")
            if let note {
                Text(note)
                    .font(.system(size: 10.5))
                    .foregroundStyle(TicketsTheme.quiet)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        // 右邊留一點：截短的專案名不貼到下一格。左緣位置不變。
        .padding(.trailing, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
