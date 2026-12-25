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
    public static let moreLine: CGFloat = 16         // 「還有 N 個在下面 ▾」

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
        /// 每一列的下緣在整份內容裡的位置，由上而下（跨區合在一起）。
        public let rowBottoms: [CGFloat]

        public static let none = Height(content: 0, viewport: 0, rowBottoms: [])

        /// 版面給了 `available` 這麼高時（超過 `viewport` 不會更高），捲動區多高、要不要接那一行。
        ///
        /// 有列看不到時，捲動區收到**整列**為止 —— 只露出下一張卡的一條邊，看起來像分隔線，
        /// 使用者不會知道下面還有東西。連一列都放不下時露半列（收成 0 就捲不動了）；
        /// 矮到連那一行都放不下時不畫那一行。
        public func fitted(into available: CGFloat) -> Fit {
            let room = max(0, min(available, viewport))
            let budget = room - moreLine
            guard let last = rowBottoms.last, last > room + slack, budget > 0 else {
                return Fit(scroll: min(room, content), hasMoreLine: false)
            }
            let whole = rowBottoms.last { $0 <= budget + slack }
            return Fit(scroll: whole ?? budget, hasMoreLine: true)
        }

        /// 捲到 `offset`、捲動區高 `visible` 時，下面還有幾列沒有整列露出（跨區合計）。
        public func hiddenRows(offset: CGFloat, visible: CGFloat) -> Int {
            // 回彈時 offset 是負的，那不會讓下面多出東西。
            let edge = max(0, offset) + visible + slack
            return rowBottoms.filter { $0 > edge }.count
        }
    }

    /// 版面分配高度時的浮點零頭。差這一點不可以害整列被收掉。
    private static let slack: CGFloat = 0.5

    /// 清單實際佔多高：捲動區，加上底下那一行（有的話）。
    public struct Fit: Equatable, Sendable {
        public let scroll: CGFloat
        public let hasMoreLine: Bool

        public var total: CGFloat { scroll + (hasMoreLine ? moreLine : 0) }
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
        var y: CGFloat = 0
        var bottoms: [CGFloat] = []
        for rows in [needsYou, running] where !rows.isEmpty {
            y += (y > 0 ? spacing : 0) + sectionHeader
            for row in rows {
                y += spacing + rowHeight(row)
                bottoms.append(y)
            }
        }
        return height(rowBottoms: bottoms,
                      shown: needsYou.count + min(running.count, visibleRunningRows))
    }

    /// 閒置展開後的精簡列（不含摘要列）。
    public static func idleList(rows: Int) -> Height {
        let bottoms = (0..<max(0, rows)).map {
            CGFloat($0 + 1) * compactRow + CGFloat($0) * compactSpacing
        }
        return height(rowBottoms: bottoms, shown: min(rows, visibleIdleRows))
    }

    /// `shown`：不捲動要露出前幾列。後面還有列時切在第 `shown` 列下緣、接「還有 N 個」那一行。
    private static func height(rowBottoms: [CGFloat], shown: Int) -> Height {
        guard let last = rowBottoms.last else { return .none }
        let content = last + bottomPadding
        let viewport = shown < rowBottoms.count ? rowBottoms[shown - 1] + moreLine : content
        return Height(content: content, viewport: viewport, rowBottoms: rowBottoms)
    }
}
