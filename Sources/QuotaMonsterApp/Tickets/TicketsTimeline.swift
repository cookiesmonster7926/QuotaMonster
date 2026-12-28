import SwiftUI
import QuotaMonsterCore

/// 派工時間軸：一批一段，各有自己的刻度列；捲動時刻度列固定在上緣。
struct TicketsTimelineCard: View {
    let detail: BoardDetail
    let columns: TicketsColumns
    let unit: TokenUnit

    var body: some View {
        let several = detail.batches.count > 1
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("派工時間軸").font(.system(size: 12, weight: .semibold))
                Spacer(minLength: 0)
                Text(note)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("tickets.timeline.note")
            }
            if let missing = TicketsText.missingEndNote(detail.batches) {
                Text(missing)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
                    .accessibilityIdentifier("tickets.timeline.missingEnd")
            }

            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                ForEach(detail.batches) { batch in
                    Section {
                        ForEach(batch.lines) { line in
                            TicketsLineRow(line: line, batch: batch, columns: columns, unit: unit)
                        }
                    } header: {
                        TicketsAxisHeader(batch: batch, columns: columns, showsNote: several)
                    }
                }
            }

            TicketsLegend(kinds: TicketsLegendKind.present(in: detail.batches))
                .padding(.top, 6)
        }
        .padding(TicketsColumns.cardPadding)
        .background(RoundedRectangle(cornerRadius: 10).fill(TicketsTheme.cardFill))
        .overlay(RoundedRectangle(cornerRadius: 10)
            .strokeBorder(Color.white.opacity(0.07), lineWidth: 0.7))
    }

    private var note: String {
        if detail.batches.count > 1 { return "共 \(detail.batches.count) 批・新的在上" }
        return detail.batches.first.map(TicketsText.batchNote) ?? "沒有時間資料"
    }
}

private struct TicketsAxisHeader: View {
    let batch: BoardBatch
    let columns: TicketsColumns
    let showsNote: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showsNote {
                Text(TicketsText.batchNote(batch))
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("tickets.batch")
            }
            HStack(spacing: TicketsColumns.gap) {
                Text("工單").frame(width: columns.name, alignment: .leading)
                ZStack(alignment: .topLeading) {
                    ForEach(TicketsAxis.ticks(batch), id: \.position) { tick in
                        if let label = tick.label {
                            Text(label)
                                .fixedSize()
                                .offset(x: columns.track * tick.position)
                        }
                    }
                }
                .frame(width: columns.track, height: 13, alignment: .topLeading)
                .accessibilityHidden(true)
                HStack(spacing: 0) {
                    if columns.showsModelAndToken {
                        Text("模型")
                            .frame(width: TicketsColumns.modelWidth, alignment: .leading)
                            .accessibilityIdentifier("tickets.header.model")
                    }
                    Text("時間").frame(maxWidth: .infinity, alignment: .trailing)
                        .accessibilityIdentifier("tickets.header.time")
                    Text("呼叫").frame(maxWidth: .infinity, alignment: .trailing)
                    if columns.showsModelAndToken {
                        Text("token").frame(maxWidth: .infinity, alignment: .trailing)
                            .accessibilityIdentifier("tickets.header.token")
                    }
                }
                .frame(width: columns.tail)
            }
            .font(.system(size: TicketsAxis.fontSize))
            .foregroundStyle(.secondary)
        }
        .padding(.top, showsNote ? 16 : 12)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(TicketsTheme.cardFill)
    }
}

private struct TicketsLineRow: View {
    static let height: CGFloat = 42

    let line: BoardLine
    let batch: BoardBatch
    let columns: TicketsColumns
    let unit: TokenUnit

    var body: some View {
        HStack(spacing: TicketsColumns.gap) {
            Text(line.name)
                .font(.system(size: 12))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: columns.name, alignment: .leading)
                .help(line.name)
            TicketsTrack(line: line, ticks: TicketsAxis.ticks(batch), width: columns.track,
                         height: Self.height)
                .help(TicketsText.hover(line))
            TicketsTail(line: line, columns: columns, unit: unit)
        }
        .frame(height: Self.height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(TicketsText.sentence(line))
        .accessibilityIdentifier("tickets.line.\(line.id)")
    }
}

