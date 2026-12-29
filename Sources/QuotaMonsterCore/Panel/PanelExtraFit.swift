import Foundation

extension PanelFit {

    /// 面板上螢幕不夠高時才收的那一段（用量段）要不要畫。
    ///
    /// 清單本來就能捲動，所以不要求一列都不必多收：畫了它之後清單照
    /// `PanelListLayout.Lists.fitted` 分高度，下面幾條都守得住就畫 ——
    /// 釘選一個都不收；「需要你」露得出第一張（高到放不下整張的，露出 `minPeek` 那一截也算）；
    /// 「執行中」沒有縮成一行；使用者展開的那一區露得出 `expandedFloorRows` 列
    /// （本來就更少的話是全部）。清單收到最矮還是裝不下也不畫。
    ///
    /// 只看輸入，不拿畫出來的高度回頭當輸入 —— 收掉之後面板變矮，再問一次答案還是收掉。
    ///
    /// - Parameters:
    ///   - optional: 這一段的高度。
    ///   - top: 它上面固定的高度。
    ///   - block: 清單那一塊不受限時想要的高度，含清單以外的字行（區標、讀不到的電腦）。
    ///   - lists: 那一塊裡的清單；`block - lists.natural` 就是那些字行。
    ///   - available: nil ＝ 不知道上限，照畫。
    public static func drawsOptional(_ optional: CGFloat, top: CGFloat, block: CGFloat,
                                     lists: PanelListLayout.Lists,
                                     into available: CGFloat?) -> Bool {
        guard let available else { return true }
        // 版面分高度時的浮點零頭。
        let slack: CGFloat = 0.5
        let room = available - top - optional - (block - lists.natural)
        let plan = lists.fitted(into: room)
        guard plan.total <= room + slack, plan.pins.hidden == 0, !plan.runningIsLine
        else { return false }
        if let first = lists.needsYou.rowBottoms.first,
           plan.needsYou.scroll < min(first, PanelListLayout.minPeek) - slack {
            return false
        }
        let open: (block: PanelListLayout.Block, fit: PanelListLayout.Fit)? =
            switch plan.expanded {
            case .nothing:     nil
            case .running:     (lists.running, plan.running)
            case .look, .idle: (lists.list, plan.list)
            }
        guard let open else { return true }
        let count = open.block.rowBottoms.count
        let shown = count - open.block.hiddenRows(offset: 0, visible: open.fit.scroll)
        return shown >= min(count, PanelListLayout.expandedFloorRows)
    }
}
