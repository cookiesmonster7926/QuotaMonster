import SwiftUI
import QuotaMonsterCore

/// session 清單：需要你、執行中、閒置摘要列、展開的閒置列。歸哪一區由 `PanelSections` 決定，
/// 螢幕裝不下時每一區多高由 `PanelListLayout.Lists.fitted` 決定 —— 這裡只畫。
struct SessionLists: View {
    let model: SessionListModel
    let now: Date
    let contextThresholds: ContextThresholds
    var offscreen = false
    var toggleIdle: () -> Void = {}

    var body: some View {
        let lists = model.lists
        let summary = model.sections.idleSummary
        // ⚠️ 一定要剛好四個子視圖（沒有內容的也要佔位），`SessionListsStack` 照順序認。
        SessionListsStack(lists: lists) {
            VStack(spacing: 0) { section(.needsYou, lists.needsYou) }
            VStack(spacing: 0) { section(.running, lists.running) }
            // 摘要列在捲動區**外面**：上面再多，它都看得到、按得到。
            VStack(spacing: 0) {
                if summary.total > 0 {
                    IdleSummaryRow(summary: summary, expanded: model.idleExpanded,
                                   toggle: toggleIdle)
                }
            }
            VStack(spacing: 0) {
                if !lists.idle.rowBottoms.isEmpty {
                    ListViewport(block: lists.idle, offscreen: offscreen) {
                        IdleRowsContent(model: model, now: now)
                    }
                }
            }
        }
    }

    /// 一區：區標釘住，只有列捲動。
    @ViewBuilder
    private func section(_ kind: MainSection.Kind, _ block: PanelListLayout.Block) -> some View {
        if !block.rowBottoms.isEmpty {
            let section = MainSection(kind: kind, model: model)
            SectionHeader(section: section)
            ListViewport(block: block, offscreen: offscreen) {
                SectionRows(section: section, padding: block.padding, now: now,
                            contextThresholds: contextThresholds)
            }
        }
    }
}

/// 上面的兩區與閒置區誰先拿到高度。
struct SessionListsStack: Layout {
    let lists: PanelListLayout.Lists

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews,
                      cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil }
            ?? subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        return CGSize(width: width,
                      height: lists.fitted(into: proposal.height ?? lists.natural).total)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize,
                       subviews: Subviews, cache: inout ()) {
        // ⚠️ 拿到的是 `sizeThatFits` 回報的高度；同一個高度再分一次結果不變（Core 有測試）。
        let plan = lists.fitted(into: bounds.height)
        let heights = [plan.needsYou.total, plan.running.total, plan.summary, plan.idle.total]
        var y = bounds.minY
        for (index, pair) in zip(subviews, heights).enumerated() {
            if index == 1 { y += plan.gap }
            pair.0.place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading,
                         proposal: ProposedViewSize(width: bounds.width, height: pair.1))
            y += pair.1
        }
    }
}

/// 「需要你」或「執行中」畫什麼。
struct MainSection {
    enum Kind: CaseIterable { case needsYou, running }

    let title: String
    let tint: Color
    let note: String?
    let items: [PanelRow]

    @MainActor
    init(kind: Kind, model: SessionListModel) {
        switch kind {
        case .needsYou:
            title = PanelCaption.combinedTitle(model.sections)
            tint = .orange
            note = model.newlyAppeared
            items = model.rows(in: model.sections.needsYou + model.sections.look)
        case .running:
            title = PanelCaption.running
            tint = .secondary
            note = nil
            items = model.rows(in: model.sections.running)
        }
    }
}

/// 「需要你 2」「執行中 3」那一行。
struct SectionHeader: View {
    let section: MainSection

    var body: some View {
        HStack(spacing: 5) {
            Text(section.title).font(.system(size: 10, weight: .semibold))
                .foregroundStyle(section.tint)
            Text("\(section.items.count)")
                .font(.system(size: 10, weight: .semibold)).monospacedDigit()
                .foregroundStyle(section.tint)
            if let note = section.note { NewlyAppearedNote(text: note) }
            Spacer()
        }
        .padding(.horizontal, 14)
        .frame(height: PanelListLayout.sectionHeader)
    }
}

/// 一區的列（捲動的那一塊）。
struct SectionRows: View {
    let section: MainSection
    let padding: CGFloat
    let now: Date
    let contextThresholds: ContextThresholds