private struct TicketsTrack: View {
    let line: BoardLine
    let ticks: [BoardTick]
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        let bar = TicketsBar(start: line.start, end: line.end, track: width)
        ZStack(alignment: .topLeading) {
            ForEach(ticks, id: \.position) { tick in
                Rectangle()
                    .fill(Color.white.opacity(0.06))
                    .frame(width: 0.7, height: height)
                    .offset(x: width * tick.position)
            }
            TicketsMark(state: line.state, bar: bar)
                .offset(x: bar.x, y: (height - (bar.isStartOnly ? bar.width : 14)) / 2)
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .contentShape(Rectangle())
    }
}

private struct TicketsMark: View {
    let state: BoardLineState
    let bar: TicketsBar

    var body: some View {
        let color = TicketsTheme.color(state)
        if bar.isStartOnly {
            Circle()
                .strokeBorder(color, lineWidth: 2)
                .frame(width: bar.width, height: bar.width)
        } else {
            TicketsSwatch(color: color, isOutline: state == .unknown,
                          radius: min(4, bar.width / 2))
                .frame(width: bar.width, height: 14)
        }
    }
}

/// 實心色塊；「不知道」是只有外框，跟「失敗或停止」的灰分得開。
private struct TicketsSwatch: View {
    let color: Color
    let isOutline: Bool
    let radius: CGFloat

    var body: some View {
        if isOutline {
            RoundedRectangle(cornerRadius: radius).strokeBorder(color, lineWidth: 1.5)
        } else {
            RoundedRectangle(cornerRadius: radius).fill(color)
        }
    }
}

private struct TicketsTail: View {
    let line: BoardLine
    let columns: TicketsColumns
    let unit: TokenUnit

    var body: some View {
        HStack(spacing: 0) {
            if columns.showsModelAndToken {
                Text(line.model)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(width: TicketsColumns.modelWidth, alignment: .leading)
                    .help(line.model)
            }
            Text(line.minutesText)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, alignment: .trailing)
            HStack(spacing: 4) {
                if line.isOverLimit {
                    Circle().fill(TicketsTheme.overLimit).frame(width: 6, height: 6)
                }
                Text(line.callsText)
                    .fontWeight(line.isOverLimit ? .semibold : .regular)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            if columns.showsModelAndToken {
                Text(TokenFormat.count(line.tokens, unit: unit))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .font(.system(size: 11.5))
        .monospacedDigit()
        .frame(width: columns.tail)
    }
}

private struct TicketsLegend: View {
    let kinds: [TicketsLegendKind]

    var body: some View {
        let half = (kinds.count + 1) / 2
        // 放得下就一行，放不下拆兩行。
        ViewThatFits(in: .horizontal) {
            TicketsLegendRow(kinds: kinds)
            VStack(alignment: .leading, spacing: 6) {
                TicketsLegendRow(kinds: Array(kinds.prefix(half)))
                TicketsLegendRow(kinds: Array(kinds.dropFirst(half)))
            }
        }
        .font(.system(size: 10.5))
        .foregroundStyle(.secondary)
    }
}

private struct TicketsLegendRow: View {
    let kinds: [TicketsLegendKind]

    var body: some View {
        HStack(spacing: 14) {
            ForEach(kinds, id: \.self) { kind in
                HStack(spacing: 5) {
                    TicketsLegendKey(kind: kind)
                    Text(kind.title)
                        .accessibilityIdentifier("tickets.legend.\(kind)")
                }
                .fixedSize()
            }
        }
    }
}

private struct TicketsLegendKey: View {
    let kind: TicketsLegendKind

    var body: some View {
        switch kind {
        case .completed: swatch(.completed)
        case .overLimit: swatch(.completedOverLimit)
        case .running: swatch(.running)
        case .failed: swatch(.failed)
        case .unknown: swatch(.unknown)
        case .startOnly:
            Circle()
                .strokeBorder(Color.secondary, lineWidth: 2)
                .frame(width: TicketsBar.markerSize, height: TicketsBar.markerSize)
        }
    }

    private func swatch(_ state: BoardLineState) -> some View {
        TicketsSwatch(color: TicketsTheme.color(state), isOutline: state == .unknown, radius: 2)
            .frame(width: 14, height: 8)
    }
}
