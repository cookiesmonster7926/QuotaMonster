import SwiftUI
import QuotaMonsterCore

/// 工單頁的顏色，照同意過的樣張。
enum TicketsTheme {
    static func rgb(_ r: Int, _ g: Int, _ b: Int) -> Color {
        Color(.sRGB, red: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255)
    }
    static let completed = rgb(0x7D, 0xBF, 0x95)
    static let overLimit = rgb(0xDE, 0x7C, 0x78)
    static let running = SettingsTheme.accent
    static let failed = Color.gray
    static let unknown = Color.white.opacity(0.42)
    /// 最不重要的小字。系統的 tertiary 在這個底色上幾乎看不見。
    static let quiet = Color.white.opacity(0.5)
    /// 卡片疊在底色上的實色：固定住的刻度列要蓋得住下面捲過去的列。
    static let cardFill = rgb(38, 38, 38)

    static func color(_ state: BoardLineState) -> Color {
        switch state {
        case .completed: completed
        case .completedOverLimit: overLimit
        case .running: running
        case .failed: failed
        case .unknown: unknown
        }
    }
}

/// 「工單」那一頁：左欄 session、右邊四格與派工時間軸。不帶視窗與分頁列。
///
/// `page` 是某一刻的快照，裡面的「現在」由建立它的人決定；這裡不讀時鐘。
struct TicketsPageView: View {
    let page: BoardPage?
    let state: TicketsPageState
    /// token 用哪一套單位寫。
    let unit: TokenUnit
    /// 這一輪有紀錄寫不進去。
    let saveFailed: Bool

    /// 只存 session id：`page` 換新的一份時選取不跳。
    @State private var selected: String?
    /// 選取定下來就回報：整頁拆掉重建時（切分頁），呼叫端用 `initialSelection` 接回來。
    private let onSelect: @MainActor (String) -> Void

    init(page: BoardPage?, state: TicketsPageState, unit: TokenUnit, saveFailed: Bool = false,
         initialSelection: String? = nil,
         onSelect: @escaping @MainActor (String) -> Void = { _ in }) {
        self.page = page
        self.state = state
        self.unit = unit
        self.saveFailed = saveFailed
        self.onSelect = onSelect
        _selected = State(initialValue: initialSelection)
    }

    var body: some View {
        screen
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(SettingsTheme.background)
            .environment(\.colorScheme, .dark)
    }

    @ViewBuilder private var screen: some View {
        switch TicketsScreen(state: state, page: page) {
        case .loading:
            TicketsMessage(id: "loading", title: "正在讀工單看板…", note: nil)
        case .noBoard:
            TicketsMessage(id: "noboard", title: "沒有讀到工單看板",
                           note: "看板沒有安裝，或它的資料夾讀不到。讀得到之後，派出去的工單會列在這裡。")
        case .noTickets:
            TicketsMessage(id: "none", title: "還沒有工單",
                           note: "在 Claude Code 派出第一張工單之後，這裡會列出每個 session 的進度與時間軸。")
        case .content(let boardMissing):
            if let page {
                TicketsContent(page: page, boardMissing: boardMissing, saveFailed: saveFailed,
                               unit: unit, selected: $selected)
                    .onChange(of: selected, initial: true) { _, new in
                        if let new { onSelect(new) }
                    }
            }
        }
    }
}

private struct TicketsMessage: View {
    let id: String
    let title: String
    let note: String?

    var body: some View {
        VStack(spacing: 8) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .accessibilityIdentifier("tickets.screen.\(id)")
            if let note {
                Text(note)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(24)
    }
}

private struct TicketsContent: View {
    let page: BoardPage
    let boardMissing: Bool
    let saveFailed: Bool
    let unit: TokenUnit
    @Binding var selected: String?
    /// 指標在左欄時的順序；nil ＝ 照新的排。跟著這一頁，切走就解除。
    @State private var frozen: [String]?

    var body: some View {
        let current = TicketsSelection.resolve(selected, ids: page.rows.map(\.id))
        let rows = TicketsOrder.rows(page.rows, frozen: frozen)
        HStack(spacing: 0) {
            TicketsSidebar(rows: rows, current: current, boardMissing: boardMissing,
                           saveFailed: saveFailed) {
                selected = $0
            }
            .background(TicketsHover { inside in
                frozen = inside ? rows.map(\.id) : nil
            })
            // 凍結中新出現的接在最後之後，位置就定下來。
            .onChange(of: rows.map(\.id)) { _, ids in
                if frozen != nil { frozen = ids }
            }
            Divider().opacity(0.6)
            if let current {
                TicketsDetailPane(page: page, sessionId: current, unit: unit)
            }
        }
        // 第一次畫出來就把選取固定住：之後排序變了，右邊不會跟著換人。
        .onChange(of: current, initial: true) { _, new in
            if selected != new { selected = new }
        }
    }
}
