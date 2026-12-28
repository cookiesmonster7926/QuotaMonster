import SwiftUI
import AppKit
import QuotaMonsterCore

/// 簡易版面（使用者 2026-09-22 從三個候選裡選的「A 放大鏡」）。
///
/// 一句話：**選單列那顆標記的 6× 版，連它在有人等你時會整顆變琥珀環都照樣。**
///
/// ### 它回答哪一個問題
/// 「我還有多少額度」。完整版回答的是「每一個 session 現在怎麼了」——
/// 兩者不是同一頁的兩種皮，所以這裡**不放** session 逐列、每日圖表、分模型第三欄。
/// 例外是使用者自己釘的那幾個（沒釘就不畫）。
///
/// ### ⚠️ 有人在等你的時候，兩條額度弧會消失
/// 那不是這個檔案的設計，是 `GlyphRenderer` 今天的行為：`isAlerting` 時直接分流到
/// `drawAlert`，`drawGauges` 完全不跑。**這是這個版面願意付的代價** ——
/// 那一刻額度資訊由右邊兩個數字承擔（它們不受影響）。
/// ⚠️ **不要補救。** 要補救就得在 App 層合成一個 `blockedSessions: 0` 的假狀態，
/// 那是規矩 4（決策只能放 Core），也會打破「琥珀與丁香紫在型別上不可同時出現」。
struct SimplePanelBody: View {

    @Bindable var store: DataStore
    let onDark: Bool
    /// 與完整版面的三區同一份，兩頁的數字才對得上。
    let counts: PanelSections
    /// 大欄是哪個帳號，與完整版面同一份。
    let listState: PanelListState
    /// 釘選與被拒絕的原因，與完整版面同一份（`SessionListModel`）。
    let pins: [PinEntry]
    let refusal: PinRefusal?
    /// 按了圖釘或「先放著」。沒有預設值：漏接的話按鈕是死的。
    let act: (PinAction) -> Void
    let select: (String) -> Void

    /// 標記畫多大。⚠️ 這是版面常數不是門檻 —— 它唯一的影響是好不好看。
    private static let glyphSide: CGFloat = 132

