import Foundation

extension PanelFit {

    /// 面板上「放得下才畫」的那一段（用量段）要不要畫。
    ///
    /// 放得下 ＝ 其他各段照**理想高度**（session 清單是不受限時想要的高）加上這一段，不超過可用高度：
    /// 加了它，釘選與清單一列都不必多收。只看輸入，不拿畫出來的高度回頭當輸入 ——
    /// 收掉之後面板變矮，再問一次答案還是收掉，不會來回跳。
    ///
    /// - Parameter available: nil ＝ 不知道上限，照畫。
    public static func drawsOptional(_ optional: CGFloat, with others: [CGFloat],
                                     into available: CGFloat?) -> Bool {
        guard let available else { return true }
        // 版面分高度時的浮點零頭。
        return others.reduce(optional, +) <= available + 0.5
    }
}
