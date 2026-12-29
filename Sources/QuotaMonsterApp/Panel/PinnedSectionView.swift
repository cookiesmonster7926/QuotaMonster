import SwiftUI
import QuotaMonsterCore

/// 列上的按鈕按下去要做的事。view 只往外報，不直接改資料。
enum PinAction: Equatable {
    case pin(PinnedSession)
    case unpin(String)
    case setAside(PanelRowSummary)
}

/// 清單上的一列要能釘、能先放著，需要的東西。沒有預設值：漏接的話按鈕是死的。
struct RowPinning {
    /// 圖釘按下去釘的。
    let session: PinnedSession
    /// nil ＝ 這一列不給「先放著」。
    let setAside: PanelRowSummary?
    let act: (PinAction) -> Void
}

extension RowPinning {
    init(item: SessionListItem, act: @escaping (PinAction) -> Void) {
        let row = item.summary
        self.init(session: PinnedSession(item.session, title: item.title,
                                         configDir: item.configDir),
                  setAside: PanelSections.canSetAside(row) ? row : nil,
                  act: act)
    }
}

private struct ForcedHoverRowKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

private struct OmitsRowPinsKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// 只給測試：整顆不放滑過才出現的圖釘，拿來跟出貨的列逐像素比。
    var omitsRowPins: Bool {
        get { self[OmitsRowPinsKey.self] }
        set { self[OmitsRowPinsKey.self] = newValue }
    }

    /// 只給離屏渲染與測試：當作游標停在這一個 session 的列上（離屏沒有游標）。
    var forcedHoverRow: String? {
        get { self[ForcedHoverRowKey.self] }
        set { self[ForcedHoverRowKey.self] = newValue }
    }
}

/// 釘選區的一列要的東西：Core 組好的列，加上這一拍本機那個 session（認不到就是 nil）。
struct PinEntry: Identifiable {
    let row: PinnedRow
    let item: SessionListItem?

    var id: String { row.id }

    var isWaiting: Bool {
        if case .waiting = row.state { true } else { false }
    }

    /// 「先放著」按下去要放的那一列；nil ＝ 不給按。已經放著的（狀態是閒置）不再給。
    var setAsideRow: PanelRowSummary? {
        switch row.state {
        case .waiting, .done:
            item.map(\.summary).flatMap { PanelSections.canSetAside($0) ? $0 : nil }
        case .running, .idle, .closed, .unknown:
            nil
        }
    }

    func age(now: Date) -> String? {
        PanelCaption.pinAge(row.state, startedAt: item?.session.session.startedAt,
                            idleSeconds: item?.idleSeconds, now: now)
    }
}

/// 釘選區。不捲動；版面給多高就照 `PinFit` 露幾列，收掉的寫「還有 N 個釘選」。
struct PinnedSection: View {
    let entries: [PinEntry]
    /// 上一次按圖釘被拒絕的原因，寫在區標旁。
    let refusal: PinRefusal?
    let now: Date
    let contextThresholds: ContextThresholds
    let act: (PinAction) -> Void

    var body: some View {
        // ⚠️ `GeometryReader` 而不是靠 `@State` 回填：離屏渲染只畫一遍。
        GeometryReader { geo in
            let fit = PanelListLayout.PinFit.fitting(entries.count, into: geo.size.height)
            PinnedSectionContent(entries: entries, fit: fit, refusal: refusal, now: now,
                                 contextThresholds: contextThresholds, act: act)
                .frame(height: fit.height, alignment: .top)
        }
    }
}

/// 簡易版面上的釘選區。
struct SimplePinnedBlock: View {
    /// 跟上面分隔線的距離；下面的留白是 `PinFit` 自己的 `pinBottom`。
    static let top: CGFloat = 10

    let entries: [PinEntry]
    let refusal: PinRefusal?
    let now: Date
    let contextThresholds: ContextThresholds
    let act: (PinAction) -> Void

    var body: some View {
        WholePinRows(count: entries.count) {
            PinnedSection(entries: entries, refusal: refusal, now: now,
                          contextThresholds: contextThresholds, act: act)
        }
        .padding(.top, Self.top)
    }
}

/// 釘選區給多高就收到整列（`PinFit`），用不到的還回去。問理想高度時是全部露出。
/// 完整版面由 `SessionListsStack` 分高度，用不到這個。
private struct WholePinRows: Layout {
    let count: Int

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews,
                      cache: inout ()) -> CGSize {
        let fit = PanelListLayout.PinFit.fitting(count, into: proposal.height ?? .infinity)
        return CGSize(width: proposal.width ?? 0, height: fit.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize,
                       subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                              proposal: ProposedViewSize(width: bounds.width,
                                                         height: bounds.height))
    }
}