    var body: some View {
        let accounts = store.accountQuota(listState)
        let reading = accounts.map { $0.featured.snapshot } ?? store.usage
        let freshness = accounts?.headerText(
            now: store.lastRefresh, statusLinePayloadCount: store.statusLinePayloadCount)
            ?? freshnessText
        return VStack(spacing: 0) {
            // 兩個以上帳號時名稱自己佔一列，新鮮度跟它同一列。
            if let accounts, accounts.isMulti {
                HStack(spacing: 8) {
                    AccountHeading(name: accounts.featured.name)
                    Text(freshness).font(.system(size: 10)).foregroundStyle(.tertiary).fixedSize()
                }
                .padding(.horizontal, 16).padding(.top, 14)
            }
            HStack(alignment: .center, spacing: 16) {
                // 標記畫大欄那個帳號的額度，跟右邊的數字同一份；沒有帳號資料時照舊。
                BigGlyph(state: accounts.map { store.glyph(for: $0.featured.snapshot) }
                            ?? store.glyph,
                         side: Self.glyphSide,
                         ink: onDark ? .white : .black)
                VStack(alignment: .leading, spacing: 12) {
                    if let accounts {
                        accountReadouts(accounts)
                    } else {
                        singleReadouts
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.top, accounts?.isMulti == true ? 4 : 14).padding(.bottom, 12)
            // ⚠️ 新鮮度掛成 overlay，**不佔版面高度**。
            // 原本它自己一整列（約 24pt），而那一列只有右邊約 40pt 有字 ——
            // 那才是「圖示下方那塊空白」裡唯一真的被浪費掉的部分。
            // ⚠️ 也**不可以**塞進 `readout` 裡：那整個掛著
            // `.opacity(freshness == .expired ? 0.5 : 1)`，
            // 於是「讀數已過期」這五個字會剛好在它成立的那一刻被調暗。
            .overlay(alignment: .topTrailing) {
                if accounts?.isMulti != true {
                    Text(freshness).font(.system(size: 10)).foregroundStyle(.tertiary)
                        .padding(.trailing, 16).padding(.top, 14)
                }
            }

            if let accounts, accounts.isMulti {
                VStack(spacing: 9) {
                    AccountLines(accounts: accounts.others, now: store.lastRefresh,
                                 thresholds: store.quotaThresholds, onDark: onDark, select: select)
                }
                .padding(.horizontal, 16).padding(.bottom, 10)
            }

            if let accounts, store.preferences.usageReportOn, let failure = accounts.featured.failure,
               accounts.featured.snapshot == nil {
                AccountFailureNote(failure: failure)
                    .padding(.horizontal, 16).padding(.bottom, 10)
            }

            // 沒裝 tee 的話，這一頁也要說得出原因 —— 判斷在 Core，這裡只畫。
            if let hint = UsageSourceCaption.setupHint(
                usage: reading, source: store.usageSource,
                statusLinePayloadCount: store.statusLinePayloadCount,
                installCommand: store.installCommand,
                usageReportOn: store.preferences.usageReportOn,
                hasRowReading: accounts?.hasRowReading ?? false) {
                Text(hint)
                    .font(.system(size: 9.5)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(.horizontal, 16).padding(.bottom, 10)
            }

            Divider().opacity(0.5)
            activity
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16).padding(.vertical, 11)

            // 釘選在 session 數字下面。沒有釘選時這裡什麼都沒有。
            if !pins.isEmpty {
                Divider().opacity(0.5)
                SimplePinnedBlock(entries: pins, refusal: refusal, now: store.lastRefresh,
                                  contextThresholds: store.contextThresholds, act: act)
                    // ⚠️ 不可以拿掉。沒有它，有釘選時上面的讀數欄會分不到理想高度、被壓扁
                    // （註腳的 `minimumScaleFactor` 讓它縮得下去）。要讓的是釘選區。
                    .layoutPriority(-1)
            }
            // 讀不到的電腦，與完整版面同一份。沒事時什麼都不畫、不佔高度。
            MachineLines(lines: MachineLine.lines(store.machineBoard, herdr: store.remoteView))
        }
    }

    /// 大欄那個帳號的兩個總量是大讀數；分模型的列在底下各一行小的 ——
    /// 大欄可能就是因為那一列最高才被選中，不畫就看不出原因。
    @ViewBuilder
    private func accountReadouts(_ accounts: AccountQuota) -> some View {
        let totals = accounts.gauges(now: store.lastRefresh, samples: store.recentSamples)
            .filter { $0.kind == .fiveHour || $0.kind == .sevenDay }
        ForEach(Array(totals.enumerated()), id: \.offset) { index, gauge in
            if index > 0 {
                Rectangle().fill(.quaternary).frame(height: 0.5)
            }
            let tier = gauge.dimmed ? nil : gauge.percent.map {
                QuotaTier.forUsed(percent: $0, thresholds: store.quotaThresholds)
            }
            // 5 小時的註腳帶投射；7 天這一頁只寫倒數。
            readout("\(gauge.title) · 已用", gauge.percent, tier,
                    caption: gauge.kind == .fiveHour ? gauge.caption
                        : resetText(resetsAt: accounts.featured.drawnRows
                            .first { $0.kind == gauge.kind }?.resetsAt),
                    dimmed: gauge.dimmed)
                .help(gauge.kind == .fiveHour ? gauge.help : "")
        }
        let scoped = accounts.scopedReadings(now: store.lastRefresh)
        if !scoped.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(scoped.enumerated()), id: \.offset) { _, reading in
                    ScopedReadingLine(reading: reading, thresholds: store.quotaThresholds,
                                      onDark: onDark)
                }
            }
        }
    }

    /// 還沒有帳號資料時的讀數。
    @ViewBuilder private var singleReadouts: some View {
                    // ⚠️ `.help()` 不是裝飾，是那個箭頭的**付款方式**。
                    // `OutlookCaption.arrow` 讓「持平」與「資料不夠」都畫成空字串，
                    // 而它自己的檔頭寫著「說不出最近節奏時要**講出來**，不是安靜地省略」——
                    // 完整面板用 `.help(evidence)` 付這筆錢（PanelView）。
                    // 〔code review 2026-09-23〕簡易頁把箭頭搬過來了卻沒搬這個出口，
                    // 於是 `BurnRefusal` 那八種具名拒絕在這一頁全部到不了畫面。
                    // 成本 0pt。
                    // ⚠️ 畫哪幾格、哪一格在上面由 `QuotaBoard`（Core）決定。
                    let board = store.quotaBoard
                    ForEach(board.columns, id: \.self) { column in
                        if column != board.primary {
                            Rectangle().fill(.quaternary).frame(height: 0.5)
                        }
                        switch column {
                        case .fiveHour:
                            readout("5 小時視窗 · 已用", store.usage?.fiveHour?.percent,
                                    store.glyph.fiveHourTier, caption: fiveHourCaption,
                                    dimmed: store.usage?.freshness == .expired)
                                .help(OutlookCaption.evidence(store.fiveHourOutlook))
                        case .sevenDay:
                            readout("7 天 · 全模型 · 已用", store.usage?.sevenDay?.percent,
                                    store.glyph.sevenDayTier,
                                    caption: resetText(resetsAt: store.usage?.sevenDay?.resetsAt),
                                    dimmed: store.usage?.freshness == .expired)
                        }
                    }
    }

    // ── 讀數 ───────────────────────────────────────────────────

    /// ⚠️ **數字印的是「已用」**，與 `PanelView.cell` 同一個 `w.percent`、
    /// 同一套語彙（規矩 43）。而弧畫的是**剩餘** —— 這裡刻意**不加圖例**解釋這件事：
    /// 一個號稱「基礎資訊就好」的頁面，唯一的新文案不該是在解釋主角圖為什麼不能直接讀。
    /// 所以標籤上寫「已用」兩個字，讓數字自己說清楚它是哪一個方向。
    ///
    /// ⚠️ **顏色取自 tier、值取自 usage，兩者必須分開。**
    /// `tier(of:)` 在 `freshness == .expired` 時回 nil，而 `usage.fiveHour.percent` 還在 ——
    /// 過期時是「數字照印、不上色、整區 `opacity(0.5)`」（＝完整面板今天的行為），
    /// **不是畫「—」**。「—」只保留給 usage 真的沒有那個窗口。
    /// 那是規矩 1 的兩層：看到它但它舊了 ≠ 整個沒看到它。
    private func readout(_ title: String, _ percent: Int?, _ tier: QuotaTier?,
                         caption: String, dimmed: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(percent.map { "\($0)" } ?? "—")
                    .font(.system(size: 34, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(tier.map { Color(QuotaPalette.nsColor($0, onDark: onDark)) }
                                     ?? Color.primary)
                if percent != nil {
                    Text("%").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                }
            }
            Text(caption).font(.system(size: 10))
                .foregroundStyle(.tertiary).lineLimit(1).minimumScaleFactor(0.8)
        }
        .opacity(dimmed ? 0.5 : 1)
    }

    // ── session 的「另一種形式」───────────────────────────────

    /// ⚠️ **修飾語換載體，但不可以消失。**
    /// 完整面板用 `SessionRow` 那顆 `opacity(0.45)` 的點說「這隻 agent 是推定的」；
    /// 這一頁沒有那顆點，所以改用文字 —— 措辭逐字沿用 `Dump.swift` 的
    /// 「（其中 N 隻是由 transcript 活動推定的）」。
    /// 一個把「推定」悄悄變成斷言的簡易頁，比沒有簡易頁更糟。
    private var activity: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(sessionLine).font(.system(size: 13, weight: .medium))
            Text(agentLine).font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }

    private var sessionLine: String { PanelCaption.simpleLine(counts) }

    private var agentLine: String {
        let total = store.runningAgents
        guard total > 0 else { return "沒有 agent 在跑" }
        let likely = store.trees.values.reduce(0) { $0 + $1.likelyRunningAgentCount }
        return likely > 0
            ? "\(total) 隻 agent 在跑（其中 \(likely) 隻是由 transcript 活動推定的）"
            : "\(total) 隻 agent 在跑"
    }

    // ── 小工具 ─────────────────────────────────────────────────

    /// 5 小時那一欄的註腳：倒數 ＋ **投射**。
    ///
    /// ⚠️ 這是簡易頁原本丟掉的東西裡最值錢的一個：這一頁說得出「用掉多少」，
    /// 說不出「燒多快」。而它**不需要那塊空白** —— 它是那個數字的投影，
    /// 接在那個數字的註腳後面才對；放到左邊去等於把投影和被投影的數字拆到兩欄。
    /// 字串由 Core 組（`OutlookCaption`，投射說不出話時一個位元組不差地退回倒數）。
    /// 展望與完整版面讀同一個（`DataStore.fiveHourOutlook`），`.help()` 也吃它。
    private var fiveHourCaption: String {
        OutlookCaption.fiveHour(resetText: resetText(resetsAt: store.usage?.fiveHour?.resetsAt),
                                outlook: store.fiveHourOutlook)
    }

    private var freshnessText: String {
        guard let u = store.usage else { return "沒有讀數" }
        switch u.freshness {
        case .live:          return "剛更新"
        case .aging(let m):  return "\(m) 分鐘前"
        case .expired:       return "讀數已過期"
        }
    }

    /// ⚠️ 措辭在 Core（`ResetCaption`），**這裡不可以再寫一份**。
    /// 〔code review 2026-09-23〕這裡原本是自己寫的第二份，三個方向都漂了：
    /// 「重置時間已過」不在 `OutlookCaption` 記載的契約集合裡（於是耗盡那一格
    /// 的「N 後恢復」會消失）、`mins > 0` 把「還剩 30 秒」講成「已經過了」、
    /// 時鐘與完整面板不同所以同一個倒數差一分鐘。
    private func resetText(resetsAt: Date?) -> String {
        ResetCaption.countdown(resetsAt: resetsAt, now: store.lastRefresh)
    }
}

