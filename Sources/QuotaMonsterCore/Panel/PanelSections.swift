import Foundation

/// 分區只需要知道的那幾件事。
public struct PanelRowSummary: Equatable, Sendable {
    public let id: String
    /// 列右側的狀態（完成標記壓過註冊表，見 `SessionRowStatus`）。
    public let status: SessionRowStatus
    /// 在等你（`LiveSession.needsHuman`）。`SessionRowStatus` 沒有這一格，它把 waiting 畫成 idle。
    public let needsHuman: Bool
    public let headline: TurnHeadline?
    /// 閒置了幾秒。nil ＝ 不知道，不是 0。
    public let idleSeconds: TimeInterval?
    /// 註冊表說在跑（busy／shell）。`status` 是剛完成時看不出這件事，而「不需要你」的
    /// 完成列要照註冊表歸區。
    public let isWorking: Bool
    /// 使用者按了「先放著」，而且那一則回覆還沒換（`PinBoard.apply` 填）。
    public var isSetAside: Bool
    /// 釘選的第幾個（0 起算，照釘的先後）。nil ＝ 沒釘（`PinBoard.apply` 填）。
    public var pinOrder: Int?
    /// 工單進度。nil ＝ 那一行不畫。
    public var tickets: RowTicketProgress?

    public init(id: String, status: SessionRowStatus, needsHuman: Bool,
                headline: TurnHeadline?, idleSeconds: TimeInterval?, isWorking: Bool? = nil,
                isSetAside: Bool = false, pinOrder: Int? = nil,
                tickets: RowTicketProgress? = nil) {
        self.id = id
        self.status = status
        self.needsHuman = needsHuman
        self.headline = headline
        self.idleSeconds = idleSeconds
        self.isWorking = isWorking ?? (status == .busy)
        self.isSetAside = isSetAside
        self.pinOrder = pinOrder
        self.tickets = tickets
    }

    public init(_ session: LiveSession, finish: SessionFinish?,
                headline: TurnHeadline?, idleSeconds: TimeInterval?) {
        self.init(id: session.session.sessionId,
                  status: SessionRowStatus(session: session, finish: finish),
                  needsHuman: session.needsHuman,
                  headline: headline,
                  idleSeconds: idleSeconds,
                  isWorking: session.isWorking)
    }
}

/// 面板的分區：釘選／等你／可以看／執行中／閒置。哪一列算哪一區只有這裡判斷。
///
/// - 等你：在等你（`needsHuman`），或回覆第一行寫「需要你決定」。
/// - 可以看：寫「需要你看」，或只帶著**完成標記**（剛講完、之後沒再動、沒寫標記；標記多久
///   消失由 `FinishCaption.prune` 決定）。第一行寫「不需要你」的不因為剛完成而進來。
/// - 執行中／閒置：其餘，照註冊表。
/// - 使用者按了「先放著」（`isSetAside`）的，原本在等你或可以看的歸閒置；在等你回答
///   （`needsHuman`）的不理那個旗標。
/// - 釘選的（`pinOrder`）單獨一組，照釘的先後，不在下面重複；各區的**計數**照樣含它們。
///
/// 區內順序就是輸入順序，只有一個例外：只因為剛完成而進「可以看」的列排在其他列後面。
/// 這裡不看時鐘。
/// ⚠️ **面板開著時要凍結**：操作中不可以把列從手指下移走，而狀態或 headline
/// 一變，列就會跨區 —— 所以要凍住的是整個分區結果（哪一列在哪一區），不只是輸入順序。
/// 凍結用 `PanelSectionsFreeze`，什麼時候開始與結束由呼叫端決定。
public struct PanelSections: Equatable, Sendable {

    public struct IdleSummary: Equatable, Sendable {
        /// 閒置區的列數。
        public let total: Int
        /// 閒置超過 `staleAfter` 的列數。
        public let stale: Int
        /// 不知道閒置多久的列數 —— 不算進 `stale`。
        public let unknownAge: Int
    }

    public enum Section: Equatable, Sendable { case needsYou, look, running, idle }

    /// 閒置超過 3 天。
    public static let staleAfter: TimeInterval = 3 * 24 * 60 * 60

    /// 等你（不含釘選的）。
    public let needsYou: [PanelRowSummary]
    /// 可以看（不含釘選的）。
    public let look: [PanelRowSummary]
    public let running: [PanelRowSummary]
    public let idle: [PanelRowSummary]
    /// 釘選而且這一拍看得到的列，照釘的先後。
    public let pinned: [PanelRowSummary]
    /// 只講清單上的閒置列，不含釘選的。
    public let idleSummary: IdleSummary

    /// 全部在等你的列：釘選的在前。
    public var waiting: [PanelRowSummary] { pinnedRows(in: .needsYou) + needsYou }
    public var waitingCount: Int { waiting.count }
    public var lookCount: Int { look.count + pinnedRows(in: .look).count }
    public var runningCount: Int { running.count + pinnedRows(in: .running).count }
    public var idleCount: Int { idle.count + pinnedRows(in: .idle).count }

    private func pinnedRows(in section: Section) -> [PanelRowSummary] {
        pinned.filter { Self.section(of: $0) == section }
    }

    private static func kind(of row: PanelRowSummary) -> TurnHeadline.Kind? {
        TurnHeadline.shown(row.headline, status: row.status)?.kind
    }

