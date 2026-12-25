import Foundation

/// session 清單每一塊多高，以及不捲動看得到多少。
///
/// ⚠️ 高度是**同步算出來的**，不是量的（規矩 27）：`StatusItemController` 在展開的那一瞬間就要
/// 拿 `fittingSize` 去設 `popover.contentSize`。這裡的數字要對得上 App 層畫出來的東西 ——
/// `PanelListHeightTests` 拿真的 view 量來對。
public enum PanelListLayout {

    /// 一列裡每一行的高度（含與上一行的間距）。
    public static let rowPadding: CGFloat = 18       // 上下各 9
    /// 名稱那一行。`SessionRow` 把那一行釘在這個高度。
    public static let rowHeader: CGFloat = 16
    /// 「需要你」那一行自己的高度；`SessionRow` 把它釘住。
    public static let needLineHeight: CGFloat = 14
    public static let needLine: CGFloat = needLineHeight + 5
    public static let contextLine: CGFloat = 17      // ctx 壓力細條
    public static let detailLine: CGFloat = 18       // workflow / agent / 「另有 N 個已完成」

    public static let sectionHeader: CGFloat = 14    // 「需要你 2」「執行中 3」
    public static let spacing: CGFloat = 8           // 區標與列、列與列之間
    public static let bottomPadding: CGFloat = 10

    public static let idleSummary: CGFloat = 30      // 「閒置 N …… 展開 ▸」
    public static let compactRow: CGFloat = 20       // 閒置展開後一列一行
    public static let compactSpacing: CGFloat = 2

    /// 「沒有執行中的 session」那一塊。
    public static let emptyState: CGFloat = 72

    /// 不捲動就看得到的執行中列數。使用者要求至少三個。
    public static let visibleRunningRows = 3
    /// 閒置展開後不捲動看得到的精簡列數。
    public static let visibleIdleRows = 6

    /// 一列畫幾行。
    public struct RowShape: Equatable, Sendable {
        public let hasNeedLine: Bool
        public let hasContextLine: Bool
        public let detailLines: Int

        public init(hasNeedLine: Bool = false, hasContextLine: Bool = false, detailLines: Int = 0) {
            self.hasNeedLine = hasNeedLine
            self.hasContextLine = hasContextLine
            self.detailLines = detailLines
        }
    }

    /// 一塊清單：整份內容多高，以及不捲動露出多高。兩個都是 0 ＝ 整塊不畫。
    public struct Height: Equatable, Sendable {
        public let content: CGFloat
        public let viewport: CGFloat

        public static let none = Height(content: 0, viewport: 0)
    }

    public static func rowHeight(_ row: RowShape) -> CGFloat {
        rowPadding + rowHeader
            + (row.hasNeedLine ? needLine : 0)
            + (row.hasContextLine ? contextLine : 0)
            + CGFloat(row.detailLines) * detailLine
    }

    /// 「需要你」與「執行中」那一塊。
    ///
    /// 「需要你」的列**全部**露出（它取代了原本釘住的橫幅），執行中露出前三列，其餘捲動。
    /// 螢幕裝不下時再由 `PanelView.maxHeight` 往下壓（規矩 27）。
    public static func mainList(needsYou: [RowShape], running: [RowShape]) -> Height {
        func block(_ rows: [RowShape]) -> [CGFloat] {
            rows.isEmpty ? [] : [sectionHeader] + rows.map(rowHeight)
        }
        func stacked(_ items: [CGFloat]) -> CGFloat {
            items.isEmpty ? 0
                : items.reduce(0, +) + spacing * CGFloat(items.count - 1) + bottomPadding
        }
        return Height(
            content: stacked(block(needsYou) + block(running)),
            viewport: stacked(block(needsYou) + block(Array(running.prefix(visibleRunningRows)))))
    }

    /// 閒置展開後的精簡列（不含摘要列）。
    public static func idleList(rows: Int) -> Height {
        func stacked(_ n: Int) -> CGFloat {
            CGFloat(n) * compactRow + compactSpacing * CGFloat(n - 1) + bottomPadding
        }
        guard rows > 0 else { return .none }
        return Height(content: stacked(rows), viewport: stacked(min(rows, visibleIdleRows)))
    }
}