/// 放大的選單列標記。
///
/// ### ⚠️ 一定要包一層新的 `NSImage` 重畫，不可以 `Image(nsImage:).resizable()`
/// 〔實測 2026-09-22〕在 `ImageRenderer(scale: 2)`、132pt 目標下沿中線掃描：
/// `.resizable()` 有 **24 個過渡像素**（邊緣糊掉），包裝重畫是 **0 個**。
///
/// 更嚴重的是顏色：來源若 `isTemplate == true`，SwiftUI 會用 `foregroundStyle`
/// 把兩條弧的顏色**整個吃掉**（實測紅／藍變成一片單色）。
/// 而 `GlyphState.usesTemplateRendering` 在「沒有讀數／過期」時正好是 true ——
/// **這個陷阱剛好落在最需要誠實的那一格**。包裝之後 `isTemplate == false`，顏色原封不動。
///
/// ⚠️ 也不可以改用 `IconRenderer`。它畫的是 app 圖示：`innerLitFraction` 寫死、
/// 永遠畫一隻 agent、用自己的 hex 三元組而不是 `QuotaPalette`，檔頭自己寫著
/// 「不是某個當下的讀數」。拿它當主角＝在使用者找真讀數的地方畫一個很像真的假讀數。
struct BigGlyph: View {
    let state: GlyphState
    let side: CGFloat
    let ink: NSColor

    var body: some View {
        Image(nsImage: enlarged).frame(width: side, height: side)
    }

    /// 出貨的那顆 renderer，畫進一個大的畫布。**不是第二份畫法。**
    var enlarged: NSImage {
        let source = GlyphRenderer.image(for: state, ink: ink)
        return NSImage(size: NSSize(width: side, height: side), flipped: false) { r in
            source.draw(in: r)
            return true
        }
    }
}
