import Foundation

/// session 清單每一塊多高、不捲動看得到多少，以及螢幕裝不下時誰先拿到高度。
///
/// ⚠️ 高度是**同步算出來的**，不是量的（規矩 27）：`StatusItemController` 在展開的那一瞬間就要
/// 拿 `fittingSize` 去設 `popover.contentSize`。這裡的數字要對得上 App 層畫出來的東西 ——
/// `PanelListHeightTests` 拿真的 view 量來對。
///
/// 清單有三塊，各自捲動：需要你、執行中、閒置（展開時）。需要你與執行中的區標釘在各自的
/// 捲動區上面，列被收掉時「還有幾個」那一行字接在那一區下面。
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
    public static let spacing: CGFloat = 8           // 區標與列、列與列、區與區之間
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
    /// 閒置展開時，上半再高也要留給它的列數。
    public static let idleFloorRows = 2

    /// 下一列放不下時，剩下的高度至少這麼多才露出它的一截：一張一般的卡（有「需要你」那行
    /// 與 ctx）加上它上面的間距。比這少就收到整列 —— 只露一條邊看起來像分隔線。
    /// 會剩這麼多還放不下的，是比一般的卡高很多的列（agent 很多），不露就空一大塊。
    public static let minPeek: CGFloat = spacing + rowPadding + rowHeader + needLine + contextLine

    /// 一區的第一列放不下整列時，至少這麼多才露：上面的間距、卡的上邊距與名稱那一行。
    public static let namePeek: CGFloat = spacing + rowPadding / 2 + rowHeader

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

    /// 一區：釘住的區標、底下可以捲動的列。沒有列＝整區不畫。
    public struct Block: Equatable, Sendable {
        /// 區標高。閒置那一區是 0（它的摘要列另外算）。
        public let header: CGFloat
        /// 每一列的下緣在**這一區捲動內容**裡的位置，由上而下。
        public let rowBottoms: [CGFloat]
        /// 最後一列下面的留白。
        public let padding: CGFloat
        /// 不捲動要露出前幾列。
        public let shown: Int

        public static let none = Block(header: 0, rowBottoms: [], padding: 0, shown: 0)

        /// 捲動內容整份多高。
        public var content: CGFloat { rowBottoms.last.map { $0 + padding } ?? 0 }

        /// 高度不受限時這一區佔多高。還有列在 `shown` 之後就切在第 `shown` 列下緣、接那一行。
        public var natural: CGFloat {
            guard !rowBottoms.isEmpty else { return 0 }
            guard shown < rowBottoms.count else { return header + content }
            return header + (shown > 0 ? rowBottoms[shown - 1] : 0) + moreLine
        }

        /// 再矮也要畫的部分：區標與「還有 N 個在下面」—— 計數永遠看得到。
        public var minimum: CGFloat { rowBottoms.isEmpty ? 0 : header + moreLine }

        /// 版面給了這一區 `available` 這麼高時（超過 `natural` 不會更高、少於 `minimum` 不會更矮），
        /// 捲動區多高、要不要接那一行。有列看不到時收到**整列**為止，例外見 `minPeek`。
        public func fitted(into available: CGFloat) -> Fit {
            guard let last = rowBottoms.last else { return .zero }
            let room = max(moreLine, min(available, natural) - header)
            if last <= room + slack {
                return Fit(header: header, scroll: min(room, content), hasMoreLine: false)
            }
            let budget = room - moreLine
            let whole = rowBottoms.last { $0 <= budget + slack } ?? 0
            // 一整列都放不下時門檻降到名稱那一行：露出是誰，好過整區一列都沒有、也捲不到。
            let peek = whole == 0 ? namePeek : minPeek
            let scroll = budget - whole >= peek - slack ? budget : whole
            return Fit(header: header, scroll: scroll, hasMoreLine: true)
        }

        /// 捲到 `offset`、捲動區高 `visible` 時，這一區下面還有幾列沒有整列露出。
        public func hiddenRows(offset: CGFloat, visible: CGFloat) -> Int {
            // 回彈時 offset 是負的，那不會讓下面多出東西。
            let edge = max(0, offset) + visible + slack
            return rowBottoms.filter { $0 > edge }.count
        }

        /// 這一區有列，但分到的高度一點都露不出來。
        fileprivate func showsNothing(_ fit: Fit) -> Bool { !rowBottoms.isEmpty && fit.scroll <= 0 }

        /// 只露 `rows` 列時的高度。
        fileprivate func showing(_ rows: Int) -> CGFloat {
            Block(header: header, rowBottoms: rowBottoms, padding: padding,
                  shown: min(rows, shown)).natural
        }
    }

    /// 版面分配高度時的浮點零頭。差這一點不可以害整列被收掉。
    private static let slack: CGFloat = 0.5

    /// 一區實際佔多高：區標、捲動區，加上底下那一行（有的話）。
    public struct Fit: Equatable, Sendable {
        public let header: CGFloat
        public let scroll: CGFloat
        public let hasMoreLine: Bool

        public init(header: CGFloat, scroll: CGFloat, hasMoreLine: Bool) {
            self.header = header
            self.scroll = scroll
            self.hasMoreLine = hasMoreLine
        }

        public static let zero = Fit(header: 0, scroll: 0, hasMoreLine: false)

        public var total: CGFloat { header + scroll + (hasMoreLine ? moreLine : 0) }
    }

    /// 整份清單：兩區、閒置摘要列、展開的閒置列。
    public struct Lists: Equatable, Sendable {
        public let needsYou: Block
        public let running: Block
        /// 收合時是 `.none`。
        public let idle: Block
        /// 摘要列高；沒有閒置的就是 0。
        public let summary: CGFloat

        /// 需要你與執行中之間的間距。
        public var gap: CGFloat {
            needsYou.rowBottoms.isEmpty || running.rowBottoms.isEmpty ? 0 : spacing
        }

        /// 上半整份攤開多高（`--render-panel` 拿來跟畫出來的對）。
        public var mainContent: CGFloat {
            needsYou.header + needsYou.content + gap + running.header + running.content
        }

        /// 上半不受限時佔多高。
        public var mainViewport: CGFloat { needsYou.natural + gap + running.natural }

        public var natural: CGFloat { mainViewport + summary + idle.natural }

        /// 版面給了整份清單 `available` 這麼高時，每一區多高。
        ///
        /// 先後順序：摘要列、各區的區標與「還有 N 個」→ 「需要你」的第一列 → 「執行中」的第一列 →
        /// 閒置的保底（`idleFloorRows` 列）→ 「需要你」剩下的 → 「執行中」剩下的 → 剩下的全給閒置。
        /// **閒置是最不重要的一區**：上面有哪一區一列都沒露出時，它只有那一行「還有 N 個」。
        ///
        /// 「執行中」的保底是它的第一列：沒有保底的話，「需要你」一多，那一區的捲動區高度
        /// 是 0，整區看不到也捲不到。第一列放不下整列就退到一截：高到放不下的（agent 很多）
        /// 保底 `minPeek`，剩得更少就只露到名稱（`namePeek`）。不為它收掉「需要你」的第一列。
        public func fitted(into available: CGFloat) -> Plan {
            let lists = available - summary - gap
            // 閒置展開時，它那一行「還有 N 個」先扣掉。
            let runRoom = lists - needsYou.showing(1) - idle.minimum
            let firstRow = running.showing(1)
            let runFloor = firstRow <= runRoom + slack ? firstRow
                : running.header + minPeek + moreLine
            // 用收過的高度去扣：保底收不出東西的時候，那段高度還給「需要你」。
            let kept = running.fitted(into: min(runFloor, runRoom))
            let floor = min(idle.showing(idleFloorRows), lists - needsYou.showing(1) - kept.total)
            let reserved = running.showsNothing(kept) ? idle.minimum : max(idle.minimum, floor)
            let upper = lists - reserved
            let needs = needsYou.fitted(into: upper - kept.total)
            let run = running.fitted(into: upper - needs.total)
            let starved = needsYou.showsNothing(needs) || running.showsNothing(run)
            let idleFit = idle.fitted(into: starved ? idle.minimum
                                      : lists - needs.total - run.total)
            return Plan(needsYou: needs, running: run, idle: idleFit, gap: gap, summary: summary)
        }
    }

    /// `Lists.fitted` 的結果。
    public struct Plan: Equatable, Sendable {
        public let needsYou: Fit
        public let running: Fit
        public let idle: Fit
        public let gap: CGFloat
        public let summary: CGFloat

        public var total: CGFloat {
            needsYou.total + gap + running.total + summary + idle.total
        }
    }

    public static func rowHeight(_ row: RowShape) -> CGFloat {
        rowPadding + rowHeader
            + (row.hasNeedLine ? needLine : 0)
            + (row.hasContextLine ? contextLine : 0)
            + CGFloat(row.detailLines) * detailLine
    }

    /// 「需要你」的列全部露出（它取代了原本釘住的橫幅），執行中露出前三列，其餘捲動。
    /// 螢幕裝不下時的分配在 `Lists.fitted`。
    public static func lists(needsYou: [RowShape], running: [RowShape],
                             idleCount: Int, idleExpanded: Bool) -> Lists {
        // 上半最下面的那一區才留底部間距。
        Lists(needsYou: section(needsYou, shown: needsYou.count,
                                padding: running.isEmpty ? bottomPadding : 0),
              running: section(running, shown: min(running.count, visibleRunningRows),
                               padding: bottomPadding),
              idle: idleExpanded ? idleList(rows: idleCount) : .none,
              summary: idleCount > 0 ? idleSummary : 0)
    }

    private static func section(_ rows: [RowShape], shown: Int, padding: CGFloat) -> Block {
        guard !rows.isEmpty else { return .none }
        var y: CGFloat = 0
        let bottoms = rows.map { row in
            y += spacing + rowHeight(row)
            return y
        }
        return Block(header: sectionHeader, rowBottoms: bottoms, padding: padding, shown: shown)
    }

    /// 閒置展開後的精簡列（不含摘要列）。
    public static func idleList(rows: Int) -> Block {
        guard rows > 0 else { return .none }
        let bottoms = (0..<rows).map {
            CGFloat($0 + 1) * compactRow + CGFloat($0) * compactSpacing
        }
        return Block(header: 0, rowBottoms: bottoms, padding: bottomPadding,
                     shown: min(rows, visibleIdleRows))
    }
}
