import SwiftUI
import QuotaMonsterCore

/// 別台電腦上的一列。`machine` 是畫在列上的電腦名，nil ＝ 不標。
struct RemoteListItem {
    let row: RemoteSessionRow
    var machine: String? = nil
    var id: String { row.id }
    var title: String? { RemoteText.title(row.title) }
}

/// 清單上的一列：這台的 session，或別台電腦的。
enum PanelRow {
    case local(SessionListItem)
    case remote(RemoteListItem)

    var id: String {
        switch self {
        case .local(let item):  return item.id
        case .remote(let item): return item.id
        }
    }

    var shape: PanelListLayout.RowShape {
        switch self {
        case .local(let item): return item.shape
        // 遠端拿不到 ctx、agent、回覆第一行：只有標題那一行。
        case .remote:
            return PanelListLayout.RowShape(hasNeedLine: false, hasContextLine: false, detailLines: 0)
        }
    }
}

extension DataStore {
    /// 電腦標。清單上超過一台電腦才標；沒有標題的遠端列一定寫是哪一台（不然整列只剩一句話）。
    func taggingMachines(_ items: [SessionListItem], _ rows: [RemoteSessionRow],
                         board: MachineBoard) -> ([SessionListItem], [RemoteListItem]) {
        let computers = Set(rows.map(\.machineKey)).count + (items.isEmpty ? 0 : 1)
        let many = computers > 1
        let mine = board.choices.first(where: \.isThisMac)?.name ?? "這台 Mac"
        let local = items.map { item in
            var item = item
            item.machine = many ? mine : nil
            return item
        }
        let remote = rows.map { row in
            var item = RemoteListItem(row: row)
            item.machine = many || item.title == nil ? row.machineName : nil
            return item
        }
        return (local, remote)
    }
}

/// 一行說明：某台電腦讀不到，或 herdr 整個說得出來的原因。
struct MachineLine: Equatable, Identifiable {
    let id: String
    /// nil ＝ 不是某一台的事。
    let name: String?
    let text: String

    /// 讀不到的電腦各一行。`herdr` 是 `RemoteTracker.view`：herdr 沒在跑、清單讀不到這些原因
    /// 不屬於任何一台，`MachineBoard` 不帶，從它那裡拿。
    static func lines(_ board: MachineBoard, herdr: RemoteView) -> [MachineLine] {
        var out: [MachineLine] = []
        var cards: [RemoteCard] = []
        switch herdr {
        case .hidden:
            break
        case .notice(let text):
            out.append(MachineLine(id: "herdr", name: nil, text: text))
        case .machines(let shown, let listNote):
            cards = shown
            if let listNote { out.append(MachineLine(id: "herdr-list", name: nil, text: listNote)) }
        }
        out += board.offline.map { notice in
            var text = notice.caption
            // 一次都沒讀到的那台，herdr 那邊說得出是逾時還是讀不懂。
            if notice.state == .neverRead,
               let card = cards.first(where: { MachineCatalog.key(label: $0.label) == notice.id }),
               card.caption.hasPrefix("還沒讀到 · ") {
                text = card.caption
            }
            return MachineLine(id: "machine-" + notice.id, name: notice.name, text: text)
        }
        return out
    }
}

/// 列上的文字。
enum RemoteText {
    /// 終端機標題開頭的轉圈圈與狀態點。
    private static let spinners = Set("✳✴✶✷✸✹✺✻✼✽✢✣✤✥∗*·•●○◐◓◑◒".unicodeScalars)

    /// 顯示用的標題。nil ＝ 沒有標題（剝完是空的也算）。
    static func title(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let rest = raw.unicodeScalars.drop { s in
            spinners.contains(s) || (0x2800...0x28FF).contains(s.value)
                || s.value == 0xFE0E || s.value == 0xFE0F || s.properties.isWhitespace
        }
        let text = String(String.UnicodeScalarView(rest))
        return text.isEmpty ? nil : text
    }

    /// 列右側的狀態。閒置在精簡列上不寫字（沒有閒置時間可寫）。
    static func state(_ status: RemoteStatus) -> String {
        switch status {
        case .blocked: return "等你回覆"
        case .working: return "BUSY"
        case .done:    return "完成"
        case .idle:    return "IDLE"
        case .unknown: return "狀態不明"
        }
    }

    static func help(_ machine: String) -> String {
        "在 \(machine) 上的 session；這一版不能從這裡跳過去"
    }
}

/// 電腦短標：外框加一台螢幕，跟帳號標分得開。
struct MachineBadge: View {
    let name: String

