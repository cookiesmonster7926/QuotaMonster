import Foundation

/// session 清單每一塊多高、不捲動看得到多少，以及螢幕裝不下時誰先拿到高度。
///
/// ⚠️ 高度是**同步算出來的**，不是量的（規矩 27）：`StatusItemController` 在展開的那一瞬間就要
/// 拿 `fittingSize` 去設 `popover.contentSize`。這裡的數字要對得上 App 層畫出來的東西 ——
/// `PanelListHeightTests` 拿真的 view 量來對。
///
/// 由上而下：釘選（不捲動）、需要你、執行中、「可以看 · 閒置」那一行、展開的精簡列。
/// 需要你、執行中、精簡列各自捲動；前兩區的區標釘在捲動區上面，列被收掉時「還有幾個」
/// 那一行字接在那一區下面。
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

    /// 過渡（06 拿掉）：現在畫面上那一列只講閒置，新版面是 `combinedLine`。
    public static let idleSummary: CGFloat = 30      // 「閒置 N …… 展開 ▸」
    /// 「可以看 N · 閒置 N」合成的那一行。
    public static let combinedLine: CGFloat = 26
    /// 執行中縮成的一行「執行中 N　展開 ▸」。
    public static let runningLine: CGFloat = 14

    /// 釘選區：區標（`sectionHeader`）、到列的間距、每一列、列間分隔、下方留白。
    public static let pinHeaderSpacing: CGFloat = 4
    public static let pinRow: CGFloat = 34
    public static let pinSeparator: CGFloat = 0.5
    public static let pinBottom: CGFloat = 6

    public static let compactRow: CGFloat = 20       // 閒置展開後一列一行
    public static let compactSpacing: CGFloat = 2
    public static let moreLine: CGFloat = 16         // 「還有 N 個在下面 ▾」

    /// 「沒有執行中的 session」那一塊。
    public static let emptyState: CGFloat = 72

    /// 不捲動就看得到的執行中列數。使用者要求至少三個。
    public static let visibleRunningRows = 3
    /// 閒置展開後不捲動看得到的精簡列數。
    public static let visibleIdleRows = 6
    /// 展開的那一區至少露的列數。
    public static let expandedFloorRows = 2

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
        /// 工單進度那一行（`PanelRowSummary.tickets` 不是 nil 才有）。
        public let hasTicketLine: Bool

        public init(hasNeedLine: Bool = false, hasContextLine: Bool = false, detailLines: Int = 0,
                    hasTicketLine: Bool = false) {
            self.hasNeedLine = hasNeedLine
            self.hasContextLine = hasContextLine
            self.detailLines = detailLines
            self.hasTicketLine = hasTicketLine
        }
    }

    /// 目前展開哪一區；同時最多一區。
    public enum Expansion: Equatable, Sendable, CaseIterable {
        case nothing, running, look, idle
    }

    /// 釘選區：露幾列、收掉幾個。不捲動。
    public struct PinFit: Equatable, Sendable {
        public let rows: Int
        /// 收掉的（後面那幾個）。大於 0 就接「還有 N 個釘選」那一行。
        public let hidden: Int

        public init(rows: Int, hidden: Int) {
            self.rows = rows
            self.hidden = hidden
        }

        public var hasMoreLine: Bool { hidden > 0 }

        /// 沒有任何釘選就是 0。分隔線的半點往上取整 —— 半點的高度會讓底下各區
        /// 靠 `slack` 多拿到半點，總高就超過可用高度。畫面把這一塊的框定在這個值。
        public var height: CGFloat {
            guard rows + hidden > 0 else { return 0 }
            return (sectionHeader + pinHeaderSpacing + CGFloat(rows) * pinRow
                    + CGFloat(max(0, rows - 1)) * pinSeparator
                    + (hasMoreLine ? moreLine : 0) + pinBottom).rounded(.up)
        }

        /// `room` 放得下的最多列數；一列都放不下也留區標與那一行。
        fileprivate static func fitting(_ count: Int, into room: CGFloat) -> PinFit {
            let fits = stride(from: count, through: 0, by: -1).lazy
                .map { PinFit(rows: $0, hidden: count - $0) }
                .first { $0.height <= room }
            return fits ?? PinFit(rows: 0, hidden: count)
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

    /// 整份清單：釘選、兩區、摘要列、展開的精簡列。
    public struct Lists: Equatable, Sendable {
        /// 釘選的個數（每列一樣高，所以不需要形狀）。
        public let pinned: Int
        public let needsYou: Block
        public let running: Block
        /// 展開的精簡列（可以看或閒置，看 `expanded`）；沒有展開就是 `.none`。
        public let list: Block
        /// 摘要列高；那一列沒有東西可寫就是 0。
        public let summary: CGFloat
        /// 目前展開哪一區。指到空的那一區時已經改成 `.nothing`。
        public let expanded: Expansion
        /// 過渡（06 拿掉）：現在畫面的排法 —— 執行中不縮成一行、展開不保兩列。
        fileprivate let legacy: Bool

        /// 過渡（06 拿掉）：App 目前讀的名字。
        public var idle: Block { list }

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

        public var natural: CGFloat {
            PinFit(rows: pinned, hidden: 0).height + mainViewport + summary + list.natural
        }

        /// 版面給了整份清單 `available` 這麼高時，每一區多高。
        ///
        /// 高度不夠時由先讓到後讓：展開的精簡列（6 → 2 列）→ 執行中（3 → 1 列）→ 「需要你」
        /// （到第一張完整卡片）→ 執行中縮成一行 → 釘選（從後面收）→ 「需要你」的第一張卡片
        /// （區標與「還有 N 個」永遠在）。
        ///
        /// 第一張卡片比一般的高（agent 很多）時，它不擠掉釘選：釘選只讓到它露得出 `minPeek`
        /// 那一截（可以捲），不要求整張完整。
        ///
        /// 例外：使用者展開的那一區至少露 `expandedFloorRows` 列，不夠的先向「需要你」拿
        /// （它可以退到區標加「還有 N 個」），再不夠才收釘選。
        ///
        /// 第一列放不下整列就退到一截：高到放不下的（agent 很多）保底 `minPeek`，剩得更少就
        /// 只露到名稱（`namePeek`）。執行中連名稱都露不出來就縮成一行，不留捲不到的列。
        public func fitted(into available: CGFloat) -> Plan {
            // 有釘選時只用整點：半點的可用高度會讓高卡片靠 `slack` 整列收進去，總高多半點、
            // 剛好又放得下多一列釘選，拿總高再分一次就不是同一個結果。
            let height = pinned > 0 ? (available + 0.001).rounded(.down) : available
            let room = height - summary - gap
            // 執行中最矮是一行（過渡的舊排法沒有這一行）。
            let line = legacy || running.rowBottoms.isEmpty ? 0 : runningLine
            let openRunning = !legacy && expanded == .running
            // 展開那一區要留的高度；沒展開的是 0。
            let runOpen = openRunning ? running.showing(expandedFloorRows) : 0
            let listOpen = legacy ? 0 : list.showing(expandedFloorRows)
            // 釘選拿走「需要你」與執行中要先保的之外的。「需要你」保第一張卡片，最多保到一張
            // 一般卡片的高度；有展開時只保到區標。
            let firstCard = min(needsYou.showing(1), needsYou.header + Self.peekedCard)
            let needsKept = expanded == .nothing ? firstCard : needsYou.minimum
            let pins = PinFit.fitting(pinned,
                                      into: room - needsKept - max(line, runOpen) - listOpen)
            let lists = room - pins.height

            // 展開的精簡列放不下兩列就拿剩得出的，至少是它那一行「還有 N 個」。
            let listKept = max(list.minimum, min(listOpen, lists - needsYou.minimum - line))
            let runFloor: CGFloat
            if openRunning {
                runFloor = min(runOpen, lists - needsYou.minimum)
            } else {
                let runRoom = lists - needsYou.showing(1) - listKept
                let firstRow = running.showing(1)
                runFloor = min(firstRow <= runRoom + slack ? firstRow
                               : running.header + minPeek + moreLine, runRoom)
            }
            // 用收過的高度去扣：保底收不出東西的時候，那段高度還給「需要你」。
            let kept = runningFit(into: runFloor)

            let reserved: CGFloat
            if legacy {
                let floor = min(list.showing(expandedFloorRows),
                                lists - needsYou.showing(1) - kept.total)
                reserved = running.showsNothing(kept) ? list.minimum : max(list.minimum, floor)
            } else {
                reserved = listKept
            }
            let upper = lists - reserved

            var needsRoom = upper - kept.total
            // 執行中已經是一行，代表「需要你」早就收到第一張了：縮出來的那一點不讓它長回兩張。
            if kept == Self.runningAsLine { needsRoom = min(needsRoom, needsYou.showing(1)) }
            let needs = needsYou.fitted(into: needsRoom)
            let run = runningFit(into: upper - needs.total)
            let isLine = run == Self.runningAsLine
            // 上面有哪一區一列都沒露出時，精簡列只拿它保住的那些。
            let starved = needsYou.showsNothing(needs) || running.showsNothing(run) || isLine
            let listFit = list.fitted(into: starved ? (legacy ? list.minimum : reserved)
                                      : lists - needs.total - run.total)
            return Plan(pins: pins, needsYou: needs, running: run, runningIsLine: isLine,
                        expanded: expanded, list: listFit, gap: gap, summary: summary)
        }

        /// 一張一般卡片露出來的高度，加下面那一行「還有 N 個」。
        private static let peekedCard = minPeek + moreLine

        /// 縮成一行的執行中。有列的 `Fit` 捲動區一定大於 0，不會跟它相等。
        private static let runningAsLine = Fit(header: runningLine, scroll: 0, hasMoreLine: false)

        /// 執行中分到 `height`：一列都露不出來就縮成一行。
        private func runningFit(into height: CGFloat) -> Fit {
            let fit = running.fitted(into: height)
            return !legacy && running.showsNothing(fit) ? Self.runningAsLine : fit
        }
    }

    /// `Lists.fitted` 的結果。
    public struct Plan: Equatable, Sendable {
        public let pins: PinFit
        public let needsYou: Fit
        public let running: Fit
        /// 執行中畫成一行「執行中 N　展開 ▸」（`running` 只有那一行的高，沒有捲動區）。
        public let runningIsLine: Bool
        /// 展開的是哪一區。
        public let expanded: Expansion
        /// 展開的精簡列（不含摘要列）；`expanded` 不是可以看或閒置時是 0。
        public let list: Fit
        public let gap: CGFloat
        public let summary: CGFloat

        /// 過渡（06 拿掉）：App 目前讀的名字。
        public var idle: Fit { list }

        public var total: CGFloat {
            pins.height + needsYou.total + gap + running.total + summary + list.total
        }
    }

    public static func rowHeight(_ row: RowShape) -> CGFloat {
        rowPadding + rowHeader
            + (row.hasNeedLine ? needLine : 0)
            + (row.hasContextLine ? contextLine : 0)
            + CGFloat(row.detailLines + (row.hasTicketLine ? 1 : 0)) * detailLine
    }

    /// 「需要你」的列全部露出（它取代了原本釘住的橫幅），執行中露出前三列，其餘捲動。
    /// 螢幕裝不下時的分配在 `Lists.fitted`。
    public static func lists(pinned: Int, needsYou: [RowShape], running: [RowShape],
                             lookCount: Int, idleCount: Int, expanded: Expansion) -> Lists {
        let listRows = switch expanded {
        case .look:              lookCount
        case .idle:              idleCount
        case .nothing, .running: 0
        }
        let open = (expanded == .running ? !running.isEmpty : listRows > 0) ? expanded : .nothing
        return lists(pinned: pinned, needsYou: needsYou, running: running,
                     list: idleList(rows: listRows),
                     summary: lookCount + idleCount > 0 ? combinedLine : 0,
                     expanded: open, legacy: false)
    }

    /// 過渡（06 拿掉）：現在畫面的排法。
    public static func lists(needsYou: [RowShape], running: [RowShape],
                             idleCount: Int, idleExpanded: Bool) -> Lists {
        lists(pinned: 0, needsYou: needsYou, running: running,
              list: idleExpanded ? idleList(rows: idleCount) : .none,
              summary: idleCount > 0 ? idleSummary : 0,
              expanded: idleExpanded && idleCount > 0 ? .idle : .nothing, legacy: true)
    }

    private static func lists(pinned: Int, needsYou: [RowShape], running: [RowShape],
                              list: Block, summary: CGFloat, expanded: Expansion,
                              legacy: Bool) -> Lists {
        // 上半最下面的那一區才留底部間距。
        Lists(pinned: pinned,
              needsYou: section(needsYou, shown: needsYou.count,
                                padding: running.isEmpty ? bottomPadding : 0),
              running: section(running, shown: min(running.count, visibleRunningRows),
                               padding: bottomPadding),
              list: list, summary: summary, expanded: expanded, legacy: legacy)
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
