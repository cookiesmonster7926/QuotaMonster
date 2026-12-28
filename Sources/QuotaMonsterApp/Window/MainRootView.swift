import SwiftUI
import QuotaMonsterCore

/// 主視窗的內容：分頁列（跟紅綠燈同一列）加目前那一頁。
///
/// **只有目前那一頁存在**：切走就拆掉，看不到的分頁不會在背後重畫。要留住的選取在模型裡。
struct MainRootView: View {
    let pages: MainPages
    let store: DataStore
    let sounds: [String]
    let pick: @MainActor (MainTab) -> Void

    var body: some View {
        VStack(spacing: 0) {
            MainTabBar(current: pages.tab, pick: pick)
            Divider().opacity(0.6)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(SettingsTheme.background)
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder private var content: some View {
        switch pages.tab {
        case .usage:
            UsagePageView(model: pages.usage)
        case .tickets:
            TicketsPageView(page: pages.boardPage, state: pages.boardState,
                            unit: store.preferences.tokenUnitChoice,
                            saveFailed: pages.boardSaveFailed,
                            initialSelection: pages.ticketsSelection) { [pages] in
                pages.ticketsSelection = $0
            }
        case .settings:
            SettingsPage(store: store, sounds: sounds)
        }
    }
}

private struct MainTabBar: View {
    static let height: CGFloat = 46

    let current: MainTab
    let pick: @MainActor (MainTab) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(MainTab.allCases, id: \.self) { tab in
                let on = tab == current
                Button { pick(tab) } label: {
                    Text(tab.title)
                        .font(.system(size: 12, weight: on ? .semibold : .regular))
                        .foregroundStyle(on ? .primary : .secondary)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 5)
                        .background {
                            if on {
                                RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.13))
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tab.title)
                .accessibilityAddTraits(on ? .isSelected : [])
                .accessibilityIdentifier("main.tab.\(tab.rawValue)")
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.05)))
        .frame(maxWidth: .infinity)
        .frame(height: Self.height)
    }
}
