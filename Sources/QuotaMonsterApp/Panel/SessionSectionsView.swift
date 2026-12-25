import SwiftUI
import QuotaMonsterCore

/// 清單裡「需要你」與「執行中」那兩段。歸哪一區由 `PanelSections` 決定，這裡只畫。
struct MainSectionsContent: View {
    let model: SessionListModel
    let now: Date
    let contextThresholds: ContextThresholds

    var body: some View {
        VStack(spacing: PanelListLayout.spacing) {
            section(PanelCaption.needsYou, model.sections.needsYou, tint: .orange,
                    note: model.newlyAppeared)
            section(PanelCaption.running, model.sections.running, tint: .secondary)
        }
        .padding(.horizontal, 12).padding(.bottom, PanelListLayout.bottomPadding)
    }

    @ViewBuilder
    private func section(_ title: String, _ rows: [PanelRowSummary], tint: Color,
                         note: String? = nil) -> some View {
        if !rows.isEmpty {
            HStack(spacing: 5) {
                Text(title).font(.system(size: 10, weight: .semibold)).foregroundStyle(tint)
                Text("\(rows.count)")
                    .font(.system(size: 10, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(tint)
                if let note { NewlyAppearedNote(text: note) }
                Spacer()
            }
            .padding(.horizontal, 2)
            .frame(height: PanelListLayout.sectionHeader)
            ForEach(model.items(in: rows), id: \.id) { item in
                SessionRow(session: item.session,
                           title: item.title,
                           tree: item.tree,
                           context: item.context,
                           finish: item.finish,
                           headline: item.headline,
                           origin: item.origin,
                           now: now,
                           contextThresholds: contextThresholds)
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
            ForEach(model.items(in: model.sections.idle), id: \.id) { item in
                CompactSessionRow(item: item, now: now)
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
            Text(item.session.project)
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle)
            OriginBadge(origin: item.origin)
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

/// 清單裡可以捲動的一塊：最高 `height.viewport`，面板碰到螢幕上限時可以再壓矮。
/// 壓矮時收到整列為止，下面有看不到的列就接一行「還有 N 個在下面」（`Height.fitted`）。
///
/// `offscreen` 只給診斷與高度測試：`ImageRenderer` 把 `ScrollView` 畫成空的，所以改畫
/// 「捲在最上面時看到的那一框」—— 同一份內容、同一組高度，超出的裁掉。
struct ListViewport<Content: View>: View {
    let height: PanelListLayout.Height
    let offscreen: Bool
    @ViewBuilder let content: Content

    /// 捲了多遠。只影響「還有 N 個」的 N，不影響任何高度。
    @State private var offset: CGFloat = 0

    var body: some View {
        // ⚠️ 理想高度是 viewport，但**可以被壓到 0** —— 面板碰到螢幕上限（`CappedHeight`）時，
        // 多出來的高度由清單吸收，其他區塊不動。
        // 曾經是 `.frame(height:)`：釘死的高度讓 SwiftUI 的**最小**高度等於整份內容，
        // popover 視窗就被撐出螢幕（〔實測〕1668pt 對可用 923pt）。
        SnappingList(height: height) {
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
                let fit = height.fitted(into: geo.size.height)
                if fit.hasMoreLine {
                    // 捲到底時 N 是 0：不寫字，但那一行的高度留著，版面不跳。
                    Text(PanelCaption.moreBelow(
                        height.hiddenRows(offset: offset, visible: fit.scroll)) ?? "")
                        .font(.system(size: 9.5)).foregroundStyle(.secondary)
                        .frame(width: geo.size.width, height: PanelListLayout.moreLine)
                        .offset(y: fit.scroll)
                }
            }
            .allowsHitTesting(false)
        }
    }
}

/// 版面給多高，就照 `Height.fitted` 收到整列；捲動區放在上面，下面留給那一行字。
struct SnappingList: Layout {
    let height: PanelListLayout.Height

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews,
                      cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil }
            ?? subviews.first?.sizeThatFits(.unspecified).width ?? 0
        return CGSize(width: width,
                      height: height.fitted(into: proposal.height ?? height.viewport).total)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize,
                       subviews: Subviews, cache: inout ()) {
        subviews.first?.place(
            at: bounds.origin, anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width,
                                       height: height.fitted(into: bounds.height).scroll))
    }
}