    /// 只因為剛講完而進「可以看」：沒有在等你、也沒有任何標記。
    private static func onlyFinished(_ row: PanelRowSummary) -> Bool {
        guard case .finished = row.status else { return false }
        return !row.needsHuman && kind(of: row) == nil
    }

    /// 不管「先放著」時在哪一區。
    private static func natural(_ row: PanelRowSummary) -> Section {
        if row.needsHuman || kind(of: row) == .decide { return .needsYou }
        if kind(of: row) == .look || onlyFinished(row) { return .look }
        return row.isWorking ? .running : .idle
    }

    /// 這一列給不給「先放著」：只有「需要你決定」與可以看的列；等權限與問問題的不給。
    public static func canSetAside(_ row: PanelRowSummary) -> Bool {
        let section = natural(row)
        return !row.needsHuman && (section == .needsYou || section == .look)
    }

    /// 這一列算哪一區（釘選的也用它算狀態與計數）。
    public static func section(of row: PanelRowSummary) -> Section {
        row.isSetAside && canSetAside(row) ? .idle : natural(row)
    }

    /// 把「只因為剛完成」的列排到後面，其餘相對順序不動。
    fileprivate static func ordered(_ rows: [PanelRowSummary]) -> [PanelRowSummary] {
        return rows.filter { !onlyFinished($0) } + rows.filter(onlyFinished)
    }

    /// 釘選的那幾列照釘的先後。
    fileprivate static func pins(_ rows: [PanelRowSummary]) -> [PanelRowSummary] {
        rows.filter { $0.pinOrder != nil }
            .sorted { ($0.pinOrder ?? 0) < ($1.pinOrder ?? 0) }
    }

    public init(_ input: [PanelRowSummary]) {
        let rows = Self.ordered(input.filter { $0.pinOrder == nil })
        self.init(needsYou: rows.filter { Self.section(of: $0) == .needsYou },
                  look: rows.filter { Self.section(of: $0) == .look },
                  running: rows.filter { Self.section(of: $0) == .running },
                  idle: rows.filter { Self.section(of: $0) == .idle },
                  pinned: Self.pins(input))
    }

    fileprivate init(needsYou: [PanelRowSummary], look: [PanelRowSummary],
                     running: [PanelRowSummary], idle: [PanelRowSummary],
                     pinned: [PanelRowSummary]) {
        self.needsYou = needsYou
        self.look = look
        self.running = running
        self.idle = idle
        self.pinned = pinned
        // 非有限值不是一個時間長度。
        let ages = idle.map { $0.idleSeconds.flatMap { $0.isFinite ? $0 : nil } }
        idleSummary = IdleSummary(total: idle.count,
                                  stale: ages.count { $0.map { $0 > Self.staleAfter } ?? false },
                                  unknownAge: ages.count { $0 == nil })
    }
}

/// 面板開著的期間，哪一列在哪一區、什麼順序都不動；列的內容照新的。
///
/// - 第一次看到的列照當下的狀態歸區，排在那一區的最後面，之後就不再移動。
/// - 這一拍沒看到的列不畫，但位置留著 —— 下一拍又出現時回到原處。
/// - 例外是使用者自己按的兩個鍵，只有那一列移動：
///   按「先放著」→ 立刻到閒置的最後；按圖釘 → 立刻進釘選，取消時到該區最後。
/// - 「先放著」自己失效（回覆換了、又開始跑）不是使用者按的，列不搬。
/// - 釘選區不靠這裡記位置：照 `pinOrder` 排，`/clear` 換了編號也落在同一格。
public struct PanelSectionsFreeze: Sendable {

    private struct Slot: Sendable {
        let id: String
        let section: PanelSections.Section
        var isSetAside: Bool
    }

    private var placed: [Slot] = []

    public init() {}

    public mutating func sections(for rows: [PanelRowSummary]) -> PanelSections {
        // 排序只作用在這一批新列上：之後才出現的接在整區最後，不插到別人前面。
        for row in PanelSections.ordered(rows) {
            if row.pinOrder != nil {
                // 忘掉原本的位置：取消釘選時才會接在最後，不插回中間。
                placed.removeAll { $0.id == row.id }
                continue
            }
            let target = PanelSections.section(of: row)
            if let index = placed.firstIndex(where: { $0.id == row.id }) {
                let justSetAside = row.isSetAside && !placed[index].isSetAside
                placed[index].isSetAside = row.isSetAside
                guard justSetAside, placed[index].section != target else { continue }
                placed.remove(at: index)
            }
            placed.append(Slot(id: row.id, section: target, isSetAside: row.isSetAside))
        }
        // `grouping` 而不是 `uniqueKeysWithValues`：id 重複時後者會 trap 掉整個行程。
        let current = Dictionary(grouping: rows.filter { $0.pinOrder == nil }, by: \.id)
        func rowsIn(_ section: PanelSections.Section) -> [PanelRowSummary] {
            placed.filter { $0.section == section }.flatMap { current[$0.id] ?? [] }
        }
        return PanelSections(needsYou: rowsIn(.needsYou), look: rowsIn(.look),
                             running: rowsIn(.running), idle: rowsIn(.idle),
                             pinned: PanelSections.pins(rows))
    }
}
