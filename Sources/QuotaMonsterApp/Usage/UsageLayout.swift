import CoreGraphics

/// 用量頁右半邊（左欄以外）的尺寸，全部由可用大小決定。
///
/// 窄的時候**不減週數**：熱圖一段固定 21 週、翻頁也是一次 21 週，少畫幾週的話那幾週永遠翻不到。
/// 改成格子縮小、單日卡與下排卡片往下疊，整頁可以上下捲。
struct UsageLayout: Equatable {
    static let padding: CGFloat = 18
    static let gap: CGFloat = 14
    static let cellGap: CGFloat = 3.5
    static let weekdayWidth: CGFloat = 24
    static let cardPadding: CGFloat = 16
    static let tilesHeight: CGFloat = 62
    static let noticeHeight: CGFloat = 16
    /// 熱圖卡扣掉格子之後的高度（內距、標題、月份、圖例）。
    static let heatChrome: CGFloat = 100
    /// 下排卡片最矮的高度。
    static let bottomHeight: CGFloat = 261

    private static let weeks: CGFloat = 21
    /// 內容寬度小於這個就上下疊：再並排的話格子不到 18。
    private static let sideBySideWidth: CGFloat = 775

    let stacked: Bool
    let tileColumns: Int
    let cellWidth: CGFloat
    let cellHeight: CGFloat
    let heatCardWidth: CGFloat
    let dayCardWidth: CGFloat
    /// 整頁內容的高度（並排時用）。下排卡片吃掉剩下的高度。
    let contentHeight: CGFloat
    /// token 卡的列距：下排比最矮高度多出來的部分，分一點給它。
    let shareSpacing: CGFloat

    var gridWidth: CGFloat {
        Self.weekdayWidth + Self.weeks * cellWidth + (Self.weeks - 1) * Self.cellGap
    }
    var gridHeight: CGFloat { 7 * cellHeight + 6 * Self.cellGap }
    /// 單日卡的時段圖最高畫多高：格子長大、卡片變高時跟著長，不留一大塊空白。
    var dayHoursHeight: CGFloat { max(55, 4 * cellHeight - 41) }

    init(size: CGSize, hasNotice: Bool = false) {
        let width = size.width - 2 * Self.padding
        stacked = width < Self.sideBySideWidth
        tileColumns = width < 600 ? 2 : 4
        dayCardWidth = stacked ? width : min(320, max(257, (width * 0.285).rounded(.down)))
        heatCardWidth = stacked ? width : width - Self.gap - dayCardWidth

        // 上面固定的部分：內距、四格、兩個間距、有的話那行小字。
        let fixed = 2 * Self.padding + Self.tilesHeight + 2 * Self.gap
            + (hasNotice ? Self.noticeHeight + Self.gap : 0)

        let inner = heatCardWidth - 2 * Self.cardPadding - Self.weekdayWidth
        let byWidth = max(1, (inner - (Self.weeks - 1) * Self.cellGap) / Self.weeks)
        // 高的視窗讓格子長大，但下排至少留 `bottomHeight`。
        let byHeight = (size.height - fixed - Self.bottomHeight - Self.heatChrome - 6 * Self.cellGap) / 7
        cellHeight = min(44, max(min(byWidth, byHeight), min(byWidth, 24)))
        cellWidth = min(byWidth, cellHeight * 1.35)

        let heat = Self.heatChrome + 7 * cellHeight + 6 * Self.cellGap
        contentHeight = max(size.height, fixed + heat + Self.bottomHeight)
        let spare = stacked ? 0 : contentHeight - fixed - heat - Self.bottomHeight
        shareSpacing = 9 + min(12, max(0, spare) / 12)
    }
}
