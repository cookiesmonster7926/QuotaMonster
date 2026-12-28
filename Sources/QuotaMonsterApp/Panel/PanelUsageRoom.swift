import SwiftUI
import QuotaMonsterCore

/// 完整版面的三塊：上面固定的、用量段、session 清單以下（高度不夠時壓它）。
/// 排法跟 `VStack(spacing: 0)` 一樣，只多一件事：用量段畫不畫由 `PanelFit.drawsOptional` 決定。
///
/// 子視圖依序是上面三塊，一定剛好三個（沒有用量段也要佔位，高 0）。
struct PanelUsageRoom: Layout {
    /// 換一個值就重排一次（面板每打開一次加一）：畫不畫要重新回報。
    let opening: Int
    /// 第三塊裡的清單拿去分高度的同一份。
    let lists: PanelListLayout.Lists
    /// 排版時回報用量段畫不畫。沒有用量段的版面不叫。
    let placed: @MainActor @Sendable (Bool) -> Void

    private struct Plan {
        let top: CGFloat
        let section: CGFloat
        let rest: CGFloat
        let shows: Bool

        var total: CGFloat { top + (shows ? section : 0) + rest }
    }

    private func plan(width: CGFloat?, available: CGFloat?, _ subviews: Subviews) -> Plan {
        let ideal = ProposedViewSize(width: width, height: nil)
        let top = subviews[0].sizeThatFits(ideal).height
        let section = subviews[1].sizeThatFits(ideal).height
        let wanted = subviews[2].sizeThatFits(ideal).height
        let shows = section > 0
            && PanelFit.drawsOptional(section, top: top, block: wanted, lists: lists,
                                      into: available)
        let room = available.map { max(0, $0 - top - (shows ? section : 0)) }
        let rest = subviews[2].sizeThatFits(ProposedViewSize(width: width, height: room)).height
        return Plan(top: top, section: section, rest: rest, shows: shows)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews,
                      cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil }
            ?? subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        return CGSize(width: width,
                      height: plan(width: width, available: proposal.height, subviews).total)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize,
                       subviews: Subviews, cache: inout ()) {
        var fit = plan(width: bounds.width, available: bounds.height, subviews)
        // 清單收到整列，`bounds` 可能比當初問的高度矮；照矮的那個再分一次可能又少一列
        //（`CappedHeight.placeSubviews` 同一件事）。當初那個高度分出來就是這麼高的話，用它。
        if let asked = proposal.height, asked.isFinite, asked > bounds.height {
            let first = plan(width: bounds.width, available: asked, subviews)
            if abs(first.total - bounds.height) < 0.5 { fit = first }
        }
        let width = bounds.width
        var y = bounds.minY
        subviews[0].place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading,
                          proposal: ProposedViewSize(width: width, height: fit.top))
        y += fit.top
        // `Layout` 沒有「不放」這個選項；收掉時丟到畫面外（跟 `SessionListsStack` 一樣）。
        let x = fit.shows ? bounds.minX : -10_000
        subviews[1].place(at: CGPoint(x: x, y: y), anchor: .topLeading,
                          proposal: ProposedViewSize(width: width, height: fit.section))
        if fit.shows { y += fit.section }
        subviews[2].place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading,
                          proposal: ProposedViewSize(width: width, height: fit.rest))

        // 回報排到下一拍：收回報的人會改監看器的狀態，不在排版途中做。
        if fit.section > 0 {
            let (shows, placed) = (fit.shows, placed)
            DispatchQueue.main.async { MainActor.assumeIsolated { placed(shows) } }
        }
    }
}
