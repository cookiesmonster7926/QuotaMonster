import SwiftUI
import QuotaMonsterCore

/// session 清單：需要你、執行中、「可以看 · 閒置」那一行、展開的精簡列。歸哪一區由
/// `PanelSections` 決定，螢幕裝不下時每一區多高由 `PanelListLayout.Lists.fitted` 決定 —— 這裡只畫。
struct SessionLists: View {
    let model: SessionListModel
    let now: Date
    let contextThresholds: ContextThresholds
    var offscreen = false
    /// 按了某一區的展開／收合。沒有預設值：漏接的話那幾顆按鈕是死的。
    let toggle: (PanelListLayout.Expansion) -> Void
    /// 按了圖釘或「先放著」。同樣沒有預設值。
    let act: (PinAction) -> Void

    var body: some View {
        let lists = model.lists
        let runningCount = lists.running.rowBottoms.count
        // ⚠️ 一定要剛好六個子視圖（沒有內容的也要佔位），`SessionListsStack` 照順序認。
        SessionListsStack(lists: lists) {
            // 釘選區。
            VStack(spacing: 0) {
                if !model.pins.isEmpty {
                    PinnedSection(entries: model.pins, refusal: model.refusal, now: now,
                                  contextThresholds: contextThresholds, act: act)
                }
            }
            VStack(spacing: 0) { section(.needsYou, lists.needsYou) }
            VStack(spacing: 0) { section(.running, lists.running) }
            // 執行中的兩種畫法都給版面，它照分到的高度擺其中一個。
            VStack(spacing: 0) {
                if runningCount > 0 {
                    RunningLine(model: model, expanded: false) { toggle(.running) }
                }
            }
            // 摘要列在捲動區**外面**：上面再多，它都看得到、按得到。
            VStack(spacing: 0) {
                if lists.summary > 0 {
                    CombinedSummaryRow(model: model, expanded: lists.expanded, toggle: toggle)
                }
            }
            VStack(spacing: 0) {
                if !lists.list.rowBottoms.isEmpty {
                    ListViewport(block: lists.list, offscreen: offscreen) {
                        CompactRowsContent(model: model, area: lists.expanded, now: now, act: act)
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
            if kind == .running, model.lists.expanded == .running {
                // 展開的執行中：區標就是收合鍵。
                RunningLine(model: model, expanded: true) { toggle(.running) }
            } else {
                SectionHeader(section: section)
            }
            ListViewport(block: block, offscreen: offscreen) {
                SectionRows(section: section, padding: block.padding, now: now,
                            contextThresholds: contextThresholds, act: act)
            }
        }
    }
}

/// 版面分出來的高度交給哪一塊。子視圖依序是：釘選、需要你、執行中（列）、執行中（一行）、
/// 「可以看 · 閒置」、精簡列。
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
        let run = plan.running.total
        let heights = [plan.pins.height, plan.needsYou.total,
                       plan.runningIsLine ? nil : run, plan.runningIsLine ? run : nil,
                       plan.summary, plan.list.total]
        var y = bounds.minY
        for (index, pair) in zip(subviews, heights).enumerated() {
            // 執行中那兩格的前面才是兩區之間的間距。
            if index == 2 { y += plan.gap }
            // `Layout` 沒有「不放」這個選項；這次不用的那一格丟到畫面外。
            let x = pair.1 == nil ? -10_000 : bounds.minX
            pair.0.place(at: CGPoint(x: x, y: y), anchor: .topLeading,
                         proposal: ProposedViewSize(width: bounds.width, height: pair.1 ?? 0))
            y += pair.1 ?? 0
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
    /// 「另有 N 個在釘選區」。
    var also: String? = nil

    @MainActor
    init(kind: Kind, model: SessionListModel) {
        switch kind {
        case .needsYou:
            title = PanelCaption.needsYou
            tint = .orange
            note = model.newlyAppeared
            items = model.rows(in: model.sections.needsYou)
        case .running:
            title = PanelCaption.running
            tint = .secondary
            note = nil
            items = model.rows(in: model.sections.running)
        }
        also = PanelCaption.alsoPinned(kind == .needsYou ? .needsYou : .running,
                                       in: model.sections)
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
            if let also = section.also {
                Text(also).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                    .padding(.leading, 3)
            }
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
    let act: (PinAction) -> Void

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
                               tickets: item.tickets,
                               now: now,
                               contextThresholds: contextThresholds,
                               pinning: RowPinning(item: item, act: act))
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
    let act: (PinAction) -> Void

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
                                    contextThresholds: contextThresholds, act: act)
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

/// 「執行中 N　展開 ▸」那一行：執行中放不下列時畫它，展開後當收合鍵。整行都按得到。
struct RunningLine: View {
    let count: Int
    var also: String? = nil
    let expanded: Bool
    let toggle: () -> Void

    var body: some View {
        // ⚠️ `Button`，不可以是 `DisclosureGroup`／`Menu` —— 離屏渲染要畫得出來。
        Button(action: toggle) {
            HStack(spacing: 5) {
                Text(PanelCaption.running).font(.system(size: 10, weight: .semibold))
                Text("\(count)").font(.system(size: 10, weight: .semibold)).monospacedDigit()
                if let also { Text(also).font(.system(size: 10)).padding(.leading, 3) }
                Text(PanelCaption.expandToggle(expanded)).font(.system(size: 10))
                    .padding(.leading, 6)
                Spacer(minLength: 4)
            }
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 14)
            .frame(height: PanelListLayout.runningLine)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

extension RunningLine {
    /// 出貨的清單用這一個：列數與「另有 N 個在釘選區」都照 model。
    @MainActor
    init(model: SessionListModel, expanded: Bool, toggle: @escaping () -> Void) {
        self.init(count: model.lists.running.rowBottoms.count,
                  also: PanelCaption.alsoPinned(.running, in: model.sections),
                  expanded: expanded, toggle: toggle)
    }
}

/// 「可以看 N 展開 ▸ · 閒置 N（…）展開 ▸」那一行。兩半各是一顆按鈕；0 的那一半不寫。
struct CombinedSummaryRow: View {
    let lookCount: Int
    let idle: PanelSections.IdleSummary
    /// 目前展開哪一區：那一半寫「收合」。
    let expanded: PanelListLayout.Expansion
    /// 「另有 N 個在釘選區」。
    var lookAlso: String? = nil
    var idleAlso: String? = nil
    let toggle: (PanelListLayout.Expansion) -> Void

    var body: some View {
        Group {
            if lookAlso == nil, idleAlso == nil {
                halves(stale: true, also: false)
            } else {
                // 放不下時先丟「超過 3 天」，再丟「另有 N 個」。
                ViewThatFits(in: .horizontal) {
                    halves(stale: true, also: true)
                    halves(stale: false, also: true)
                    halves(stale: false, also: false)
                }
            }
        }
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .padding(.horizontal, 14)
        .frame(height: PanelListLayout.combinedLine)
        .overlay(alignment: .top) { Rectangle().fill(.quaternary).frame(height: 0.5) }
    }

    private func halves(stale: Bool, also: Bool) -> some View {
        HStack(spacing: 6) {
            if lookCount > 0 {
                half(.look, PanelCaption.look, lookCount, aside: nil, also: also ? lookAlso : nil)
                    .fixedSize()
            }
            if lookCount > 0, idle.total > 0 {
                Text("·").font(.system(size: 10)).foregroundStyle(.tertiary)
            }
            if idle.total > 0 {
                half(.idle, PanelCaption.idle, idle.total,
                     aside: stale ? PanelCaption.stale(idle) : nil, also: also ? idleAlso : nil)
                    .layoutPriority(1)
            }
            Spacer(minLength: 0)
        }
    }

    private func half(_ area: PanelListLayout.Expansion, _ title: String, _ count: Int,
                      aside: String?, also: String?) -> some View {
        Button { toggle(area) } label: {
            // 間距掛在各段自己身上：丟掉的那一段才不會留下一格空白。
            HStack(spacing: 0) {
                Text(title).font(.system(size: 10, weight: .semibold)).fixedSize()
                Text("\(count)").font(.system(size: 10, weight: .semibold)).monospacedDigit()
                    .fixedSize().padding(.leading, 5)
                if let aside {
                    // 窄的時候整段不畫 —— 截成「（其中 4…」比沒有更糟。
                    DroppedWhenNarrow(min: .infinity) {
                        Text(aside).font(.system(size: 10)).foregroundStyle(.tertiary)
                            .padding(.leading, 3)
                    }
                    .layoutPriority(-1)
                }
                if let also {
                    Text(also).font(.system(size: 10)).fixedSize().padding(.leading, 3)
                }
                Text(PanelCaption.expandToggle(expanded == area)).font(.system(size: 10))
                    .fixedSize().padding(.leading, 6)
            }
            .frame(height: PanelListLayout.combinedLine)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

extension CombinedSummaryRow {
    /// 出貨的清單用這一個：列數與「另有 N 個在釘選區」都照 model。
    @MainActor
    init(model: SessionListModel, expanded: PanelListLayout.Expansion,
         toggle: @escaping (PanelListLayout.Expansion) -> Void) {
        self.init(lookCount: model.sections.look.count, idle: model.sections.idleSummary,
                  expanded: expanded,
                  lookAlso: PanelCaption.alsoPinned(.look, in: model.sections),
                  idleAlso: PanelCaption.alsoPinned(.idle, in: model.sections),
                  toggle: toggle)
    }
}

/// 可以看或閒置展開後的精簡列。
struct CompactRowsContent: View {
    let model: SessionListModel
    /// `.look` 或 `.idle`。
    let area: PanelListLayout.Expansion
    let now: Date
    let act: (PinAction) -> Void

    var body: some View {
        let rows = area == .look ? model.sections.look : model.sections.idle
        VStack(spacing: PanelListLayout.compactSpacing) {
            ForEach(model.rows(in: rows), id: \.id) { row in
                switch row {
                case .local(let item):
                    let pinning = RowPinning(item: item, act: act)
                    // 「先放著」只給可以看的；閒置區的（含已經放著的）沒有。
                    CompactSessionRow(item: item, note: area == .look ? item.lookNote : nil,
                                      now: now,
                                      pinning: RowPinning(
                                        session: pinning.session,
                                        setAside: area == .look ? pinning.setAside : nil,
                                        act: act))
                case .remote(let item): CompactRemoteRow(item: item)
                }
            }
        }
        .padding(.horizontal, 12).padding(.bottom, PanelListLayout.bottomPadding)
    }
}

/// 一列一行：狀態、名稱、專案、來源、多久沒動。不畫 ctx 條與 agent 區。
struct CompactSessionRow: View {
    let item: SessionListItem
    /// 標題後面那句話（可以看的列）。nil ＝ 不畫。
    var note: String? = nil
    let now: Date
    let pinning: RowPinning
    /// 只給測試量標題實際拿到的寬度。
    var titleWidth: (CGFloat) -> Void = { _ in }

    @Environment(\.colorScheme) private var scheme
    @Environment(\.forcedHoverRow) private var forcedHover
    @Environment(\.omitsRowPins) private var omitsPin
    @State private var hovering = false

    /// 滑過才看得見的按鈕現在露不露。
    private var revealed: Bool { hovering || forcedHover == item.id }
    private var setAside: PanelRowSummary? { omitsPin ? nil : pinning.setAside }
    /// 「先放著」蓋上來了：它底下的字要讓開。
    private var yields: Bool { revealed && setAside != nil }

    private static let inset: CGFloat = 9
    /// 「先放著」跟圖釘、跟左邊的字的間距。
    private static let gap: CGFloat = 4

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
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { titleWidth($0) }
            RowProject(name: item.session.project, size: 9.5,
                       droppable: note != nil || item.account != nil || item.machine != nil)
            if PanelCaption.compactShowsOrigin(note: note, machine: item.machine) {
                OriginBadge(origin: item.origin)
            }
            if let machine = item.machine { MachineBadge(name: machine) }
            if let account = item.account { AccountBadge(name: account) }
            if let note {
                // 下限讓很長的標題不會把這句話整個擠掉；剩下的寬度它排在專案名前面。
                ClampedWidth(min: 96, max: .infinity) {
                    // 讓位時原字變透明（仍念得到），下面另畫一份較短的。
                    noteText(note)
                        .foregroundStyle(yields ? AnyShapeStyle(.clear)
                                                : AnyShapeStyle(.secondary))
                        .anchorPreference(key: CompactYield.self, value: .bounds) {
                            CompactYield.Value(note: $0)
                        }
                }
                .layoutPriority(0.5)
            }
            Spacer(minLength: 4)
            TimeUnderPin(
                time: Text(PanelCaption.idleAge(item.idleSeconds))
                    .font(.system(size: 9.5, design: .monospaced)).monospacedDigit(),
                pin: PinButton(title: item.title, pinned: false, visible: revealed) {
                    pinning.act(.pin(pinning.session))
                })
            .fixedSize()
        }
        .padding(.horizontal, Self.inset)
        .frame(height: PanelListLayout.compactRow)
        .mask { underSetAside }
        // ⚠️ 蓋上去而不是排進 `HStack`：佔寬度的話滑過時標題會跟著縮。
        .overlay(alignment: .trailing) {
            if let setAside {
                setAsideButton(setAside)
                    .anchorPreference(key: CompactYield.self, value: .bounds) {
                        CompactYield.Value(button: $0)
                    }
                    .padding(.trailing, Self.inset + PinButton.slot + Self.gap)
            }
        }
        .overlayPreferenceValue(CompactYield.self) { yieldedNote($0) }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .modifier(RowJumpArea(pid: item.session.session.pid, rowID: item.id, corner: 5))
    }

    private func noteText(_ note: String) -> some View {
        Text(note).font(.system(size: 10)).lineLimit(1).truncationMode(.tail)
    }

    private func setAsideButton(_ summary: PanelRowSummary) -> SetAsideButton {
        SetAsideButton(title: item.title, visible: revealed) { pinning.act(.setAside(summary)) }
    }

    /// 整列照畫，只有按鈕底下那一塊挖掉（沒有那句話可讓時，那裡是來源標或標題尾巴）。
    @ViewBuilder private var underSetAside: some View {
        if yields, let setAside {
            HStack(spacing: 0) {
                Color.black
                setAsideButton(setAside).hidden().padding(.horizontal, Self.gap)
                Color.black.frame(width: Self.inset + PinButton.slot)
            }
        } else {
            Color.black
        }
    }

    /// 那句話讓位後的樣子：寫到按鈕左邊就截尾。
    @ViewBuilder private func yieldedNote(_ found: CompactYield.Value) -> some View {
        if yields, let note, let text = found.note, let button = found.button {
            GeometryReader { geo in
                let box = geo[text]
                noteText(note).foregroundStyle(.secondary)
                    .frame(width: max(0, min(box.width, geo[button].minX - Self.gap - box.minX)),
                           alignment: .leading)
                    .offset(x: box.minX, y: box.minY)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// 精簡列上那句話與「先放著」各在哪裡。
private struct CompactYield: PreferenceKey {
    struct Value {
        var note: Anchor<CGRect>?
        var button: Anchor<CGRect>?
    }

    static var defaultValue: Value { Value() }

    static func reduce(value: inout Value, nextValue: () -> Value) {
        let next = nextValue()
        value.note = value.note ?? next.note
        value.button = value.button ?? next.button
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
