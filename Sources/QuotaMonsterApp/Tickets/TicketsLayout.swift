import AppKit
import QuotaMonsterCore

// 工單頁的版面判斷：畫哪個畫面、選哪一列、欄位收不收、線畫在哪、字怎麼寫。
// 數字與分批在 Core 的 `BoardPage`；這裡不碰 SwiftUI。

/// 外面告訴工單頁的狀態。
enum TicketsPageState: Equatable, Sendable {
    /// 還在讀。
    case loading
    case ready
    /// 看板沒裝，或讀不到。
    case noBoard
    /// 看板裝了，但沒有工單。
    case noTickets
}

enum TicketsScreen: Equatable {
    case loading, noBoard, noTickets
    case content(boardMissing: Bool)

    /// 有列就畫：app 自己存過的紀錄不因為這次讀不到看板就藏起來。
    init(state: TicketsPageState, page: BoardPage?) {
        if let page, !page.rows.isEmpty {
            self = .content(boardMissing: state == .noBoard)
            return
        }
        switch state {
        case .loading: self = .loading
        case .noBoard: self = .noBoard
        case .noTickets: self = .noTickets
        case .ready: self = page == nil ? .loading : .noTickets
        }
    }
}

enum TicketsSelection {
    /// 選到的還在就是它；不在了（或還沒選過）是第一列。
    static func resolve(_ selected: String?, ids: [String]) -> String? {
        if let selected, ids.contains(selected) { return selected }
        return ids.first
    }
}

/// 左欄的順序。指標停在左欄時凍結（`frozen`），正要點的那一列不可以在指標底下換人。
enum TicketsOrder {
    /// - Parameters:
    ///   - natural: 現在該有的順序。
    ///   - frozen: 凍結下來的順序；nil ＝ 沒凍結。
    /// - Returns: 凍結時舊的照原位（不見的拿掉），新出現的接在最後。
    static func ids(_ natural: [String], frozen: [String]?) -> [String] {
        guard let frozen else { return natural }
        let present = Set(natural), kept = frozen.filter(present.contains)
        let known = Set(kept)
        return kept + natural.filter { !known.contains($0) }
    }

    static func rows(_ rows: [BoardSessionRow], frozen: [String]?) -> [BoardSessionRow] {
        let byId = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return ids(rows.map(\.id), frozen: frozen).compactMap { byId[$0] }
    }
}

/// 時間軸那一列的欄寬：名字、畫線區、尾端欄位。
struct TicketsColumns: Equatable {
    static let gap: CGFloat = 12
    /// 時間軸卡片的內距。
    static let cardPadding: CGFloat = 16
    static let fullName: CGFloat = 200
    /// 模型、時間、呼叫、token。
    static let fullTail: CGFloat = 226
    /// 只剩時間、呼叫。
    static let slimTail: CGFloat = 114
    static let modelWidth: CGFloat = 56
    /// 四欄都留著時，畫線區至少要這麼寬。
    static let minimumFullTrack: CGFloat = 240
    static let minimumSlimTrack: CGFloat = 150
    static let minimumName: CGFloat = 120

    let name: CGFloat
    /// 畫線區。刻度就照這個寬度算。
    let track: CGFloat
    let tail: CGFloat
    let showsModelAndToken: Bool

    init(width: CGFloat) {
        let full = width - Self.fullName - 2 * Self.gap - Self.fullTail >= Self.minimumFullTrack
        showsModelAndToken = full
        tail = full ? Self.fullTail : Self.slimTail
        name = full ? Self.fullName : min(Self.fullName, max(
            Self.minimumName, width - 2 * Self.gap - Self.slimTail - Self.minimumSlimTrack))
        track = max(0, width - name - 2 * Self.gap - tail)
    }
}

/// 一條線（或起點記號）在畫線區裡的位置，單位是點。
struct TicketsBar: Equatable {
    static let minimumWidth: CGFloat = 4
    static let markerSize: CGFloat = 9

    let x: CGFloat
    let width: CGFloat
    /// 不知道何時結束：畫記號，不畫長度。
    let isStartOnly: Bool

    init(start: Double, end: Double?, track: CGFloat) {
        func unit(_ v: Double) -> CGFloat { v.isFinite ? CGFloat(min(1, max(0, v))) : 0 }
        let track = max(0, track)
        let from = unit(start) * track
        isStartOnly = end == nil
        if let end {
            width = min(track, max(Self.minimumWidth, unit(end) * track - from))
            x = min(from, track - width)
        } else {
            width = min(Self.markerSize, track)
            x = min(max(from - width / 2, 0), track - width)
        }
    }
}

enum TicketsLegendKind: CaseIterable {
    case completed, overLimit, running, failed, unknown, startOnly