/// 區標、露出的那幾列、收掉幾個。各段高度照 `PinFit.height` 的算式。
struct PinnedSectionContent: View {
    let entries: [PinEntry]
    let fit: PanelListLayout.PinFit
    let refusal: PinRefusal?
    let now: Date
    let contextThresholds: ContextThresholds
    let act: (PinAction) -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                Image(systemName: "pin.fill").font(.system(size: 8.5))
                Text(PanelCaption.pinned).font(.system(size: 10, weight: .semibold))
                Text(PanelCaption.pinCount(entries.count))
                    .font(.system(size: 10, weight: .semibold)).monospacedDigit()
                if let refusal {
                    Text(refusal.message).font(.system(size: 10)).foregroundStyle(.orange)
                        .lineLimit(1).padding(.leading, 3)
                }
                Spacer(minLength: 4)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .frame(height: PanelListLayout.sectionHeader)
            Color.clear.frame(height: PanelListLayout.pinHeaderSpacing)
            if fit.rows > 0 {
                VStack(spacing: 0) {
                    ForEach(Array(entries.prefix(fit.rows).enumerated()),
                            id: \.element.id) { index, entry in
                        if index > 0 {
                            Rectangle().fill(.quaternary)
                                .frame(height: PanelListLayout.pinSeparator)
                        }
                        PinnedRowView(entry: entry, now: now,
                                      contextThresholds: contextThresholds, act: act)
                    }
                }
                .background(.quaternary.opacity(0.35))
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .padding(.horizontal, 12)
            }
            if let more = PanelCaption.morePins(
                fit.hidden, waiting: entries.suffix(fit.hidden).count(where: \.isWaiting)) {
                Text(more).font(.system(size: 9.5)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: PanelListLayout.moreLine)
            }
            Color.clear.frame(height: PanelListLayout.pinBottom)
        }
    }
}

/// 兩行一列。第一行：狀態點、標題、狀態字、多久、圖釘。第二行照重要度，放不下由後面丟。
struct PinnedRowView: View {
    let entry: PinEntry
    let now: Date
    let contextThresholds: ContextThresholds
    let act: (PinAction) -> Void
    /// 只給測試量標題實際拿到的寬度。
    var titleWidth: (CGFloat) -> Void = { _ in }

    @Environment(\.colorScheme) private var scheme

    private var row: PinnedRow { entry.row }

    private var isWaiting: Bool { entry.isWaiting }

    /// 認不到那個 session：字退一級。
    private var isGone: Bool { row.state == .closed || row.state == .unknown }

    private var tint: Color {
        switch row.state {
        case .running: .accentColor
        case .waiting: .orange
        case .done:
            SignalPalette.color(FinishGlow.at(finishedAt: entry.item?.finish?.finishedAt, now: now),
                                onDark: scheme == .dark)
        case .idle, .closed, .unknown: .secondary
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            title.frame(height: 16)
            detail.frame(height: 14).padding(.leading, 17)
        }
        .padding(.horizontal, 9)
        .frame(height: PanelListLayout.pinRow)
        .background(isWaiting ? Color.orange.opacity(0.16) : .clear)
        .modifier(RowJumpArea(pid: row.state.canJump ? entry.item?.session.session.pid : nil,
                              rowID: entry.id, corner: 0))
    }

    private var title: some View {
        HStack(spacing: 7) {
            dot.frame(width: 10, height: 10)
            Text(row.title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(isGone ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                .lineLimit(1).truncationMode(.tail)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { titleWidth($0) }
            Spacer(minLength: 4)
            if let summary = entry.setAsideRow {
                SetAsideButton(title: row.title) { act(.setAside(summary)) }
            }
            Text(PanelCaption.pinState(row.state))
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(tint)
                .fixedSize()
            if let age = entry.age(now: now) {
                Text(age)
                    .font(.system(size: 10, design: .monospaced)).monospacedDigit()
                    .foregroundStyle(.tertiary)
                    .fixedSize()
            }
            // 常駐。已關閉的按下去就取消，那一列消失。
            PinButton(title: row.title, pinned: true, width: 12) { act(.unpin(entry.id)) }
        }
    }

    @ViewBuilder private var dot: some View {
        switch row.state {
        case .done:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 9.5, weight: .medium)).foregroundStyle(tint)
        case .closed:
            Circle().strokeBorder(Color.secondary, lineWidth: 1.2).frame(width: 7, height: 7)
        case .unknown:
            Image(systemName: "questionmark.circle")
                .font(.system(size: 9.5, weight: .medium)).foregroundStyle(.secondary)
        case .running, .waiting:
            Circle().fill(tint).frame(width: 6, height: 6)
        case .idle:
            Circle().fill(Color.secondary.opacity(0.5)).frame(width: 6, height: 6)
        }
    }