    var body: some View {
        // 下限留到認得出是哪一台（再窄就只剩「L…R」）。
        ClampedWidth(min: 58, max: 104) {
            HStack(spacing: 3) {
                Image(systemName: "desktopcomputer").font(.system(size: 7.5, weight: .medium))
                Text(name)
                    .font(.system(size: 8.5, weight: .medium))
                    .lineLimit(1).truncationMode(.middle)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .overlay(Capsule().strokeBorder(.tertiary, lineWidth: 0.8))
        }
        .layoutPriority(1)
    }
}

private func remoteOrigin(_ source: MachineSource) -> SessionOrigin {
    switch source {
    case .rex:   return .rex
    case .herdr: return .herdr
    }
}

/// 遠端列的左側狀態點。
private struct RemoteDot: View {
    let status: RemoteStatus
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            switch status {
            case .done:
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(SignalPalette.color(.fresh, onDark: scheme == .dark))
            case .blocked, .working, .idle, .unknown:
                Circle()
                    .fill(status == .blocked ? Color.orange
                          : status == .working ? Color.accentColor
                                               : Color.secondary.opacity(0.5))
                    .frame(width: 6, height: 6)
            }
        }
        .frame(width: 10, height: 10)
    }
}

/// 「需要你」「執行中」裡的遠端列。跟本機列同一張卡片，拿不到的格子不畫。
struct RemoteSessionRowView: View {
    let item: RemoteListItem

    var body: some View {
        HStack(spacing: 7) {
            RemoteDot(status: item.row.status)
            Text(item.title ?? "沒有標題")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(item.title == nil ? .secondary : .primary)
                .lineLimit(1).truncationMode(.tail).layoutPriority(2)
            if let project = item.row.project {
                RowProject(name: project, size: 10, droppable: true)
            }
            OriginBadge(origin: remoteOrigin(item.row.source))
            if let machine = item.machine { MachineBadge(name: machine) }
            Spacer(minLength: 4)
            Text(RemoteText.state(item.row.status))
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(item.row.status == .blocked ? AnyShapeStyle(.orange)
                                 : item.row.status == .working ? AnyShapeStyle(Color.accentColor)
                                                               : AnyShapeStyle(.tertiary))
                .fixedSize()
                .layoutPriority(3)
        }
        .frame(height: SessionRow.headerHeight)
        .padding(9)
        .background(RoundedRectangle(cornerRadius: 7).fill(.quaternary.opacity(0.35)))
        .help(RemoteText.help(item.row.machineName))
    }
}

/// 閒置展開後的遠端列。
struct CompactRemoteRow: View {
    let item: RemoteListItem

    var body: some View {
        HStack(spacing: 7) {
            RemoteDot(status: item.row.status)
            Text(item.title ?? "沒有標題")
                .font(.system(size: 11))
                .foregroundStyle(item.title == nil ? .secondary : .primary)
                .lineLimit(1).truncationMode(.tail).layoutPriority(2)
            if let project = item.row.project {
                RowProject(name: project, size: 9.5, droppable: true)
            }
            OriginBadge(origin: remoteOrigin(item.row.source))
            if let machine = item.machine { MachineBadge(name: machine) }
            Spacer(minLength: 4)
            if item.row.status != .idle {
                Text(RemoteText.state(item.row.status))
                    .font(.system(size: 9.5)).foregroundStyle(.tertiary)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 9)
        .frame(height: PanelListLayout.compactRow)
        .contentShape(Rectangle())
        .help(RemoteText.help(item.row.machineName))
    }
}

/// 清單底下讀不到的那幾行。固定高度，跟舊的遠端那一區一樣不進捲動區。
struct MachineLines: View {
    let lines: [MachineLine]

    var body: some View {
        if !lines.isEmpty {
            VStack(spacing: 4) {
                ForEach(lines) { line in
                    HStack(spacing: 6) {
                        if let name = line.name {
                            Image(systemName: "desktopcomputer")
                                .font(.system(size: 10)).foregroundStyle(.secondary)
                            Text(name).font(.system(size: 11, weight: .semibold))
                                .lineLimit(1).truncationMode(.middle)
                        }
                        Spacer(minLength: 6)
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 9)).foregroundStyle(.orange)
                        Text(line.text)
                            .font(.system(size: 10)).foregroundStyle(.orange)
                            .lineLimit(1).fixedSize()
                    }
                    .padding(.horizontal, 9).padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 7).fill(.quaternary.opacity(0.35)))
                }
            }
            .padding(.horizontal, 12).padding(.bottom, 10)
        }
    }
}