    /// 畫面上有出現的種類。
    static func present(in batches: [BoardBatch]) -> [TicketsLegendKind] {
        let lines = batches.flatMap(\.lines)
        return allCases.filter { kind in
            lines.contains { line in
                switch kind {
                case .completed: line.state == .completed
                case .overLimit: line.state == .completedOverLimit
                case .running: line.state == .running
                case .failed: line.state == .failed
                case .unknown: line.state == .unknown
                case .startOnly: line.end == nil
                }
            }
        }
    }

    var title: String {
        switch self {
        case .completed: "完成"
        case .overLimit: "完成，呼叫超標"
        case .running: "還在跑"
        case .failed: "失敗或停止"
        case .unknown: "不知道"
        case .startOnly: "不知道何時結束"
        }
    }
}

enum TicketsText {
    /// 結束了的工單沒有結束時間＝舊的紀錄。
    static func missingEndNote(_ batches: [BoardBatch]) -> String? {
        let old = batches.contains { batch in
            batch.lines.contains { line in
                guard line.end == nil else { return false }
                return switch line.state {
                case .completed, .completedOverLimit, .failed: true
                case .running, .unknown: false
                }
            }
        }
        return old ? "圓圈只標開始時刻：舊的紀錄沒有記到結束時間。" : nil
    }

    static func tokens(_ n: Int?, partial: Bool, unit: TokenUnit) -> String {
        guard let n else { return "—" }
        return (partial ? "至少 " : "") + TokenFormat.count(n, unit: unit)
    }

    static func state(_ state: BoardLineState) -> String {
        switch state {
        case .completed, .completedOverLimit: "完成"
        case .running: "還在跑"
        case .failed: "失敗或停止"
        case .unknown: "狀態不知道"
        }
    }

    /// VoiceOver 唸的一句。
    static func sentence(_ line: BoardLine) -> String {
        var parts = [
            line.name,
            state(line.state),
            line.end == nil ? "不知道花多久" : line.minutesText,
            line.calls.map { "\($0) 次呼叫" } ?? "不知道呼叫幾次",
        ]
        if line.isOverLimit { parts.append("呼叫超標") }
        return parts.joined(separator: "，")
    }

    /// 停在線上看到的字。
    static func hover(_ line: BoardLine) -> String {
        [
            line.name,
            state(line.state),
            line.end == nil ? "長度：不知道（沒有結束時間）" : "長度：\(line.minutesText)",
            "時間：\(line.timeText)",
        ].joined(separator: "\n")
    }

    /// 「1/2・00:13 – 01:10・56 分鐘」；今天的不寫日期。
    static func batchNote(_ batch: BoardBatch) -> String {
        let length = batch.lengthText == "—" ? "長度不知道" : batch.lengthText
        return [batch.dayText, batch.rangeText, length].compactMap { $0 }.joined(separator: "・")
    }
}

enum TicketsAxis {
    static let fontSize: CGFloat = 10.5

    /// 右欄的內容寬度 → 時間軸的欄寬，以及照那個畫線寬度算出來的明細。
    static func layout(_ page: BoardPage, sessionId: String, width: CGFloat)
        -> (columns: TicketsColumns, detail: BoardDetail)? {
        let columns = TicketsColumns(width: width - 2 * TicketsColumns.cardPadding)
        return detail(page, sessionId: sessionId, track: columns.track, measure: labelWidth)
            .map { (columns, $0) }
    }

    /// 整批只有同一刻的起點、沒有任何長度時，軸上沒有東西可標（時刻寫在批的說明裡）。
    static func ticks(_ batch: BoardBatch) -> [BoardTick] {
        batch.lines.allSatisfy { $0.end == nil && $0.start == 0 } ? [] : batch.ticks
    }

    /// 刻度字用畫面上那個字型量。
    static func labelWidth(_ text: String) -> CGFloat {
        let font = NSFont.systemFont(ofSize: fontSize)
        return ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    /// `track` 是實際畫線的寬度。先用常見的字寬算一次，出現更寬的刻度字（跨年的日期）再算一次。
    static func detail(_ page: BoardPage, sessionId: String, track: CGFloat,
                       measure: (String) -> CGFloat) -> BoardDetail? {
        func make(_ label: CGFloat) -> BoardDetail? {
            page.detail(sessionId: sessionId,
                        plot: BoardPlot(width: Double(track), labelWidth: Double(label)))
        }
        let usual = max(measure("00:00"), measure("12/31"))
        guard let first = make(usual) else { return nil }
        let widest = first.batches.flatMap(\.ticks).compactMap(\.label).map(measure).max() ?? 0
        return widest > usual ? make(widest) : first
    }
}