    private var detail: some View {
        let gauge = ContextGauge(entry.item?.context, thresholds: contextThresholds)
        // ctx 百分比排第一個、固定靠右留著；其餘子視圖的先後就是保留的先後，長條排最後。
        return PinDetailLine(hasContext: gauge != nil) {
            if let gauge {
                HStack(spacing: 4) {
                    Text("ctx").foregroundStyle(.tertiary)
                    Text("\(gauge.percent)%")
                        .foregroundStyle(gauge.colouredNumber
                                         ? AnyShapeStyle(gauge.pressure.barColour)
                                         : AnyShapeStyle(.secondary))
                }
                .font(.system(size: 9.5, design: .monospaced)).monospacedDigit()
                .lineLimit(1)
            }
            if let sentence = PanelCaption.pinSentence(row.state) {
                Text(sentence)
                    .font(.system(size: 10, weight: isWaiting ? .semibold : .regular))
                    .foregroundStyle(isWaiting ? AnyShapeStyle(.orange)
                                     : isGone ? AnyShapeStyle(.tertiary)
                                              : AnyShapeStyle(.secondary))
                    .lineLimit(1).truncationMode(.tail)
            }
            if let tickets = row.tickets {
                small(PanelCaption.pinTickets(tickets))
            }
            if let agents = PanelCaption.pinAgents(row.agents) {
                small(agents)
            }
            if let gauge {
                // 長條最先丟。
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule().fill(gauge.pressure.barColour)
                        .frame(width: 36 * CGFloat(min(gauge.percent, 100)) / 100)
                }
                .frame(width: 36, height: 3)
            }
        }
    }

    private func small(_ text: String) -> some View {
        Text(text).font(.system(size: 10)).monospacedDigit()
            .foregroundStyle(.secondary).lineLimit(1)
    }
}

/// 釘選列的第二行。`hasContext`：第一個子視圖是 ctx 百分比（一定留、靠右），最後一個是它的長條。
/// 其他的放得下幾樣問 `PanelListLayout.pinDetailKept`。
struct PinDetailLine: Layout {
    let hasContext: Bool
    private let gap: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews,
                      cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 0,
               height: subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize,
                       subviews: Subviews, cache: inout ()) {
        let widths = subviews.map { $0.sizeThatFits(.unspecified).width }
        let first = hasContext ? 1 : 0
        let reserved = hasContext ? min(widths[0], bounds.width) : 0
        let room = PanelListLayout.pinDetailRoom(reserved: reserved, gap: gap, into: bounds.width)
        let kept = first + PanelListLayout.pinDetailKept(Array(widths.dropFirst(first)),
                                                         gap: gap, into: room)
        var left = bounds.minX
        var right = bounds.maxX
        for (index, view) in subviews.enumerated() {
            var width = min(widths[index], room)
            let x: CGFloat
            if index < first {
                width = reserved
                right -= width
                x = right
                right -= gap
            } else if index >= kept {
                x = -10_000      // `Layout` 沒有「不放」這個選項。
            } else if hasContext, index == subviews.count - 1 {
                right -= width   // 長條靠在百分比左邊。
                x = right
            } else {
                x = left
                left += width + gap
            }
            view.place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading,
                       proposal: ProposedViewSize(width: width, height: bounds.height))
        }
    }
}

extension ContextPressure {
    /// ctx 長條的顏色。規矩 24 的例外，理由見 `ContextThresholds` 的檔頭。
    var barColour: Color {
        switch self {
        case .critical: .red
        case .warning:  .yellow
        case .calm:     .green
        }
    }
}

/// 圖釘。沒滑過時看不見，但一直在 —— VoiceOver 念得到、按得到。
struct PinButton: View {
    /// 一般列與精簡列圖釘的寬度。12 ＝ 一個等寬字（6pt 多）加上跟狀態字的間距 6pt：
    /// 時間再窄，疊在上面的圖釘也碰不到狀態字。
    static let slot: CGFloat = 12

    /// 那一列的標題，給 `help` 與 VoiceOver。
    let title: String
    let pinned: Bool
    var width: CGFloat = PinButton.slot
    var visible = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: pinned ? "pin.fill" : "pin")
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
                .frame(width: width, height: 16)
                // 常駐的那一顆不加底；滑過才出現的加底，看得出是按鈕。
                .background(RoundedRectangle(cornerRadius: 4).fill(.quaternary)
                    .opacity(pinned ? 0 : 1))
                .opacity(visible ? 1 : 0)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(PanelCaption.pinAction(title, pinned: pinned))
        .accessibilityLabel(PanelCaption.pinAction(title, pinned: pinned))
    }
}

/// 一般列與精簡列的時間那一格。圖釘疊在上面靠右、**不佔寬度**；滑過時時間變透明讓位。
/// ⚠️ 用透明色而不是 `opacity(0)`：時間藏起來時 VoiceOver 仍要念得到。
struct TimeUnderPin: View {
    let time: Text
    let pin: PinButton

    @Environment(\.omitsRowPins) private var omitsPin

    var body: some View {
        time.foregroundStyle(pin.visible ? AnyShapeStyle(.clear) : AnyShapeStyle(.tertiary))
            .overlay(alignment: .trailing) { if !omitsPin { pin } }
    }
}

/// 「先放著」。高度不超過等什麼那一行。看不見時仍在，VoiceOver 念得到。
struct SetAsideButton: View {
    let title: String
    var visible = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(PanelCaption.setAside)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .frame(height: 14)
                .background(Capsule().fill(.quaternary))
                .overlay(Capsule().strokeBorder(.tertiary, lineWidth: 0.8))
                .opacity(visible ? 1 : 0)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help(PanelCaption.setAsideAction(title))
        .accessibilityLabel(PanelCaption.setAsideAction(title))
    }
}