    var body: some View {
        VStack(spacing: PanelListLayout.spacing) {
            ForEach(section.items, id: \.id) { row in
                switch row {
                case .local(let item):
                    SessionRow(session: item.session,
                               title: item.title,
                               tree: item.tree,
                               context: item.context,
                               finish: item.finish,
                               headline: item.headline,
                               origin: item.origin,
                               account: item.account,
                               machine: item.machine,
                               now: now,
                               contextThresholds: contextThresholds)
                case .remote(let item):
                    RemoteSessionRowView(item: item)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, PanelListLayout.spacing)
        .padding(.bottom, padding)
    }
}

/// 「需要你」與「執行中」整份攤開，不捲也不壓。只給 `--render-panel` 的整份清單圖與高度測試；
/// 區標與列跟出貨的面板（`SessionLists`）是同一組 view。
struct MainSectionsContent: View {
    let model: SessionListModel
    let now: Date
    let contextThresholds: ContextThresholds

    var body: some View {
        let lists = model.lists
        VStack(spacing: PanelListLayout.spacing) {
            ForEach(MainSection.Kind.allCases, id: \.self) { kind in
                let block = kind == .needsYou ? lists.needsYou : lists.running
                if !block.rowBottoms.isEmpty {
                    VStack(spacing: 0) {
                        SectionHeader(section: MainSection(kind: kind, model: model))
                        SectionRows(section: MainSection(kind: kind, model: model),
                                    padding: block.padding, now: now,
                                    contextThresholds: contextThresholds)
                    }
                }
            }
        }
    }
}

/// 「＋N 個剛出現」。次要色：它是在解釋數字，不是另一件要你做的事。
struct NewlyAppearedNote: View {
    let text: String

    var body: some View {
        Text(text).font(.system(size: 9.5)).foregroundStyle(.secondary).lineLimit(1)
    }
}

/// 「閒置 N …… 展開 ▸」那一列。整列都按得到。
struct IdleSummaryRow: View {
    let summary: PanelSections.IdleSummary
    let expanded: Bool
    let toggle: () -> Void

    var body: some View {
        // ⚠️ `Button`，不可以是 `DisclosureGroup`／`Menu` —— 離屏渲染要畫得出來。
        Button(action: toggle) {
            HStack(spacing: 6) {
                Text(PanelCaption.idle).font(.system(size: 10, weight: .semibold))
                Text("\(summary.total)")
                    .font(.system(size: 10, weight: .semibold)).monospacedDigit()
                if let stale = PanelCaption.stale(summary) {
                    Text(stale).font(.system(size: 10)).foregroundStyle(.tertiary)
                }
                Spacer(minLength: 4)
                Text(expanded ? "收合 ▾" : "展開 ▸").font(.system(size: 10))
            }
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 14)
            .frame(height: PanelListLayout.idleSummary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// 閒置展開後的精簡列。
struct IdleRowsContent: View {
    let model: SessionListModel
    let now: Date

    var body: some View {
        VStack(spacing: PanelListLayout.compactSpacing) {
            ForEach(model.rows(in: model.sections.idle), id: \.id) { row in
                switch row {
                case .local(let item):  CompactSessionRow(item: item, now: now)
                case .remote(let item): CompactRemoteRow(item: item)
                }
            }
        }
        .padding(.horizontal, 12).padding(.bottom, PanelListLayout.bottomPadding)
    }
}

/// 一列一行：狀態、名稱、專案、來源、閒置多久。不畫 ctx 條與 agent 區。
struct CompactSessionRow: View {
    let item: SessionListItem
    let now: Date

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 7) {
            ZStack {
                if let finish = item.finish {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(SignalPalette.color(
                            FinishGlow.at(finishedAt: finish.finishedAt, now: now),
                            onDark: scheme == .dark))
                } else {
                    Circle().fill(Color.secondary.opacity(0.5)).frame(width: 6, height: 6)
                }
            }
            .frame(width: 10, height: 10)
            Text(item.title)
                .font(.system(size: 11)).lineLimit(1).truncationMode(.tail).layoutPriority(2)
            RowProject(name: item.session.project, size: 9.5,
                       droppable: item.account != nil || item.machine != nil)
            OriginBadge(origin: item.origin)
            if let machine = item.machine { MachineBadge(name: machine) }
            if let account = item.account { AccountBadge(name: account) }
            Spacer(minLength: 4)
            Text(PanelCaption.idleAge(item.idleSeconds))
                .font(.system(size: 9.5, design: .monospaced)).monospacedDigit()
                .foregroundStyle(.tertiary)
                .fixedSize()
        }
        .padding(.horizontal, 9)
        .frame(height: PanelListLayout.compactRow)
    }
}

/// 來源短標。沒有短標（一般終端機、不知道）就不畫。
struct OriginBadge: View {
    let origin: SessionOrigin

    var body: some View {
        if !origin.shortLabel.isEmpty {
            Text(origin.shortLabel)
                .font(.system(size: 8.5, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 5).padding(.vertical, 1)
                .background(Capsule().fill(.quaternary))
                .fixedSize()
                .layoutPriority(1)
        }
    }
}

/// 列上的專案名。有帳號標的列放不下時，專案名整個不畫（截成「d…o」比沒有更糟），
/// 標題永遠最先拿到寬度。
struct RowProject: View {
    let name: String
    let size: CGFloat
    let droppable: Bool

    var body: some View {
        if droppable {
            DroppedWhenNarrow(min: 44) { text }
        } else {
            text
        }
    }

    private var text: some View {
        Text(name)
            .font(.system(size: size, design: .monospaced))
            .foregroundStyle(.secondary)
            .lineLimit(1).truncationMode(.middle)
    }
}

/// 帳號短標：外框，跟實心膠囊的來源標分得開。
struct AccountBadge: View {
    let name: String

    var body: some View {
        ClampedWidth(min: 30, max: 76) {
            Text(name)
                .font(.system(size: 8.5, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle)
                .padding(.horizontal, 5).padding(.vertical, 1)
                .overlay(Capsule().strokeBorder(.tertiary, lineWidth: 0.8))
        }
        .layoutPriority(1)
    }
}

/// 寬度夾在 `min`…`max` 之間（內容本來就比 `min` 窄時用內容的寬度）。
struct ClampedWidth: Layout {
    let min: CGFloat
    let max: CGFloat

    private func width(_ proposal: ProposedViewSize, ideal: CGFloat) -> CGFloat {
        let most = Swift.min(ideal, max)
        guard let offered = proposal.width else { return most }
        return Swift.max(Swift.min(ideal, min), Swift.min(offered, most))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        let ideal = view.sizeThatFits(.unspecified)
        return CGSize(width: width(proposal, ideal: ideal.width), height: ideal.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize,
                       subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                              proposal: ProposedViewSize(bounds.size))
    }
}

/// 剩下的寬度不到 `min`（也放不下整個內容）就寬度給 0。
struct DroppedWhenNarrow: Layout {
    let min: CGFloat

    private func width(_ proposal: ProposedViewSize, ideal: CGFloat) -> CGFloat {
        guard let offered = proposal.width else { return ideal }
        return offered < Swift.min(ideal, min) ? 0 : Swift.min(offered, ideal)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        let ideal = view.sizeThatFits(.unspecified)
        return CGSize(width: width(proposal, ideal: ideal.width), height: ideal.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize,
                       subviews: Subviews, cache: inout ()) {
        // `Layout` 沒有「不放」這個選項；寬度 0 時丟到畫面外。
        let x = bounds.width < 1 ? -10_000 : bounds.minX
        subviews.first?.place(at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading,
                              proposal: ProposedViewSize(bounds.size))
    }
}

/// 一區裡可以捲動的那一塊（區標在它外面）。面板碰到螢幕上限時可以壓矮，壓矮時收到整列為止，
/// 下面有看不到的列就接一行「還有 N 個在下面」（`Block.fitted`）。
///
/// `offscreen` 只給診斷與高度測試：`ImageRenderer` 把 `ScrollView` 畫成空的，所以改畫
/// 「捲在最上面時看到的那一框」—— 同一份內容、同一組高度，超出的裁掉。
struct ListViewport<Content: View>: View {
    let block: PanelListLayout.Block
    let offscreen: Bool
    @ViewBuilder let content: Content

    /// 捲了多遠。只影響「還有 N 個」的 N，不影響任何高度。
    @State private var offset: CGFloat = 0

    var body: some View {
        // ⚠️ 理想高度是 `natural`，但**可以被壓到只剩那一行字** —— 面板碰到螢幕上限
        // （`CappedHeight`）時，多出來的高度由清單吸收，其他區塊不動。
        // 曾經是 `.frame(height:)`：釘死的高度讓 SwiftUI 的**最小**高度等於整份內容，
        // popover 視窗就被撐出螢幕（〔實測〕1668pt 對可用 923pt）。
        SnappingList(block: block) {
            if offscreen {
                content
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
                    .clipped()
            } else {
                ScrollView {
                    content.onGeometryChange(for: CGFloat.self) {
                        -$0.frame(in: .named("qm-list")).minY
                    } action: {
                        offset = $0
                    }
                }
                .coordinateSpace(.named("qm-list"))
            }
        }
        // ⚠️ 用 overlay＋`GeometryReader`，不是另一個 `@State`：離屏渲染只畫一遍，
        // 靠狀態回填的字在 PNG 裡會是空的。
        .overlay {
            GeometryReader { geo in
                let fit = block.fitted(into: geo.size.height + block.header)
                if fit.hasMoreLine {
                    // 捲到底時 N 是 0：不寫字，但那一行的高度留著，版面不跳。
                    Text(PanelCaption.moreBelow(
                        block.hiddenRows(offset: offset, visible: fit.scroll)) ?? "")
                        .font(.system(size: 9.5)).foregroundStyle(.secondary)
                        .frame(width: geo.size.width, height: PanelListLayout.moreLine)
                        .offset(y: fit.scroll)
                }
            }
            .allowsHitTesting(false)
        }
    }
}

/// 版面給多高，就照 `Block.fitted` 收到整列；捲動區放在上面，下面留給那一行字。
/// 版面給的高度**不含**區標（它在外面），問 Core 時加回去。
struct SnappingList: Layout {
    let block: PanelListLayout.Block

    private func fit(_ height: CGFloat?) -> PanelListLayout.Fit {
        block.fitted(into: height.map { $0 + block.header } ?? block.natural)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews,
                      cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil }
            ?? subviews.first?.sizeThatFits(.unspecified).width ?? 0
        let fit = fit(proposal.height)
        return CGSize(width: width, height: fit.total - fit.header)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize,
                       subviews: Subviews, cache: inout ()) {
        subviews.first?.place(
            at: bounds.origin, anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: fit(bounds.height).scroll))
    }
}
