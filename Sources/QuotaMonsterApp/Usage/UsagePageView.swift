import SwiftUI
import QuotaMonsterCore

/// 「用量」那一頁。不帶視窗與分頁列，放進哪裡都可以。
///
/// 輸入走 `model.show(book:status:now:)`；這裡不讀時間、不算數字。樣張只有深色，所以整頁固定深色。
struct UsagePageView: View {
    let model: UsagePageModel

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(SettingsTheme.background)
            .environment(\.colorScheme, .dark)
    }

    @ViewBuilder private var content: some View {
        switch model.screen {
        case .page(let page, let notice):
            HStack(spacing: 0) {
                UsageSidebar(model: model, all: page.allRow, projects: page.projects,
                             selected: page.scope)
                    .frame(width: SettingsTheme.sidebarWidth)
                Divider().opacity(0.6)
                GeometryReader { proxy in
                    let layout = UsageLayout(size: proxy.size, hasNotice: notice != nil)
                    ScrollView(.vertical) {
                        UsageDetail(model: model, page: page, layout: layout, notice: notice)
                    }
                }
            }
        case .preparing:
            UsageMessage(title: "正在整理過去的用量紀錄",
                         detail: "第一次大約要一分鐘。整理完就會顯示，之後打開不用再等。", busy: true)
        case .noRecords:
            UsageMessage(title: "還沒有任何用量紀錄",
                         detail: "用 Claude Code 跟模型對話之後，這裡就會開始累計。")
        case .unavailable(let reason):
            UsageMessage(title: "讀不到用量紀錄",
                         detail: "原因：\(reason)。\n會再自動嘗試；讀到之前，這一頁不顯示任何數字。")
        case .logsMissing:
            UsageMessage(title: "找不到 Claude Code 的紀錄資料夾",
                         detail: "用量是從 ~/.claude/projects 裡的紀錄算出來的，沒有它就沒有東西可以算。\n用過一次 Claude Code 之後它會自己出現。")
        }
    }
}

private struct UsageMessage: View {
    let title: String
    let detail: String
    var busy = false

    var body: some View {
        VStack(spacing: 12) {
            if busy {
                ProgressView().controlSize(.small)
            }
            Text(title).font(.system(size: 15, weight: .semibold))
            Text(detail)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(4)
                .frame(maxWidth: 460)
        }
        .padding(32)
    }
}
